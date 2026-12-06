/**
 * One-Step Zero-VPS-Change Pair & Dual-Token Provisioner (`provision-pair.mjs`)
 */

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import WebSocket from 'ws';
import { resilientLookup } from '../shared/dns-resolver.mjs';
import {
  sha256Hex,
  encodeCallerToken,
  encodeHostToken,
} from '../shared/token-codec.mjs';
import {
  getAgentDataDir,
  loadHostConfig,
  saveHostConfig,
  normalizeRelayUrl,
} from '../host/config.mjs';

function openRelayWsOnce(relayUrl, trustSelfSigned = false) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(relayUrl, {
      handshakeTimeout: 10_000,
      lookup: resilientLookup,
      ...(trustSelfSigned ? { rejectUnauthorized: false } : {}),
    });
    const queue = [];
    const waiters = [];
    ws.on('message', (buf) => {
      let msg;
      try {
        msg = JSON.parse(buf.toString('utf-8'));
      } catch {
        return;
      }
      const idx = waiters.findIndex((w) => w.pred(msg));
      if (idx >= 0) {
        const [w] = waiters.splice(idx, 1);
        clearTimeout(w.timer);
        w.resolve(msg);
      } else {
        queue.push(msg);
      }
    });
    ws.waitFor = (pred, timeoutMs = 12_000) => {
      const qIdx = queue.findIndex(pred);
      if (qIdx >= 0) return Promise.resolve(queue.splice(qIdx, 1)[0]);
      return new Promise((res, rej) => {
        const timer = setTimeout(() => rej(new Error(`Timeout waiting on ${relayUrl}`)), timeoutMs);
        waiters.push({ pred, resolve: res, timer });
      });
    };
    ws.sendV1 = (type, payload = {}) => {
      const reqId = crypto.randomUUID();
      ws.send(JSON.stringify({ v: 1, type, reqId, ts: Date.now(), payload }));
      return reqId;
    };
    ws.once('open', () => resolve(ws));
    ws.once('error', reject);
  });
}

async function openRelayWs(relayUrl, trustSelfSigned = false, maxAttempts = 4) {
  let lastErr = null;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      return await openRelayWsOnce(relayUrl, trustSelfSigned);
    } catch (err) {
      lastErr = err;
      if (attempt < maxAttempts) {
        await new Promise((r) => setTimeout(r, 400));
      }
    }
  }
  throw lastErr;
}

export async function provisionAgentRelayPair({
  relayUrl: rawRelayUrl,
  dataDir = getAgentDataDir(),
  workspaceRootDir = '',
  trustSelfSigned = false,
  forceRotate = false,
} = {}) {
  const existing = loadHostConfig(dataDir);
  const relayUrl = normalizeRelayUrl(
    rawRelayUrl || process.env.CLAWBRIDGE_AGENT_RELAY_URL || existing.relayUrl || ''
  );
  if (!relayUrl) {
    throw new Error(
      'Missing Relay URL. Pass `--relay wss://relay.example.com` or set CLAWBRIDGE_AGENT_RELAY_URL.'
    );
  }
  const credFilePath = path.join(dataDir, 'caller-credentials.json');

  if (
    !forceRotate &&
    existing.relayUrl === relayUrl &&
    existing.hostDeviceId &&
    existing.hostDeviceToken &&
    existing.callerSecretSha256 &&
    fs.existsSync(credFilePath)
  ) {
    const savedCred = JSON.parse(fs.readFileSync(credFilePath, 'utf-8'));
    if (savedCred?.callerToken?.startsWith('cbag1_') && savedCred?.relayUrl === relayUrl) {
      if (workspaceRootDir) {
        existing.workspaceRootDir = path.resolve(workspaceRootDir);
      }
      existing.trustSelfSigned = Boolean(trustSelfSigned);
      saveHostConfig(existing, dataDir);
      return {
        reused: true,
        relayUrl,
        hostDeviceId: existing.hostDeviceId,
        callerDeviceId: existing.callerDeviceId,
        hostToken: existing.hostToken,
        callerToken: savedCred.callerToken,
        credFilePath,
      };
    }
  }

  const hostDeviceId = `ag-host-${crypto.randomUUID()}`;
  const callerDeviceId = `ag-caller-${crypto.randomUUID()}`;
  const appSecret = crypto.randomBytes(32).toString('hex');
  const callerSecretSha256 = sha256Hex(appSecret);

  const hostWs = await openRelayWs(relayUrl, trustSelfSigned);
  let callerWs = null;

  try {
    hostWs.sendV1('hello', {
      role: 'bridge',
      deviceId: hostDeviceId,
      deviceName: 'ClawBridgeAgentHost',
    });
    const hostAck = await hostWs.waitFor((m) => m.type === 'hello.ack' || m.type === 'hello.error');
    if (hostAck.type === 'hello.error') {
      throw new Error(`Host hello rejected by Relay: ${JSON.stringify(hostAck.payload)}`);
    }
    const hostDeviceToken = hostAck.payload?.issuedToken;
    if (!hostDeviceToken || hostDeviceToken.length !== 64) {
      throw new Error('Relay did not issue a 64-hex hostDeviceToken');
    }

    hostWs.sendV1('pair.code.create', {});
    const codeMsg = await hostWs.waitFor((m) => m.type === 'pair.code.created');
    const code = codeMsg.payload?.code;
    if (!/^\d{6}$/.test(String(code || ''))) {
      throw new Error('Relay did not return a valid 6-digit pairing code');
    }

    callerWs = await openRelayWs(relayUrl, trustSelfSigned);
    callerWs.sendV1('hello', {
      role: 'phone',
      deviceId: callerDeviceId,
      deviceName: 'ClawBridgeAgentCaller',
    });
    const callerAck = await callerWs.waitFor((m) => m.type === 'hello.ack' || m.type === 'hello.error');
    if (callerAck.type === 'hello.error') {
      throw new Error(`Caller hello rejected by Relay: ${JSON.stringify(callerAck.payload)}`);
    }

    callerWs.sendV1('pair.request', {
      code,
      deviceName: 'ClawBridgeAgentCaller',
    });
    const pairRes = await callerWs.waitFor((m) => m.type === 'pair.result');
    if (!pairRes.payload?.success) {
      throw new Error(`Relay pairing failed: ${JSON.stringify(pairRes.payload)}`);
    }
    const callerDeviceToken = pairRes.payload.deviceToken;
    if (!callerDeviceToken || callerDeviceToken.length !== 64) {
      throw new Error('Relay did not issue a 64-hex callerDeviceToken');
    }

    await hostWs.waitFor((m) => m.type === 'pair.result' && m.payload?.success === true);

    const hostToken = encodeHostToken({
      hostDeviceId,
      hostDeviceToken,
      callerSecretSha256,
    });
    const callerToken = encodeCallerToken({
      callerDeviceId,
      callerDeviceToken,
      appSecret,
    });

    const nextCfg = {
      ...existing,
      relayUrl,
      hostToken,
      hostDeviceId,
      hostDeviceToken,
      callerDeviceId,
      callerSecretSha256,
      trustSelfSigned: Boolean(trustSelfSigned),
      ...(workspaceRootDir ? { workspaceRootDir: path.resolve(workspaceRootDir) } : {}),
    };
    saveHostConfig(nextCfg, dataDir);

    const callerOut = {
      relayUrl,
      callerDeviceId,
      hostDeviceId,
      pairId: pairRes.payload.pairId || null,
      callerToken,
      generatedAt: new Date().toISOString(),
    };
    fs.writeFileSync(credFilePath, JSON.stringify(callerOut, null, 2), 'utf-8');

    return {
      reused: false,
      relayUrl,
      hostDeviceId,
      callerDeviceId,
      pairId: pairRes.payload.pairId || null,
      hostToken,
      callerToken,
      credFilePath,
    };
  } finally {
    try { callerWs?.close(1000, 'provision_done'); } catch { /* ignore */ }
    try { hostWs.close(1000, 'provision_done'); } catch { /* ignore */ }
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(import.meta.filename)) {
  const argv = process.argv.slice(2);
  let relayUrl = '';
  let workspaceRootDir = '';
  let forceRotate = false;
  let trustSelfSigned = false;

  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--relay' && argv[i + 1]) { relayUrl = argv[++i]; }
    else if (argv[i] === '--workspace-root' && argv[i + 1]) { workspaceRootDir = argv[++i]; }
    else if (argv[i] === '--rotate') { forceRotate = true; }
    else if (argv[i] === '--insecure' || argv[i] === '--trust-self-signed') { trustSelfSigned = true; }
  }

  const res = await provisionAgentRelayPair({
    relayUrl,
    workspaceRootDir,
    forceRotate,
    trustSelfSigned,
  });
  console.log(
    JSON.stringify(
      {
        ok: true,
        reused: res.reused,
        relayUrl: res.relayUrl,
        hostDeviceId: res.hostDeviceId,
        callerDeviceId: res.callerDeviceId,
        credFilePath: res.credFilePath,
      },
      null,
      2
    )
  );
}
