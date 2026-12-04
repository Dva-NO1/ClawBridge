/**
 * ClawBridge Multi-Phone Full-Stack Self-Test (1 Bridge + 2 Phones: Android + iOS mix)
 *
 * Uses an ephemeral local Relay server + ephemeral BridgeTransportRouter (RelayClient + LanServer)
 * + real SessionService + real NotificationEngine + real attachBusinessProtocolRouter.
 * NEVER touches `%APPDATA%\clawbridge` and NEVER connects to production Aliyun Relay!
 *
 * Scenarios verified:
 *   [1] Dual WAN Pairing: Phone A (Android) & Phone B (iOS) pair sequentially and stay online simultaneously
 *   [2] Concurrent Request/Response Unicast Isolation: A's replies ONLY go to A, B's ONLY to B (zero cross-talk, zero `_route` leak)
 *   [3] Mixed-Channel Coexistence: Phone A switches to LAN Direct while Phone B stays on WAN Relay concurrently
 *   [4] `event.notify` Fan-Out: Online A (LAN) + Online B (WAN) both receive; Offline B buffers in Relay pair queue & replays FIFO
 *   [5] Multi-Phone Approval Idempotency: Both see pending approval; high-risk PIN check unicast; B approves -> executes ONCE;
 *       A approves second -> receives `already_resolved` ack, command execution count stays strictly 1
 *   [6] Per-Session Single-Writer Lock & Read-Only Live Stream + Automatic Lock Promotion on Close
 *   [7] Per-Session `chat.send` FIFO Serialization (inverted async delays -> strict FIFO order, zero drops, unicast `chat.ack`)
 *   [8] Disconnect Isolation & Same-Identity Re-Pair (A disconnects -> B unaffected; A re-pairs -> displaces ONLY A)
 *   [9] Single-Phone Baseline Regression Check
 */

import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { EventEmitter } from 'node:events';
import WebSocket from 'ws';

import { RelayClient } from './relay-client.mjs';
import { LanServer } from './lan-server.mjs';
import { BridgeTransportRouter, serializeEnvelope } from './transport-router.mjs';
import { SessionService } from './session-service.mjs';
import { NotificationEngine } from './notification-engine.mjs';
import { attachBusinessProtocolRouter } from './index.mjs';

const TEST_RELAY_PORT = 28787;
const TEST_LAN_PORT = 28795;
const TEST_UDP_PORT = 28796;

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-multiphone-test-'));
const relayStateFile = path.join(tmpDir, 'relay-state.json');

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function connectWs(url) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    const queue = [];
    const rawFrames = [];
    const waiters = [];
    ws.queue = queue;
    ws.rawFrames = rawFrames;
    ws.closedInfo = null;
    ws.on('close', (code, reason) => {
      ws.closedInfo = { code, reason: reason?.toString('utf-8') || '' };
    });
    ws.on('message', (data) => {
      const raw = data.toString('utf-8');
      rawFrames.push(raw);
      const msg = JSON.parse(raw);
      const idx = waiters.findIndex((w) => w.pred(msg));
      if (idx >= 0) {
        const [w] = waiters.splice(idx, 1);
        clearTimeout(w.timer);
        w.resolve(msg);
      } else {
        queue.push(msg);
      }
    });
    ws.waitFor = (pred, timeoutMs = 6000) => {
      const i = queue.findIndex(pred);
      if (i >= 0) return Promise.resolve(queue.splice(i, 1)[0]);
      return new Promise((res, rej) => {
        const timer = setTimeout(() => rej(new Error('waitFor timeout')), timeoutMs);
        waiters.push({ pred, resolve: res, timer });
      });
    };
    ws.waitClose = (timeoutMs = 4000) => {
      if (ws.closedInfo) return Promise.resolve(ws.closedInfo);
      return new Promise((res, rej) => {
        const timer = setTimeout(() => rej(new Error('waitClose timeout')), timeoutMs);
        ws.once('close', (code, reason) => {
          clearTimeout(timer);
          res({ code, reason: reason?.toString('utf-8') || '' });
        });
      });
    };
    ws.expectNone = async (pred, waitMs = 250) => {
      const hitNow = queue.find(pred);
      assert.equal(hitNow, undefined, `Unexpected queued frame: ${JSON.stringify(hitNow)}`);
      await sleep(waitMs);
      const hitLater = queue.find(pred);
      assert.equal(hitLater, undefined, `Unexpected frame during quiet window: ${JSON.stringify(hitLater)}`);
    };
    ws.sendEnv = (type, payload = {}, reqId = crypto.randomUUID()) => {
      ws.send(serializeEnvelope(type, payload, reqId));
      return reqId;
    };
    ws.drainQueue = () => {
      queue.length = 0;
    };
    ws.on('open', () => resolve(ws));
    ws.on('error', reject);
  });
}

// Start local ephemeral Relay server
const relayProc = spawn(process.execPath, ['src/server.mjs'], {
  cwd: path.resolve(import.meta.dirname, '..', '..', 'relay'),
  env: {
    ...process.env,
    RELAY_HOST: '127.0.0.1',
    RELAY_PORT: String(TEST_RELAY_PORT),
    RELAY_STATE_FILE: relayStateFile,
    RELAY_MAX_CONN_PER_MIN_PER_IP: '100',
  },
  stdio: ['ignore', 'pipe', 'pipe'],
});

await new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error('Local Relay startup timeout')), 5000);
  relayProc.stdout.on('data', (chunk) => {
    if (chunk.toString().includes('ClawBridge Relay listening')) {
      clearTimeout(timer);
      resolve();
    }
  });
  relayProc.on('exit', (code) => reject(new Error(`Local Relay exited early: ${code}`)));
});

const bridgeConfig = {
  _ephemeral: true,
  relayUrl: `ws://127.0.0.1:${TEST_RELAY_PORT}`,
  deviceId: `bridge-mp-${crypto.randomUUID().slice(0, 8)}`,
  deviceToken: '',
  lastBoundRelayUrl: '',
  trustSelfSigned: false,
  lanEnabled: true,
  lanPort: TEST_LAN_PORT,
  lanToken: '',
  lanPeers: {},
  lastConnectionMode: 'dual',
  projectsRootDir: tmpDir,
};

// Deterministic stub services so test exercises real SessionService, NotificationEngine,
// BridgeTransportRouter, RelayClient, LanServer & attachBusinessProtocolRouter without touching live IDEs.
const fakeQuota = Object.assign(new EventEmitter(), {
  cached: { available: true, planName: 'Ultra', tierCode: 'ULTRA', fetchedAt: Date.now() },
  getQuotaSnapshot: async () => ({ available: true, planName: 'Ultra', tierCode: 'ULTRA', fetchedAt: Date.now() }),
});

let codexApprovalExecCount = 0;
const codexApprovalExecLog = [];
const fakeCodex = Object.assign(new EventEmitter(), {
  cachedRateLimits: null,
  continuationForks: new Map(),
  activeTurns: new Map(),
  liveStreams: new Map(),
  getRateLimitsSnapshot: async () => null,
  getModelCatalog: async () => [{ modelId: 'gpt-5-codex', label: 'GPT-5 Codex', source: 'codex' }],
  releaseThreadWriter: async () => true,
  respondToApproval: (approvalKey, approved) => {
    codexApprovalExecCount += 1;
    codexApprovalExecLog.push({ approvalKey, approved, ts: Date.now() });
    return true;
  },
  sendMessageToThread: async () => ({ ok: true }),
});

// Real SessionService with deterministic session store (avoids scanning host Antigravity SQLite)
const sessionService = new SessionService({ codexClient: fakeCodex });
const syntheticMessages = {
  'sess-shared-1': [{ id: 'm0', role: 'agent', text: 'Initial message in shared session', status: 'done', ts: Date.now() }],
  'sess-other-2': [{ id: 'm0', role: 'agent', text: 'Other session', status: 'done', ts: Date.now() }],
};
sessionService.listSessions = () => ({
  sessions: [
    {
      id: 'sess-shared-1',
      source: 'antigravity',
      title: 'Shared Multi-Phone Session',
      project: 'ClawBridge',
      status: 'done',
      updatedAt: Date.now(),
    },
    {
      id: 'sess-other-2',
      source: 'codex',
      title: 'Secondary Session',
      project: 'ClawBridge',
      status: 'done',
      updatedAt: Date.now() - 1000,
    },
  ],
  cdpAvailable: false,
  cdpNote: 'multiphone-selftest',
  ts: Date.now(),
});
sessionService.getSessionDetail = (sessionId, source = 'antigravity') => ({
  session: {
    id: sessionId,
    source,
    title: sessionId === 'sess-shared-1' ? 'Shared Multi-Phone Session' : 'Secondary Session',
    project: 'ClawBridge',
    status: 'done',
    updatedAt: Date.now(),
  },
  availableModels: [],
  messages: [...(syntheticMessages[sessionId] || [])],
  subagents: [],
  artifacts: [],
  ts: Date.now(),
});

const fakeMetrics = Object.assign(new EventEmitter(), {
  setSubscription: async () => null,
  clearSubscription: () => {},
  onUserSend: () => {},
  onUserSendFailed: () => {},
  getMetricsSnapshot: async ({ sessionId, source }) => ({
    enabled: true,
    available: true,
    sessionId,
    source,
    state: 'idle',
  }),
});

// Deterministic async chat sender with INVERTED latency per message so non-serialized code WOULD reorder!
const chatExecEvents = [];
const chatDelays = {
  'msg-1-from-A': 95,
  'msg-2-from-B': 20,
  'msg-3-from-A': 10,
};
async function fakeSendAntigravityMessage(sessionId, text) {
  chatExecEvents.push(`start:${text}`);
  const delayMs = chatDelays[text] ?? 15;
  await sleep(delayMs);
  syntheticMessages[sessionId] = [
    ...(syntheticMessages[sessionId] || []),
    { id: `u-${chatExecEvents.length}`, role: 'user', text, status: 'done', ts: Date.now() },
  ];
  chatExecEvents.push(`end:${text}`);
}

const relayClient = new RelayClient(bridgeConfig, null);
const lanServer = new LanServer(bridgeConfig, { discoveryPort: TEST_UDP_PORT });
const router = new BridgeTransportRouter({
  config: bridgeConfig,
  relayClient,
  lanServer,
});
const notificationEngine = new NotificationEngine({
  sessionService,
  relay: router,
  codexClient: fakeCodex,
});

attachBusinessProtocolRouter({
  config: bridgeConfig,
  transport: router,
  quotaService: fakeQuota,
  codexClient: fakeCodex,
  sessionService,
  metricsService: fakeMetrics,
  notificationEngine,
  sendAntigravityMessageFn: fakeSendAntigravityMessage,
});

const allPhoneSockets = [];
const trackPhone = (label, ws) => {
  allPhoneSockets.push([label, ws]);
  return ws;
};

async function requestFreshWanPairCode() {
  const codePromise = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('WAN pair.code timeout')), 5000);
    relayClient.once('pair.code', (info) => {
      clearTimeout(timer);
      resolve(info.code);
    });
  });
  assert.equal(relayClient.requestNewPairingCode(), true);
  return codePromise;
}

try {
  // Boot Bridge Dual-Standby (LAN + WAN)
  const initialPairCodePromise = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Initial WAN pair code timeout')), 6000);
    relayClient.once('pair.code', (info) => {
      clearTimeout(timer);
      resolve(info.code);
    });
  });
  const initRes = await router.startInitial();
  assert.equal(initRes.ok, true);
  assert.equal(lanServer.running, true);
  const wanCodeA = await initialPairCodePromise;
  assert.match(wanCodeA, /^\d{6}$/);

  const phoneAId = 'android-k80-aaaa1111';
  const phoneBId = 'ios-ipad-bbbb2222';

  // ═══════════════════════════════════════════════════════════════════════════
  // [1] Dual WAN Pairing: Phone A (Android) & Phone B (iOS) simultaneously online
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [1/9] Dual WAN Pairing (Android A + iOS B Simultaneously Online) ===');
  const phoneAWan = trackPhone('phoneA-wan', await connectWs(`ws://127.0.0.1:${TEST_RELAY_PORT}`));
  phoneAWan.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceName: 'Android K80' });
  await phoneAWan.waitFor((m) => m.type === 'hello.ack');
  phoneAWan.sendEnv('pair.request', { code: wanCodeA, deviceName: 'Android K80' });
  const pairA = await phoneAWan.waitFor((m) => m.type === 'pair.result');
  assert.equal(pairA.payload.success, true);
  const phoneAWanToken = pairA.payload.deviceToken;
  await phoneAWan.waitFor((m) => m.type === 'session.list');

  // Generate fresh 6-digit code & pair Phone B (iPad iOS)
  const wanCodeB = await requestFreshWanPairCode();
  const phoneBWan = trackPhone('phoneB-wan', await connectWs(`ws://127.0.0.1:${TEST_RELAY_PORT}`));
  phoneBWan.sendEnv('hello', { role: 'phone', deviceId: phoneBId, deviceName: 'iPad Pro iOS' });
  await phoneBWan.waitFor((m) => m.type === 'hello.ack');
  phoneBWan.sendEnv('pair.request', { code: wanCodeB, deviceName: 'iPad Pro iOS' });
  const pairB = await phoneBWan.waitFor((m) => m.type === 'pair.result');
  assert.equal(pairB.payload.success, true);
  const phoneBWanToken = pairB.payload.deviceToken;
  await phoneBWan.waitFor((m) => m.type === 'session.list');

  // Verify A stayed connected and NEVER got `pair.unpaired`
  await phoneAWan.expectNone((m) => m.type === 'pair.unpaired', 200);
  assert.equal(phoneAWan.readyState, WebSocket.OPEN);
  assert.equal(phoneBWan.readyState, WebSocket.OPEN);
  assert.deepEqual(new Set(router.getOnlinePhoneIds()), new Set([phoneAId, phoneBId]));
  console.log('PASS [1/9]: Both Android A & iOS B paired and online concurrently.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [2] Concurrent Request/Response Unicast Isolation (Zero Cross-Talk)
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [2/9] Concurrent Request/Response Isolation (No Cross-Talk) ===');
  phoneAWan.drainQueue();
  phoneBWan.drainQueue();

  const reqAQuota = phoneAWan.sendEnv('quota.get', { force: false });
  const reqBConfig = phoneBWan.sendEnv('projects.config.get', {});
  const reqAList = phoneAWan.sendEnv('session.list.get', {});
  const reqBApprovals = phoneBWan.sendEnv('approval.list.get', {});

  const [resAQuota, resBConfig, resAList, resBApprovals] = await Promise.all([
    phoneAWan.waitFor((m) => m.type === 'quota.data' && m.reqId === reqAQuota),
    phoneBWan.waitFor((m) => m.type === 'projects.config.data' && m.reqId === reqBConfig),
    phoneAWan.waitFor((m) => m.type === 'session.list' && m.reqId === reqAList),
    phoneBWan.waitFor((m) => m.type === 'approval.list' && m.reqId === reqBApprovals),
  ]);
  assert.equal(resAQuota.payload.tierCode, 'ULTRA');
  assert.equal(resBConfig.payload.ok, true);
  assert.equal(resAList.payload.sessions.length, 2);
  assert.equal(Array.isArray(resBApprovals.payload.approvals), true);

  await phoneAWan.expectNone((m) => m.reqId === reqBConfig || m.reqId === reqBApprovals, 150);
  await phoneBWan.expectNone((m) => m.reqId === reqAQuota || m.reqId === reqAList, 150);
  console.log('PASS [2/9]: Concurrent request/response frames routed strictly to initiating phone.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [3] Mixed-Channel Coexistence: Phone A on LAN Direct + Phone B on WAN Relay
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [3/9] Mixed-Channel Coexistence (Phone A on LAN + Phone B on WAN) ===');
  const lanCode = lanServer.currentPairingCode || lanServer.regeneratePairingCode().code;
  const phoneALan = trackPhone('phoneA-lan', await connectWs(`ws://127.0.0.1:${TEST_LAN_PORT}`));
  phoneALan.sendEnv('pair.request', { code: lanCode, deviceId: phoneAId, deviceName: 'Android K80' });
  const lanPairA = await phoneALan.waitFor((m) => m.type === 'pair.result');
  assert.equal(lanPairA.payload.success, true);
  const phoneALanToken = lanPairA.payload.lanToken;
  await phoneALan.waitFor((m) => m.type === 'session.list');

  // Close A's WAN socket so A is purely on LAN while B is purely on WAN!
  phoneAWan.close();
  await sleep(150);

  const snapA = router.getPhoneSession(phoneAId);
  const snapB = router.getPhoneSession(phoneBId);
  assert.equal(snapA.activeChannel, 'lan');
  assert.equal(snapB.activeChannel, 'wan');
  assert.equal(router.peerConnectionMode, 'dual');

  phoneALan.drainQueue();
  phoneBWan.drainQueue();
  const lanReqA = phoneALan.sendEnv('projects.config.get', {});
  const wanReqB = phoneBWan.sendEnv('quota.get', {});
  const [lanResA, wanResB] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'projects.config.data' && m.reqId === lanReqA),
    phoneBWan.waitFor((m) => m.type === 'quota.data' && m.reqId === wanReqB),
  ]);
  assert.equal(lanResA.payload.ok, true);
  assert.equal(wanResB.payload.tierCode, 'ULTRA');
  await phoneALan.expectNone((m) => m.reqId === wanReqB, 120);
  await phoneBWan.expectNone((m) => m.reqId === lanReqA, 120);
  console.log('PASS [3/9]: Phone A (LAN Direct) & Phone B (WAN Relay) operate simultaneously without interference.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [4] `event.notify` Fan-Out (Online LAN + Online WAN, AND Offline WAN Queue)
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [4/9] event.notify Fan-Out (Both Online + Offline Per-Pair Buffering) ===');
  phoneALan.drainQueue();
  phoneBWan.drainQueue();

  notificationEngine.pushNotify({
    category: 'task.done',
    title: 'Multi-Phone Broadcast Check',
    body: 'Both LAN Phone A and WAN Phone B must receive this',
    sessionId: 'sess-shared-1',
    source: 'antigravity',
    project: 'ClawBridge',
  });

  const [nA, nB] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'event.notify' && m.payload.title === 'Multi-Phone Broadcast Check'),
    phoneBWan.waitFor((m) => m.type === 'event.notify' && m.payload.title === 'Multi-Phone Broadcast Check'),
  ]);
  assert.equal(nA.payload.notifyId, nB.payload.notifyId);

  // Now disconnect Phone B (WAN offline) while Phone A stays online (LAN) -> emit notify -> reconnect B -> B gets it FIFO!
  phoneBWan.close();
  await sleep(180);
  assert.equal(router.isPhoneOnline(phoneAId), true);
  assert.equal(router.isPhoneOnline(phoneBId), false);

  notificationEngine.pushNotify({
    category: 'task.done',
    title: 'Offline Queue For B',
    body: 'A gets live on LAN, B gets queued on Relay',
    sessionId: 'sess-shared-1',
    source: 'antigravity',
    project: 'ClawBridge',
  });
  await phoneALan.waitFor((m) => m.type === 'event.notify' && m.payload.title === 'Offline Queue For B');
  await sleep(120);

  const phoneBWan2 = trackPhone('phoneB-wan-2', await connectWs(`ws://127.0.0.1:${TEST_RELAY_PORT}`));
  phoneBWan2.sendEnv('hello', { role: 'phone', deviceId: phoneBId, deviceToken: phoneBWanToken, deviceName: 'iPad Pro iOS' });
  await phoneBWan2.waitFor((m) => m.type === 'hello.ack');
  const flushedForB = await phoneBWan2.waitFor((m) => m.type === 'event.notify' && m.payload.title === 'Offline Queue For B');
  assert.equal(flushedForB.payload.body, 'A gets live on LAN, B gets queued on Relay');
  console.log('PASS [4/9]: event.notify fanned out to online LAN + online WAN, and buffered offline per pair.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [5] Multi-Phone Approval Visibility & Strict Single-Execution Idempotency
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [5/9] Multi-Phone Approval Idempotency (B Wins -> Executes Once, A Gets already_resolved) ===');
  phoneALan.drainQueue();
  phoneBWan2.drainQueue();
  codexApprovalExecCount = 0;

  // Trigger a high-risk Codex approval from Bridge
  notificationEngine._onCodexApprovalRequest({
    approvalKey: 'codex-key-rm-999',
    threadId: 'sess-other-2',
    cwd: tmpDir,
    commandPreview: 'rm -rf ./dist-old',
  });

  const [apprNotifA, apprNotifB] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'approval.pending'),
    phoneBWan2.waitFor((m) => m.type === 'approval.pending'),
  ]);
  const approvalId = apprNotifA.payload.approvalId;
  assert.equal(apprNotifB.payload.approvalId, approvalId);
  assert.equal(apprNotifA.payload.riskLevel, 'high');

  // Step 5a: Phone A tries approving high-risk WITHOUT PIN -> ONLY Phone A receives `pin_required`; count still 0
  const reqPinFail = phoneALan.sendEnv('approval.respond', { approvalId, decision: 'approve', pinVerified: false });
  const ackPinFail = await phoneALan.waitFor((m) => m.type === 'approval.ack' && m.reqId === reqPinFail);
  assert.equal(ackPinFail.payload.ok, false);
  assert.equal(ackPinFail.payload.code, 'pin_required');
  assert.equal(codexApprovalExecCount, 0);
  await phoneBWan2.expectNone((m) => m.type === 'approval.ack' && m.reqId === reqPinFail, 120);

  // Step 5b: Phone B approves WITH PIN -> succeeds & executes ONCE! Both A and B receive updated empty approval.list!
  phoneALan.drainQueue();
  phoneBWan2.drainQueue();
  const reqBApprove = phoneBWan2.sendEnv('approval.respond', { approvalId, decision: 'approve', pinVerified: true });
  const ackBApprove = await phoneBWan2.waitFor((m) => m.type === 'approval.ack' && m.reqId === reqBApprove);
  assert.equal(ackBApprove.payload.ok, true);
  assert.equal(ackBApprove.payload.executedVia, 'codex_rpc');
  assert.equal(codexApprovalExecCount, 1);

  const [listAfterBA, listAfterBB] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'approval.list' && m.payload.approvals.length === 0),
    phoneBWan2.waitFor((m) => m.type === 'approval.list' && m.payload.approvals.length === 0),
  ]);
  assert.equal(listAfterBA.payload.approvals.length, 0);
  assert.equal(listAfterBB.payload.approvals.length, 0);

  // Step 5c: Phone A subsequently sends approve for the SAME approvalId -> gets `already_resolved`, count MUST STAY 1!
  const reqADup = phoneALan.sendEnv('approval.respond', { approvalId, decision: 'approve', pinVerified: true });
  const ackADup = await phoneALan.waitFor((m) => m.type === 'approval.ack' && m.reqId === reqADup);
  assert.equal(ackADup.payload.ok, false);
  assert.equal(ackADup.payload.code, 'already_resolved');
  assert.equal(ackADup.payload.executedVia, 'already_resolved');
  assert.match(ackADup.payload.message, /已.*处理/);
  assert.equal(codexApprovalExecCount, 1, 'Command MUST execute strictly ONCE across all phones!');
  console.log('PASS [5/9]: Multi-phone approval visible to both, PIN enforced, executed strictly ONCE, duplicate gets already_resolved.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [6] Per-Session Single-Writer Lock, Read-Only Stream & Auto-Promotion
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [6/9] Per-Session Single-Writer Lock & Read-Only Live Stream ===');
  phoneALan.drainQueue();
  phoneBWan2.drainQueue();

  // Phone A opens shared session -> acquires write lock
  const openAReq = phoneALan.sendEnv('session.open', { sessionId: 'sess-shared-1', source: 'antigravity' });
  const streamA1 = await phoneALan.waitFor((m) => m.type === 'session.stream' && m.reqId === openAReq);
  assert.equal(streamA1.payload.writeLock.isOwner, true);
  assert.equal(streamA1.payload.writeLock.readOnly, false);
  assert.equal(streamA1.payload.writeLock.heldByOther, false);
  assert.equal(streamA1.payload.session.readOnly, false);

  // Phone B opens the SAME shared session -> marked read-only (write lock held by Phone A!)
  const openBReq = phoneBWan2.sendEnv('session.open', { sessionId: 'sess-shared-1', source: 'antigravity' });
  const streamB1 = await phoneBWan2.waitFor((m) => m.type === 'session.stream' && m.reqId === openBReq);
  assert.equal(streamB1.payload.writeLock.isOwner, false);
  assert.equal(streamB1.payload.writeLock.readOnly, true);
  assert.equal(streamB1.payload.writeLock.heldByOther, true);
  assert.equal(streamB1.payload.writeLock.holderPhoneId, phoneAId);
  assert.equal(streamB1.payload.session.readOnly, true);
  assert.equal(streamB1.payload.session.writeLockHeldByOther, true);

  // Mutate underlying session & trigger stream poll -> BOTH A and B receive live updates with their own lock perspective!
  syntheticMessages['sess-shared-1'].push({
    id: 'm-live-1',
    role: 'agent',
    text: 'Live streaming chunk visible to both phones',
    status: 'done',
    ts: Date.now(),
  });
  await sessionService._pollSubscribedSession();
  const [liveA, liveB] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'session.stream' && m.payload.messages?.some((x) => x.id === 'm-live-1')),
    phoneBWan2.waitFor((m) => m.type === 'session.stream' && m.payload.messages?.some((x) => x.id === 'm-live-1')),
  ]);
  assert.equal(liveA.payload.writeLock.isOwner, true);
  assert.equal(liveB.payload.writeLock.readOnly, true);

  // ═══════════════════════════════════════════════════════════════════════════
  // [7] Per-Session `chat.send` FIFO Serialization (No Drops, No Reordering)
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [7/9] Per-Session chat.send FIFO Serialization (Inverted Latency Stress) ===');
  phoneALan.drainQueue();
  phoneBWan2.drainQueue();
  chatExecEvents.length = 0;

  // Fire 3 concurrent messages from A, B, A with inverted async delays (95ms, 20ms, 10ms)
  const reqChat1 = phoneALan.sendEnv('chat.send', { sessionId: 'sess-shared-1', source: 'antigravity', text: 'msg-1-from-A' });
  await sleep(15);
  const reqChat2 = phoneBWan2.sendEnv('chat.send', { sessionId: 'sess-shared-1', source: 'antigravity', text: 'msg-2-from-B' });
  await sleep(15);
  const reqChat3 = phoneALan.sendEnv('chat.send', { sessionId: 'sess-shared-1', source: 'antigravity', text: 'msg-3-from-A' });

  const [ackChat1, ackChat2, ackChat3] = await Promise.all([
    phoneALan.waitFor((m) => m.type === 'chat.ack' && m.reqId === reqChat1),
    phoneBWan2.waitFor((m) => m.type === 'chat.ack' && m.reqId === reqChat2),
    phoneALan.waitFor((m) => m.type === 'chat.ack' && m.reqId === reqChat3),
  ]);
  assert.equal(ackChat1.payload.ok, true);
  assert.equal(ackChat2.payload.ok, true);
  assert.equal(ackChat3.payload.ok, true);
  assert.deepEqual(chatExecEvents, [
    'start:msg-1-from-A',
    'end:msg-1-from-A',
    'start:msg-2-from-B',
    'end:msg-2-from-B',
    'start:msg-3-from-A',
    'end:msg-3-from-A',
  ]);
  await phoneALan.expectNone((m) => m.type === 'chat.ack' && m.reqId === reqChat2, 100);
  await phoneBWan2.expectNone((m) => m.type === 'chat.ack' && (m.reqId === reqChat1 || m.reqId === reqChat3), 100);

  // Now Phone A closes session -> Phone B is automatically promoted to write-lock owner!
  const closeAReq = phoneALan.sendEnv('session.close', {});
  await phoneALan.waitFor((m) => m.type === 'ack' && m.reqId === closeAReq);
  const promotedStreamB = await phoneBWan2.waitFor(
    (m) => m.type === 'session.stream' && m.payload.writeLock?.isOwner === true && m.payload.writeLock?.holderPhoneId === phoneBId
  );
  assert.equal(promotedStreamB.payload.writeLock.readOnly, false);

  // Also verify distinct-session stream isolation (B switches to sess-other-2, A opens sess-shared-1 -> zero stream bleed!)
  phoneALan.drainQueue();
  phoneBWan2.drainQueue();
  const openBOther = phoneBWan2.sendEnv('session.open', { sessionId: 'sess-other-2', source: 'codex' });
  const snapBOther = await phoneBWan2.waitFor((m) => m.type === 'session.stream' && m.reqId === openBOther);
  const openAOnly = phoneALan.sendEnv('session.open', { sessionId: 'sess-shared-1', source: 'antigravity' });
  const snapAOnly = await phoneALan.waitFor((m) => m.type === 'session.stream' && m.reqId === openAOnly);
  assert.equal(snapAOnly.payload.writeLock.isOwner, true);
  assert.equal(snapBOther.payload.writeLock.isOwner, true);

  syntheticMessages['sess-shared-1'].push({ id: 'm-a-only', role: 'agent', text: 'Only for A', status: 'done', ts: Date.now() });
  syntheticMessages['sess-other-2'].push({ id: 'm-b-only', role: 'agent', text: 'Only for B', status: 'done', ts: Date.now() });
  await sessionService._pollSubscribedSession();
  await Promise.all([
    phoneALan.waitFor((m) => m.type === 'session.stream' && m.payload.messages?.some((x) => x.id === 'm-a-only')),
    phoneBWan2.waitFor((m) => m.type === 'session.stream' && m.payload.messages?.some((x) => x.id === 'm-b-only')),
  ]);
  await phoneALan.expectNone((m) => m.type === 'session.stream' && m.payload.session?.id === 'sess-other-2', 120);
  await phoneBWan2.expectNone((m) => m.type === 'session.stream' && m.payload.session?.id === 'sess-shared-1', 120);

  // Also verify abrupt disconnect auto-promotes waiting read-only viewer on the same session!
  const openBSharedAgain = phoneBWan2.sendEnv('session.open', { sessionId: 'sess-shared-1', source: 'antigravity' });
  const snapBReadOnlyAgain = await phoneBWan2.waitFor((m) => m.type === 'session.stream' && m.reqId === openBSharedAgain);
  assert.equal(snapBReadOnlyAgain.payload.writeLock.readOnly, true);

  // Also verify Dual-LAN coexistence (Phone B pairs on LAN while Phone A stays on LAN; A reconnects with its own lanToken!)
  const lanCodeB = lanServer.regeneratePairingCode({ forceUnpair: false }).code;
  const phoneBLan = trackPhone('phoneB-lan', await connectWs(`ws://127.0.0.1:${TEST_LAN_PORT}`));
  phoneBLan.sendEnv('pair.request', { code: lanCodeB, deviceId: phoneBId, deviceName: 'iPad Pro iOS' });
  const lanPairB = await phoneBLan.waitFor((m) => m.type === 'pair.result');
  assert.equal(lanPairB.payload.success, true);
  assert.notEqual(lanPairB.payload.lanToken, phoneALanToken, 'Each LAN phone must have its own independent lanToken');
  await phoneALan.expectNone((m) => m.type === 'pair.unpaired', 120);
  assert.equal(phoneALan.readyState, WebSocket.OPEN, 'Phone A LAN socket must stay open after Phone B pairs on LAN');

  // Reconnect Phone A over LAN using Phone A's original lanToken (must succeed even after B paired!)
  phoneALan.close();
  // Dropping A's only connection promotes B to write-lock owner on sess-shared-1!
  const promotedOnDisconnect = await phoneBLan.waitFor(
    (m) => m.type === 'session.stream' && m.payload.writeLock?.isOwner === true && m.payload.session?.id === 'sess-shared-1'
  );
  assert.equal(promotedOnDisconnect.payload.writeLock.readOnly, false);

  const phoneALan2 = trackPhone('phoneA-lan-2', await connectWs(`ws://127.0.0.1:${TEST_LAN_PORT}`));
  phoneALan2.sendEnv('auth', { deviceId: phoneAId, lanToken: phoneALanToken, deviceName: 'Android K80', mode: 'lan' });
  const authA2 = await phoneALan2.waitFor((m) => m.type === 'auth.ack');
  assert.equal(authA2.payload.ok, true, 'Phone A original lanToken must remain valid after Phone B paired on LAN');
  assert.equal(lanServer.activeClients.size, 2, 'Both Phone A and Phone B must be active on LanServer concurrently');
  phoneBLan.close();
  phoneALan2.close();
  await sleep(120);
  console.log('PASS [6/9 & 7/9]: Write-lock single-writer, read-only live stream, auto-promotion (close & disconnect), distinct-session isolation, Dual-LAN & strict FIFO chat.send verified.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [8] Disconnect Isolation & Self-Only Re-Pair
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [8/9] Disconnect Isolation & Same-Identity Re-Pair ===');
  // Reconnect A on WAN first so we can verify WAN self-only re-pair displacement end-to-end
  phoneALan.close();
  await sleep(120);
  const phoneAWanReconnect = trackPhone('phoneA-wan-reconn', await connectWs(`ws://127.0.0.1:${TEST_RELAY_PORT}`));
  phoneAWanReconnect.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceToken: phoneAWanToken, deviceName: 'Android K80' });
  await phoneAWanReconnect.waitFor((m) => m.type === 'hello.ack');
  await sleep(100);

  // Phone A re-pairs with same phoneId on a fresh socket -> ONLY old phoneAWanReconnect displaced (4004); Phone B untouched!
  const repairCode = await requestFreshWanPairCode();
  const phoneARepaired = trackPhone('phoneA-repaired', await connectWs(`ws://127.0.0.1:${TEST_RELAY_PORT}`));
  phoneARepaired.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceName: 'Android K80 New' });
  await phoneARepaired.waitFor((m) => m.type === 'hello.ack');
  const oldACloseP = phoneAWanReconnect.waitClose();
  phoneARepaired.sendEnv('pair.request', { code: repairCode, deviceName: 'Android K80 New' });
  const repairRes = await phoneARepaired.waitFor((m) => m.type === 'pair.result');
  assert.equal(repairRes.payload.success, true);
  const oldAUnpair = await phoneAWanReconnect.waitFor((m) => m.type === 'pair.unpaired');
  assert.equal(oldAUnpair.payload.reason, 'replaced_by_new_pair');
  assert.equal((await oldACloseP).code, 4004);

  // Phone B must STILL be connected and able to issue requests with zero interruption!
  assert.equal(phoneBWan2.readyState, WebSocket.OPEN);
  const reqBStillAlive = phoneBWan2.sendEnv('quota.get', {});
  const resBStillAlive = await phoneBWan2.waitFor((m) => m.type === 'quota.data' && m.reqId === reqBStillAlive);
  assert.equal(resBStillAlive.payload.tierCode, 'ULTRA');

  // Disconnect A completely -> Phone B still works cleanly
  phoneARepaired.close();
  await sleep(150);
  const reqBAfterADrop = phoneBWan2.sendEnv('session.list.get', {});
  const resBAfterADrop = await phoneBWan2.waitFor((m) => m.type === 'session.list' && m.reqId === reqBAfterADrop);
  assert.equal(resBAfterADrop.payload.sessions.length, 2);
  console.log('PASS [8/9]: Disconnect isolation & same-identity re-pair verified.');

  // ═══════════════════════════════════════════════════════════════════════════
  // [9] Byte-Level Phone Protocol v1 Purity Audit (ZERO `_route` on ANY Phone Socket)
  // ═══════════════════════════════════════════════════════════════════════════
  console.log('=== [9/9] Zero `_route` Leakage Audit Across All Phone Sockets ===');
  let totalPhoneFrames = 0;
  for (const [label, ws] of allPhoneSockets) {
    totalPhoneFrames += ws.rawFrames.length;
    assert.equal(
      ws.rawFrames.some((raw) => raw.includes('"_route"')),
      false,
      `Phone socket "${label}" received forbidden "_route" field!`
    );
  }
  console.log(`PASS [9/9]: Audited ${totalPhoneFrames} phone-bound wire frames across ${allPhoneSockets.length} sockets — 0 "_route" leaks.`);

  phoneBWan2.close();
  console.log('\nBRIDGE_MULTI_PHONE_SELFTEST_PASSED');
} finally {
  notificationEngine.stop();
  sessionService.stop();
  await router.stopAll();
  relayProc.kill('SIGTERM');
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
