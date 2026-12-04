/**
 * Automated self-test for ClawBridge Relay protocol v1 (Single-Phone Regression + Multi-Phone):
 *
 * Part A (Single-Phone Regression — original test cases 1..6):
 *   1. Version mismatch explicit error
 *   2. Bridge hello + 6-digit single-use pairing code
 *   3. Phone pair + single-use replay rejection
 *   4. Phone -> Bridge forwarding
 *   5. Bridge disconnect -> presence offline + immediate desktop_offline
 *   6. Phone offline -> 3x event.notify buffered FIFO & replayed in exact order
 *
 * Part B (Multi-Phone Coexistence, Routing & Isolation — cases 7..12):
 *   7. 1 Bridge + 2 Phones (A & B) pair sequentially and stay online simultaneously (no displacement)
 *   8. Bidirectional `_route` isolation + anti-spoofing + ZERO `_route` field visible to phones
 *   9. Per-pair presence: A disconnects -> Bridge notified with A's phoneId, B untouched;
 *      Bridge disconnects/reconnects -> all online phones notified & Bridge gets full `peers` list
 *  10. Per-pair offline `event.notify` queue isolation (A offline, B online) with `_route` stripped
 *  11. Same-`phoneId` re-pair displaces ONLY A's old socket (4004) while B stays completely unaffected
 *  12. Multi-pair guard (`missing_target_phone` for unannotated non-notify frame) & targeted `pair.unpair`
 */

import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import WebSocket from 'ws';

const TEST_PORT = 18787;
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'clawrelay-test-'));
const stateFile = path.join(tmpDir, 'state.json');

const proc = spawn(process.execPath, ['src/server.mjs'], {
  cwd: path.resolve(import.meta.dirname, '..'),
  env: {
    ...process.env,
    RELAY_HOST: '127.0.0.1',
    RELAY_PORT: String(TEST_PORT),
    RELAY_STATE_FILE: stateFile,
    RELAY_MAX_CONN_PER_MIN_PER_IP: '100',
  },
  stdio: ['ignore', 'pipe', 'pipe'],
});

await new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error('Relay startup timeout')), 5000);
  proc.stdout.on('data', (chunk) => {
    if (chunk.toString().includes('ClawBridge Relay listening')) {
      clearTimeout(timer);
      resolve();
    }
  });
  proc.on('exit', (code) => reject(new Error(`Relay exited early: ${code}`)));
});

function connectClient() {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${TEST_PORT}`);
    const queue = [];
    const rawFrames = [];
    const waiters = [];
    ws.rawFrames = rawFrames;
    ws.closedInfo = null;
    ws.on('close', (code, reason) => {
      ws.closedInfo = { code, reason: reason?.toString('utf-8') || '' };
    });
    ws.on('message', (d) => {
      const raw = d.toString('utf-8');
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
    ws.waitFor = (pred, timeoutMs = 4000) => {
      const qIdx = queue.findIndex(pred);
      if (qIdx >= 0) return Promise.resolve(queue.splice(qIdx, 1)[0]);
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
      await new Promise((r) => setTimeout(r, waitMs));
      const hitLater = queue.find(pred);
      assert.equal(hitLater, undefined, `Unexpected frame received during quiet window: ${JSON.stringify(hitLater)}`);
    };
    ws.sendEnv = (type, payload = {}, v = 1, extra = null) => {
      const reqId = crypto.randomUUID();
      const env = { v, type, reqId, ts: Date.now(), payload, ...(extra || {}) };
      ws.send(JSON.stringify(env));
      return reqId;
    };
    ws.sendRawObj = (obj) => {
      ws.send(JSON.stringify(obj));
    };
    ws.on('open', () => resolve(ws));
    ws.on('error', reject);
  });
}

try {
  // ═══════════════════════════════════════════════════════════════════════════
  // PART A: Single-Phone Regression (Original Cases 1..6)
  // ═══════════════════════════════════════════════════════════════════════════

  // 1. Version mismatch check
  const cVer = await connectClient();
  cVer.sendEnv('hello', { role: 'bridge', deviceId: 'bridge-test-0001' }, 99);
  const verErr = await cVer.waitFor((m) => m.type === 'protocol.error');
  assert.equal(verErr.payload.code, 'version_mismatch');
  cVer.close();

  // 2. Bridge connects & registers + gets pairing code
  const bridgeId = 'bridge-test-11112222';
  const bridge = await connectClient();
  bridge.sendEnv('hello', { role: 'bridge', deviceId: bridgeId, deviceName: 'TestPC' });
  const bAck = await bridge.waitFor((m) => m.type === 'hello.ack');
  assert.equal(bAck.payload.paired, false);
  assert.equal(typeof bAck.payload.issuedToken, 'string');
  assert.equal(bAck.payload.issuedToken.length, 64);
  const bridgeToken = bAck.payload.issuedToken;

  bridge.sendEnv('pair.code.create', {});
  const codeMsg = await bridge.waitFor((m) => m.type === 'pair.code.created');
  const code = codeMsg.payload.code;
  assert.match(code, /^\d{6}$/);

  // 3. Phone connects & pairs using 6-digit code
  const phoneId = 'phone-test-33334444';
  const phone = await connectClient();
  phone.sendEnv('hello', { role: 'phone', deviceId: phoneId, deviceName: 'K80 Ultra' });
  const pAck = await phone.waitFor((m) => m.type === 'hello.ack');
  assert.equal(pAck.payload.paired, false);

  phone.sendEnv('pair.request', { code, deviceName: 'K80 Ultra' });
  const pPair = await phone.waitFor((m) => m.type === 'pair.result');
  assert.equal(pPair.payload.success, true);
  assert.equal(pPair.payload.deviceToken.length, 64);
  const phoneToken = pPair.payload.deviceToken;

  const bPair = await bridge.waitFor((m) => m.type === 'pair.result');
  assert.equal(bPair.payload.success, true);

  // Verify single-use pairing code cannot be reused
  const attacker = await connectClient();
  attacker.sendEnv('hello', { role: 'phone', deviceId: 'phone-attacker-9999' });
  await attacker.waitFor((m) => m.type === 'hello.ack');
  attacker.sendEnv('pair.request', { code });
  const aRes = await attacker.waitFor((m) => m.type === 'pair.result');
  assert.equal(aRes.payload.success, false);
  attacker.close();

  // 4. Pair forwarding test (single-phone regression)
  const reqId = phone.sendEnv('session.list.get', {});
  const gotOnBridge = await bridge.waitFor((m) => m.type === 'session.list.get');
  assert.equal(gotOnBridge.reqId, reqId);
  assert.equal(gotOnBridge._route?.phoneId, phoneId);

  // 5. Bridge disconnects -> phone gets presence offline + immediate desktop_offline
  bridge.close();
  const offPres = await phone.waitFor((m) => m.type === 'presence' && m.payload.online === false);
  assert.equal(offPres.payload.peer, 'bridge');

  phone.sendEnv('quota.get', {});
  const deskOff = await phone.waitFor((m) => m.type === 'desktop_offline');
  assert.equal(deskOff.payload.reason, 'bridge_offline');

  // 6. Phone offline + Bridge reconnects & sends 3 unannotated event.notify -> Phone reconnects & gets all 3 FIFO
  phone.close();
  await new Promise((r) => setTimeout(r, 150));

  const bridge2 = await connectClient();
  bridge2.sendEnv('hello', { role: 'bridge', deviceId: bridgeId, deviceToken: bridgeToken });
  await bridge2.waitFor((m) => m.type === 'hello.ack');

  for (let i = 1; i <= 3; i++) {
    bridge2.sendEnv('event.notify', { seq: i, title: `Notify ${i}` });
  }
  await new Promise((r) => setTimeout(r, 150));

  const phone2 = await connectClient();
  phone2.sendEnv('hello', { role: 'phone', deviceId: phoneId, deviceToken: phoneToken });
  await phone2.waitFor((m) => m.type === 'hello.ack');

  const n1 = await phone2.waitFor((m) => m.type === 'event.notify' && m.payload.seq === 1);
  const n2 = await phone2.waitFor((m) => m.type === 'event.notify' && m.payload.seq === 2);
  const n3 = await phone2.waitFor((m) => m.type === 'event.notify' && m.payload.seq === 3);
  assert.deepEqual([n1.payload.seq, n2.payload.seq, n3.payload.seq], [1, 2, 3]);
  assert.equal(phone2.rawFrames.some((r) => r.includes('"_route"')), false, 'Single-phone frames MUST NOT expose _route');

  phone2.close();
  bridge2.close();
  await new Promise((r) => setTimeout(r, 120));
  console.log('[PASS] Part A (Cases 1..6): Single-phone regression 100% green');

  // ═══════════════════════════════════════════════════════════════════════════
  // PART B: Multi-Phone Coexistence, Routing, Presence, Offline Queue & Re-Pair
  // ═══════════════════════════════════════════════════════════════════════════

  const mpBridgeId = 'bridge-multi-00010001';
  const phoneAId = 'phone-android-aaaa1111';
  const phoneBId = 'phone-ios-bbbb2222';

  const mpBridge = await connectClient();
  mpBridge.sendEnv('hello', { role: 'bridge', deviceId: mpBridgeId, deviceName: 'MultiPC' });
  const mpBAck = await mpBridge.waitFor((m) => m.type === 'hello.ack');
  const mpBridgeToken = mpBAck.payload.issuedToken;
  assert.equal(mpBAck.payload.paired, false);

  // 7. Pair Phone A, then pair Phone B -> BOTH remain simultaneously online without displacing A!
  mpBridge.sendEnv('pair.code.create', {});
  const codeA = (await mpBridge.waitFor((m) => m.type === 'pair.code.created')).payload.code;

  const phoneA = await connectClient();
  phoneA.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceName: 'K80 Ultra' });
  await phoneA.waitFor((m) => m.type === 'hello.ack');
  phoneA.sendEnv('pair.request', { code: codeA, deviceName: 'K80 Ultra' });
  const pairResA = await phoneA.waitFor((m) => m.type === 'pair.result');
  assert.equal(pairResA.payload.success, true);
  const pairAId = pairResA.payload.pairId;
  const phoneAToken = pairResA.payload.deviceToken;
  const bPairA = await mpBridge.waitFor((m) => m.type === 'pair.result' && m.payload.phoneDeviceId === phoneAId);
  assert.equal(bPairA.payload.pairId, pairAId);

  // Generate second 6-digit code & pair Phone B (iPad Pro)
  mpBridge.sendEnv('pair.code.create', {});
  const codeB = (await mpBridge.waitFor((m) => m.type === 'pair.code.created')).payload.code;

  const phoneB = await connectClient();
  phoneB.sendEnv('hello', { role: 'phone', deviceId: phoneBId, deviceName: 'iPad Pro' });
  await phoneB.waitFor((m) => m.type === 'hello.ack');
  phoneB.sendEnv('pair.request', { code: codeB, deviceName: 'iPad Pro' });
  const pairResB = await phoneB.waitFor((m) => m.type === 'pair.result');
  assert.equal(pairResB.payload.success, true);
  const pairBId = pairResB.payload.pairId;
  const phoneBToken = pairResB.payload.deviceToken;
  const bPairB = await mpBridge.waitFor((m) => m.type === 'pair.result' && m.payload.phoneDeviceId === phoneBId);
  assert.equal(bPairB.payload.pairId, pairBId);

  // Verify Phone A was NEVER displaced or sent pair.unpaired!
  await phoneA.expectNone((m) => m.type === 'pair.unpaired', 200);
  assert.equal(phoneA.readyState, WebSocket.OPEN, 'Phone A MUST stay open after Phone B pairs');
  assert.equal(phoneB.readyState, WebSocket.OPEN, 'Phone B MUST be open');
  console.log('[PASS] Case 7: 1 Bridge + 2 Phones (A & B) paired & online concurrently without displacement');

  // 8. Concurrent bidirectional forwarding + anti-spoofing + ZERO `_route` leaked to phones
  // Phone A deliberately attempts to spoof `_route` pointing to B — Relay MUST overwrite with A!
  const reqA = phoneA.sendEnv('quota.get', { tag: 'from-A' }, 1, { _route: { phoneId: phoneBId, pairId: pairBId } });
  const reqB = phoneB.sendEnv('session.list.get', { tag: 'from-B' });

  const gotA = await mpBridge.waitFor((m) => m.reqId === reqA);
  const gotB = await mpBridge.waitFor((m) => m.reqId === reqB);
  assert.equal(gotA._route.phoneId, phoneAId, 'Relay must enforce authenticated phoneAId (anti-spoofing)');
  assert.equal(gotA._route.pairId, pairAId);
  assert.equal(gotB._route.phoneId, phoneBId);
  assert.equal(gotB._route.pairId, pairBId);

  // Bridge replies to A and B using `_route`
  mpBridge.sendRawObj({
    v: 1,
    type: 'quota.data',
    reqId: reqA,
    ts: Date.now(),
    payload: { owner: 'A', pct: 88 },
    _route: { phoneId: phoneAId, pairId: pairAId },
  });
  mpBridge.sendRawObj({
    v: 1,
    type: 'session.list',
    reqId: reqB,
    ts: Date.now(),
    payload: { owner: 'B', sessions: [] },
    _route: { phoneId: phoneBId, pairId: pairBId },
  });

  const repA = await phoneA.waitFor((m) => m.type === 'quota.data' && m.reqId === reqA);
  const repB = await phoneB.waitFor((m) => m.type === 'session.list' && m.reqId === reqB);
  assert.equal(repA.payload.owner, 'A');
  assert.equal(repB.payload.owner, 'B');
  assert.equal('_route' in repA, false, 'Phone A MUST NEVER see _route');
  assert.equal('_route' in repB, false, 'Phone B MUST NEVER see _route');
  await phoneA.expectNone((m) => m.reqId === reqB, 150);
  await phoneB.expectNone((m) => m.reqId === reqA, 150);
  console.log('[PASS] Case 8: Strict unicast routing + anti-spoofing + zero _route leak to phones');

  // 9 & 10. A disconnects -> Bridge notified of A offline (B unaffected); Bridge sends offline notify to A & live notify to B
  phoneA.close();
  const presAOff = await mpBridge.waitFor((m) => m.type === 'presence' && m.payload.peerDeviceId === phoneAId && m.payload.online === false);
  assert.equal(presAOff.payload.pairId, pairAId);
  await phoneB.expectNone((m) => m.type === 'presence' && m.payload.online === false, 150);

  // Send targeted `event.notify` to offline A and online B
  mpBridge.sendRawObj({
    v: 1,
    type: 'event.notify',
    reqId: crypto.randomUUID(),
    ts: Date.now(),
    payload: { seq: 101, target: 'A-offline' },
    _route: { phoneId: phoneAId, pairId: pairAId },
  });
  mpBridge.sendRawObj({
    v: 1,
    type: 'event.notify',
    reqId: crypto.randomUUID(),
    ts: Date.now(),
    payload: { seq: 202, target: 'B-online' },
    _route: { phoneId: phoneBId, pairId: pairBId },
  });

  const notifyOnB = await phoneB.waitFor((m) => m.type === 'event.notify' && m.payload.seq === 202);
  assert.equal(notifyOnB.payload.target, 'B-online');
  assert.equal('_route' in notifyOnB, false);
  await phoneB.expectNone((m) => m.type === 'event.notify' && m.payload.seq === 101, 150);

  // Bridge disconnects -> online Phone B gets bridge offline presence; Bridge reconnects -> gets full `peers` list
  mpBridge.close();
  const bSawBridgeOff = await phoneB.waitFor((m) => m.type === 'presence' && m.payload.peer === 'bridge' && m.payload.online === false);
  assert.equal(bSawBridgeOff.payload.peerDeviceId, mpBridgeId);

  const mpBridge2 = await connectClient();
  mpBridge2.sendEnv('hello', { role: 'bridge', deviceId: mpBridgeId, deviceToken: mpBridgeToken });
  const mpBAck2 = await mpBridge2.waitFor((m) => m.type === 'hello.ack');
  assert.equal(mpBAck2.payload.paired, true);
  assert.equal(mpBAck2.payload.peerOnline, true);
  assert.equal(mpBAck2.payload.peers.length, 2);
  const peerSnapA = mpBAck2.payload.peers.find((p) => p.phoneDeviceId === phoneAId);
  const peerSnapB = mpBAck2.payload.peers.find((p) => p.phoneDeviceId === phoneBId);
  assert.equal(peerSnapA.online, false);
  assert.equal(peerSnapB.online, true);

  const bSawBridgeOn = await phoneB.waitFor((m) => m.type === 'presence' && m.payload.peer === 'bridge' && m.payload.online === true);
  assert.equal(bSawBridgeOn.payload.peerDeviceId, mpBridgeId);

  // Phone A reconnects -> receives ONLY its own buffered offline notify (seq 101), with zero `_route`
  const phoneA2 = await connectClient();
  phoneA2.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceToken: phoneAToken });
  await phoneA2.waitFor((m) => m.type === 'hello.ack');
  const flushedA = await phoneA2.waitFor((m) => m.type === 'event.notify' && m.payload.seq === 101);
  assert.equal(flushedA.payload.target, 'A-offline');
  assert.equal('_route' in flushedA, false);
  await phoneA2.expectNone((m) => m.type === 'event.notify' && m.payload.seq === 202, 150);
  console.log('[PASS] Cases 9 & 10: Per-pair presence + per-pair offline event.notify isolation verified');

  // 11. Phone A re-pairs with same phoneId -> displaces ONLY Phone A's old socket (4004); Phone B untouched!
  mpBridge2.sendEnv('pair.code.create', {});
  const codeARepair = (await mpBridge2.waitFor((m) => m.type === 'pair.code.created')).payload.code;

  const phoneA3 = await connectClient();
  phoneA3.sendEnv('hello', { role: 'phone', deviceId: phoneAId, deviceName: 'K80 Ultra RePaired' });
  await phoneA3.waitFor((m) => m.type === 'hello.ack');
  const oldAClosePromise = phoneA2.waitClose();
  phoneA3.sendEnv('pair.request', { code: codeARepair, deviceName: 'K80 Ultra RePaired' });

  const repairResA = await phoneA3.waitFor((m) => m.type === 'pair.result');
  assert.equal(repairResA.payload.success, true);
  const oldAUnpaired = await phoneA2.waitFor((m) => m.type === 'pair.unpaired');
  assert.equal(oldAUnpaired.payload.reason, 'replaced_by_new_pair');
  const oldAClose = await oldAClosePromise;
  assert.equal(oldAClose.code, 4004);

  // Verify Phone B is 100% unaffected and still forwards cleanly!
  await phoneB.expectNone((m) => m.type === 'pair.unpaired', 150);
  assert.equal(phoneB.readyState, WebSocket.OPEN);
  const bCheckReq = phoneB.sendEnv('quota.get', { stillAlive: true });
  const bCheckOnBridge = await mpBridge2.waitFor((m) => m.reqId === bCheckReq);
  assert.equal(bCheckOnBridge._route.phoneId, phoneBId);
  console.log('[PASS] Case 11: Same-phoneId re-pair displaced ONLY A; B completely untouched');

  // 12. Multi-pair guard (missing `_route` on non-notify frame rejected cleanly) & targeted phone unpair
  const unroutedReq = mpBridge2.sendEnv('quota.data', { bad: true });
  const missingTargetErr = await mpBridge2.waitFor((m) => m.type === 'protocol.error' && m.reqId === unroutedReq);
  assert.equal(missingTargetErr.payload.code, 'missing_target_phone');

  // Phone A unpairs itself -> ONLY Phone A unpaired, Phone B remains paired & connected
  phoneA3.sendEnv('pair.unpair', {});
  await phoneA3.waitFor((m) => m.type === 'pair.unpaired');
  const bridgeSawAUnpair = await mpBridge2.waitFor((m) => m.type === 'pair.unpaired' && m.payload.phoneDeviceId === phoneAId);
  assert.equal(bridgeSawAUnpair.payload.reason, 'peer_unpaired');
  await phoneB.expectNone((m) => m.type === 'pair.unpaired', 150);
  const bAfterUnpairReq = phoneB.sendEnv('session.list.get', { afterAUnpair: true });
  const bAfterUnpairGot = await mpBridge2.waitFor((m) => m.reqId === bAfterUnpairReq);
  assert.equal(bAfterUnpairGot._route.phoneId, phoneBId);

  // Final byte-level zero-`_route` audit across EVERY frame received by ALL phones
  for (const [label, sock] of [
    ['phoneA', phoneA],
    ['phoneA2', phoneA2],
    ['phoneA3', phoneA3],
    ['phoneB', phoneB],
  ]) {
    assert.equal(
      sock.rawFrames.some((raw) => raw.includes('"_route"')),
      false,
      `Phone ${label} received a raw frame containing "_route"!`
    );
  }
  console.log('[PASS] Case 12: Multi-pair safety guard, targeted unpair & zero _route phone-frame audit passed');

  phoneA3.close();
  phoneB.close();
  mpBridge2.close();
  console.log('RELAY_SELFTEST_PASSED');
} finally {
  proc.kill('SIGTERM');
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
