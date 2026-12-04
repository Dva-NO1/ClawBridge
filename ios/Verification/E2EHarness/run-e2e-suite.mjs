/**
 * Master Isolated E2E Regression & Recovery Verification Runner (`verifier-e2e`)
 *
 * Usage:
 *   node ios/Verification/E2EHarness/run-e2e-suite.mjs
 *   node ios/Verification/E2EHarness/run-e2e-suite.mjs --with-ios-audit
 */

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';

const bridgeRequire = createRequire(new URL('../../../bridge/package.json', import.meta.url));
const WebSocket = bridgeRequire('ws');
import {
  createIsolatedSandboxBridge,
  LIVE_ALIYUN_RELAY_URL,
  SANDBOX_IPC_PORT,
  SANDBOX_LAN_PORT,
  SANDBOX_UDP_PORT,
} from './sandbox-bridge.mjs';
import { SimulatedIOSClient } from './ios-client-simulator.mjs';
import { runIosCodebaseAudit } from './audit-ios-sources.mjs';

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

async function waitUntil(fn, timeoutMs = 8_000, intervalMs = 80, label = 'condition') {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await fn()) return true;
    await sleep(intervalMs);
  }
  throw new Error(`Timed out (${timeoutMs}ms) waiting for ${label}`);
}

export async function runFullIsolatedE2ESuite({ withIosAudit = false } = {}) {
  const report = {
    startedAt: new Date().toISOString(),
    relayUrl: LIVE_ALIYUN_RELAY_URL,
    sandboxPorts: { ipc: SANDBOX_IPC_PORT, lanWs: SANDBOX_LAN_PORT, lanUdp: SANDBOX_UDP_PORT },
    wanSocketConnectionsUsed: 0,
    cases: [],
    iosStaticAudit: null,
  };

  const logCase = (id, title, details) => {
    report.cases.push({ id, title, passed: true, details });
    console.log(`✅ [${id}] ${title}`);
  };

  const bridge = await createIsolatedSandboxBridge({
    relayUrl: LIVE_ALIYUN_RELAY_URL,
    ipcPort: SANDBOX_IPC_PORT,
    lanPort: SANDBOX_LAN_PORT,
    udpPort: SANDBOX_UDP_PORT,
    enableWanOnBoot: true,
    enableLanOnBoot: true,
  });

  const iosStorageDir = path.join(bridge.tempRoot, 'ios-device-sandbox');
  fs.mkdirSync(iosStorageDir, { recursive: true });

  let phone = new SimulatedIOSClient({
    storageDir: iosStorageDir,
    defaultRelayUrl: LIVE_ALIYUN_RELAY_URL,
    lanDiscoveryPort: SANDBOX_UDP_PORT,
  });

  try {
    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-1: Live Aliyun WSS Relay Small-Account Enrollment, 6-Digit Pairing & 4-Pool Sync
    // ═══════════════════════════════════════════════════════════════════════════
    await waitUntil(
      () => bridge.relayClient.authenticated && Boolean(bridge.relayClient.currentPairingCode),
      15_000,
      100,
      'Sandbox Bridge authenticated + 6-digit code on live Aliyun Relay'
    );
    report.wanSocketConnectionsUsed += 1; // Bridge WAN #1
    const wanPairCode = bridge.relayClient.currentPairingCode;
    assert.match(wanPairCode, /^\d{6}$/, 'Live Aliyun Relay must issue 6-digit pairing code');

    const helloRes = await phone.connectWan({ relayUrl: LIVE_ALIYUN_RELAY_URL });
    report.wanSocketConnectionsUsed += 1; // Phone WAN #2
    assert.equal(helloRes.ok, true);
    assert.equal(helloRes.paired, false, 'Fresh test-ios-phone-* must start unpaired');

    // Verify `client.mode` was NOT sent prematurely before pairing (#17 guardrail)
    assert.equal(
      phone.sentFramesLog.some((f) => f.type === 'client.mode'),
      false,
      'Unpaired WAN client must NOT send client.mode before pairing'
    );

    phone.sendEnvelope('pair.request', {
      code: wanPairCode,
      deviceName: phone.deviceName,
    });
    const wanPairRes = await phone.waitForFrame((f) => f.type === 'pair.result', 10_000, 'WAN pair.result');
    assert.equal(wanPairRes.payload.success, true, 'WAN 6-digit pairing must succeed');
    assert.match(phone.keychain.wanDeviceToken, /^[0-9a-f]{64}$/, 'WAN deviceToken must be 64-char hex');
    assert.equal(phone.keychain.wanPairedBridgeId, bridge.bridgeDeviceId);

    // Wait for automatic initial sync across real Aliyun WSS Relay
    await waitUntil(
      () =>
        phone.quota?.available === true &&
        phone.sessions.length >= 3 &&
        phone.models.antigravity.length >= 2 &&
        phone.models.codex.length >= 2 &&
        phone.models.dsh.length >= 1,
      12_000,
      100,
      '4-pool quota + 3-engine sessions + model catalog over live Aliyun Relay'
    );
    assert.ok(phone.quota.gemini?.window5h && phone.quota.claudeGpt?.window5h, 'Antigravity Gemini & Claude/GPT pools present');
    assert.equal(phone.quota.codexOpenAi?.available, true, 'Codex OpenAI pool present');
    assert.equal(phone.quota.dshQuota?.available, true, 'DSH account balance pool present');

    logCase('E2E-1', '真实阿里云中继小号配对与四池额度/三引擎目录全链路互通', {
      bridgeDeviceId: bridge.bridgeDeviceId,
      phoneDeviceId: phone.keychain.deviceId,
      sessionsSynced: phone.sessions.length,
      quotaPools: ['gemini', 'claudeGpt', 'codexOpenAi', 'dshQuota'],
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-2: Isolated LAN Direct (29891/29892) Discovery, Security Lockout & Dual-Token Isolation
    // ═══════════════════════════════════════════════════════════════════════════
    const savedWanTokenBeforeLan = phone.keychain.wanDeviceToken;

    // 2a. UDP broadcast discovery on sandbox 29892 -> zero token leakage
    const discovered = await phone.discoverLanViaUdp({ host: '127.0.0.1', port: SANDBOX_UDP_PORT });
    assert.ok(discovered, 'UDP discovery on 29892 must find sandbox bridge');
    assert.equal(discovered.port, SANDBOX_LAN_PORT);
    assert.equal(discovered.deviceId, bridge.bridgeDeviceId);
    assert.equal('lanToken' in discovered.raw, false, 'UDP discovery MUST NOT leak lanToken');
    assert.equal('deviceToken' in discovered.raw, false, 'UDP discovery MUST NOT leak deviceToken');
    assert.equal('code' in discovered.raw, false, 'UDP discovery MUST NOT leak pairing code');

    // 2b. Rogue unauthenticated business frame rejected with 4003
    {
      const rogue = new WebSocket(`ws://127.0.0.1:${SANDBOX_LAN_PORT}`);
      await new Promise((res, rej) => { rogue.once('open', res); rogue.once('error', rej); });
      const closeP = new Promise((res) => rogue.once('close', (code) => res(code)));
      rogue.send(JSON.stringify({ v: 1, type: 'session.list.get', reqId: 'rogue-1', ts: Date.now(), payload: {} }));
      const rogueCloseCode = await closeP;
      assert.equal(rogueCloseCode, 4003, 'Unauthenticated LAN frame must close with 4003');
    }

    // 2c. 5 consecutive wrong pairing codes trigger 4029 lockout (ONLY on local sandbox LAN!)
    {
      const brute = new WebSocket(`ws://127.0.0.1:${SANDBOX_LAN_PORT}`);
      await new Promise((res, rej) => { brute.once('open', res); brute.once('error', rej); });
      let fifthReply = null;
      const closeP = new Promise((res) => brute.once('close', (code) => res(code)));
      for (let i = 1; i <= 5; i++) {
        const msgP = new Promise((res) => brute.once('message', (d) => res(JSON.parse(d.toString()))));
        brute.send(JSON.stringify({
          v: 1,
          type: 'pair.request',
          reqId: `brute-${i}`,
          ts: Date.now(),
          payload: { code: '000000', deviceId: 'attacker-sim', deviceName: 'BruteSim' },
        }));
        const reply = await msgP;
        if (i === 5) fifthReply = reply;
      }
      assert.equal(fifthReply.payload.code, 'rate_limited');
      assert.equal(await closeP, 4029, '5th wrong LAN pair code must close with 4029');
      // Clear local sandbox IP lockout map so legitimate pairing on 127.0.0.1 proceeds
      bridge.lanServer.ipFailures.clear();
    }

    // 2d. Switch phone from WAN -> LAN (verifies WAN closed with 1000 before LAN opens!)
    const lanPairCode = bridge.lanServer.currentPairingCode;
    assert.match(lanPairCode, /^\d{6}$/);
    const lanPairRes = await phone.connectLan({
      host: '127.0.0.1',
      port: SANDBOX_LAN_PORT,
      submitPairCode: lanPairCode,
    });
    assert.equal(lanPairRes.ok, true);
    assert.match(phone.keychain.lanToken, /^[0-9a-f]{64}$/, 'LAN lanToken must be 64-char hex');
    assert.equal(
      phone.keychain.wanDeviceToken,
      savedWanTokenBeforeLan,
      'LAN pairing MUST NEVER overwrite WAN deviceToken'
    );
    const wanCloseEvent = phone.socketHistory.find((e) => e.mode === 'wan' && e.event === 'close');
    assert.equal(wanCloseEvent?.code, 1000, 'Switching WAN->LAN must close WAN socket with code 1000 first');

    logCase('E2E-2', '内网沙盒(29891/29892) UDP发现、4003/4029安全防护与内外网双凭证隔离', {
      lanPort: SANDBOX_LAN_PORT,
      udpPort: SANDBOX_UDP_PORT,
      wanCloseCodeBeforeSwitch: wanCloseEvent.code,
      wanTokenPreserved: true,
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-3: Full Business Loop (Create Project, Open/Stream, Model Switch, Chat, Metrics, 256KB Upload/Download, .apk P5)
    // ═══════════════════════════════════════════════════════════════════════════
    // 3a. Create new Codex project inside sandbox workspace
    const { reqId: createProjReq } = phone.sendEnvelope('project.create', {
      projectName: 'ios-e2e-created-demo',
      source: 'codex',
      modelId: 'gpt-6.2-sol#medium',
      modelLabel: 'GPT-6.2 Sol (Medium)',
      initialPrompt: '请初始化沙盒测试模块',
    });
    const projAck = await phone.waitForFrame(
      (f) => f.type === 'project.create.ack' && f.reqId === createProjReq,
      8_000,
      'project.create.ack'
    );
    assert.equal(projAck.payload.ok, true);
    assert.ok(fs.existsSync(projAck.payload.workspacePath), 'Created project folder must exist inside sandbox workspace');

    // 3b. Open main Codex session + receive snapshot + 26-field metrics
    const mainSid = bridge.fixtures.codexSessionId;
    phone.openSession(mainSid, 'codex');
    await waitUntil(
      () => phone.activeDetail?.session?.id === mainSid && phone.activeDetail.messages.length >= 2 && Boolean(phone.activeMetrics),
      8_000,
      80,
      'session.stream snapshot + metrics.data'
    );
    assert.equal(phone.activeMetrics.ttftMs, 215);
    assert.equal(phone.activeMetrics.decodeTps, 68.4);
    assert.equal(typeof phone.activeMetrics.estCostSession, 'number');

    // 3c. Model switch + `pendingModelSwitch` anti-rollback guard
    const { reqId: modReq } = phone.switchSessionModel(mainSid, 'codex', 'gpt-6.2-sol#medium', 'GPT-6.2 Sol (Medium)');
    const modAck = await phone.waitForFrame((f) => f.type === 'session.model.ack' && f.reqId === modReq, 6_000, 'session.model.ack');
    assert.equal(modAck.payload.ok, true);
    assert.equal(phone.activeDetail.session.currentModelId, 'gpt-6.2-sol#medium');

    // 3d. Send chat + quick command + live stream tail
    const { reqId: chatReq } = phone.sendChat(mainSid, 'codex', '执行小号端到端对话验证');
    const chatAck = await phone.waitForFrame((f) => f.type === 'chat.ack' && f.reqId === chatReq, 6_000, 'chat.ack');
    assert.equal(chatAck.payload.ok, true);
    assert.equal(chatAck.payload.appliedModelId, 'gpt-6.2-sol#medium');

    const { reqId: quickReq } = phone.sendEnvelope('quick.command', {
      sessionId: mainSid,
      source: 'codex',
      commandKey: 'report_progress',
    });
    const quickAck = await phone.waitForFrame((f) => f.type === 'chat.ack' && f.reqId === quickReq, 6_000, 'quick.command chat.ack');
    assert.equal(quickAck.payload.ok, true);

    bridge.emitLiveStreamChunk(mainSid, '正在汇总当前进度...', 'streaming');
    await waitUntil(
      () => phone.activeDetail.messages.some((m) => m.id === 'cdp-live-tail' && m.status === 'streaming'),
      4_000,
      50,
      'live_tail streaming message'
    );

    // 3e. 600KB multi-chunk upload (`256KB * 2 + 88KB = 3 chunks`) -> verify exact SHA-256 on sandbox disk
    const uploadBytes = crypto.randomBytes(600 * 1024);
    const uploadSha256 = crypto.createHash('sha256').update(uploadBytes).digest('hex');
    const upAck = await phone.uploadBufferInChunks({
      sessionId: mainSid,
      source: 'codex',
      fileName: 'ios-photo-burst.png',
      mimeType: 'image/png',
      buffer: uploadBytes,
      deliverToChat: false, // file-only mode
      promptText: '',
    });
    assert.equal(upAck.ok, true);
    const savedUploadDiskPath = upAck.savedPath.replace(/\//g, path.sep);
    const diskSha256 = crypto.createHash('sha256').update(fs.readFileSync(savedUploadDiskPath)).digest('hex');
    assert.equal(diskSha256, uploadSha256, 'Reassembled 600KB multi-chunk upload SHA-256 must match 100%');

    // 3f. Artifact preview (`canDownloadFile` wire key) + 600KB multi-chunk download + `.apk` P5 platform block
    phone.sendEnvelope('artifact.get', { sessionId: mainSid, artifactId: 'art-diff-1', mode: 'preview' });
    await waitUntil(() => phone.previewArtifact?.artifactId === 'art-diff-1', 5_000, 50, 'artifact.data preview');
    assert.equal(phone.previewArtifact.canDownloadFile, true, 'Bridge wire field canDownloadFile must be true');
    assert.equal(phone.previewArtifact.canDownload, true);

    phone.sendEnvelope('artifact.get', { sessionId: mainSid, artifactId: 'art-zip-600k', mode: 'download' });
    await waitUntil(
      () => phone.completedDownloads.some((d) => d.fileName === 'bundle-diagnostic.zip'),
      8_000,
      50,
      '600KB 3-chunk artifact download'
    );
    const zipDl = phone.completedDownloads.find((d) => d.fileName === 'bundle-diagnostic.zip');
    assert.equal(zipDl.sha256, bridge.fixtures.multiChunkSha256, 'Downloaded 600KB artifact SHA-256 must match 100%');

    phone.sendEnvelope('artifact.get', { sessionId: mainSid, artifactId: 'art-apk-demo', mode: 'download' });
    await waitUntil(
      () => phone.completedDownloads.some((d) => d.fileName === 'demo-release.apk'),
      5_000,
      50,
      '.apk P5 download'
    );
    const apkDl = phone.completedDownloads.find((d) => d.fileName === 'demo-release.apk');
    assert.equal(apkDl.exportPolicy.canDirectInstall, false, 'P5: iOS MUST prohibit direct .apk installation');
    assert.ok(apkDl.exportPolicy.actions.includes('ShareSheet'), 'P5: .apk must offer ShareSheet/AirDrop export');

    phone.sendEnvelope('file.download', {
      sessionId: mainSid,
      filePath: `file://${bridge.fixtures.sampleMarkdownPath.replace(/\\/g, '/')}`,
    });
    await waitUntil(
      () => phone.completedDownloads.some((d) => d.fileName === 'architecture-summary.md'),
      5_000,
      50,
      'file:// direct download'
    );

    logCase('E2E-3', '新建项目、流式会话、模型切换防回跳、26项指标、600KB分片上传下载及P5(.apk)合规导出', {
      createdProjectDir: projAck.payload.workspacePath,
      uploadBytes: uploadBytes.length,
      downloadBytes: zipDl.sizeBytes,
      apkDirectInstallBlocked: !apkDl.exportPolicy.canDirectInstall,
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-4: Tiered Approval + Mandatory PIN Baseline + Face ID (`hasPin` Precondition & PIN Fallback)
    // ═══════════════════════════════════════════════════════════════════════════
    const approvalsExecBefore = bridge.executionLedger.approvals.length;

    // 4a. Low-risk approval -> lockscreen quick approve (`pinVerified: false`) succeeds immediately
    const lowAppr = bridge.emitCodexApproval({ commandPreview: 'git status && npm test' });
    assert.equal(lowAppr.riskLevel, 'low');
    await waitUntil(
      () => phone.postedNotifications.some((n) => n.approvalId === lowAppr.approvalId),
      5_000,
      50,
      'low-risk notification arrived'
    );
    const lowNotif = phone.postedNotifications.find((n) => n.approvalId === lowAppr.approvalId);
    assert.equal(lowNotif.unCategoryId, 'CLAWBRIDGE_APPROVAL_LOW');
    const lowActRes = phone.triggerLockscreenNotificationAction(lowNotif, 'APPROVE_LOW');
    assert.equal(lowActRes.sentOnWire, true);
    await waitUntil(
      () => phone.resolvedApprovalIds.includes(lowAppr.approvalId),
      5_000,
      50,
      'low-risk approval.ack ok=true'
    );
    assert.equal(bridge.executionLedger.approvals.length, approvalsExecBefore + 1);

    // 4b. High-risk approval -> MUST block lockscreen bypass, block unverified wire request (`pin_required`),
    //     block Face ID when `hasPin == false`, fallback to PIN on Face ID cancel, and execute ONLY after valid PIN!
    const highAppr1 = bridge.emitCodexApproval({
      commandPreview: 'powershell -ExecutionPolicy Bypass -File deploy.ps1 && rm -rf ./build',
    });
    assert.equal(highAppr1.riskLevel, 'high');
    await waitUntil(
      () => phone.postedNotifications.some((n) => n.approvalId === highAppr1.approvalId),
      5_000,
      50,
      'high-risk notification arrived'
    );
    const highNotif1 = phone.postedNotifications.find((n) => n.approvalId === highAppr1.approvalId);
    assert.equal(highNotif1.unCategoryId, 'CLAWBRIDGE_APPROVAL_HIGH');

    // Lockscreen tap MUST NOT send wire approval — must open foreground App gate!
    const highLockRes = phone.triggerLockscreenNotificationAction(highNotif1, 'APPROVE_HIGH');
    assert.equal(highLockRes.sentOnWire, false, 'High-risk lockscreen action MUST NOT approve without PIN');
    assert.equal(highLockRes.openedForegroundApp, true);

    // Unverified wire attempt (`pinVerified: false`) -> Bridge MUST block with `code: "pin_required"`!
    phone.activeApprovalGate = null;
    const { reqId: unverifiedReq } = phone.sendEnvelope('approval.respond', {
      approvalId: highAppr1.approvalId,
      sessionId: mainSid,
      decision: 'approve',
      pinVerified: false,
    });
    const blockedAck = await phone.waitForFrame(
      (f) => f.type === 'approval.ack' && f.reqId === unverifiedReq,
      5_000,
      'Bridge pin_required rejection'
    );
    assert.equal(blockedAck.payload.ok, false);
    assert.equal(blockedAck.payload.code, 'pin_required', 'Bridge MUST return pin_required when pinVerified=false on high risk');
    assert.equal(
      bridge.executionLedger.approvals.length,
      approvalsExecBefore + 1,
      'Bridge MUST NOT execute high-risk command without PIN'
    );
    assert.equal(
      phone.activeApprovalGate?.forcedByBridgePinRequired,
      true,
      'Client must immediately open PIN gate upon receiving pin_required'
    );

    // Attempt Face ID BEFORE setting a PIN (`hasPin == false`) -> MUST be rejected!
    assert.equal(phone.hasPin, false);
    const bioWithoutPin = phone.authenticateWithBiometrics({ simulatedResult: 'success' });
    assert.equal(bioWithoutPin.ok, false, 'Face ID MUST be rejected when hasPin == false');
    assert.equal(bioWithoutPin.code, 'pin_baseline_required');
    assert.equal(bioWithoutPin.requiresPinSetup, true);

    // Setup 6-digit PIN `"246810"` -> then test Face ID cancel seamlessly falling back to PIN keypad!
    phone.setupOrUpdatePin('246810');
    assert.equal(phone.hasPin, true);

    const bioCancelled = phone.authenticateWithBiometrics({ simulatedResult: 'userCancel' });
    assert.equal(bioCancelled.ok, false);
    assert.equal(bioCancelled.fallbackToPin, true, 'Cancelled Face ID must fall back cleanly to PIN entry');

    const wrongPin = phone.verifyPin('000000');
    assert.equal(wrongPin.ok, false);

    const rightPin = phone.verifyPin('246810');
    assert.equal(rightPin.ok, true);
    phone.submitHighRiskApproveWithReceipt(highAppr1.approvalId, mainSid, rightPin.receipt);
    await waitUntil(
      () => phone.resolvedApprovalIds.includes(highAppr1.approvalId),
      5_000,
      50,
      'high-risk approval #1 ack after PIN verification'
    );
    assert.equal(bridge.executionLedger.approvals.length, approvalsExecBefore + 2);

    // 4c. Second high-risk approval with `hasPin == true` + Face ID success -> unlocks PIN baseline & executes
    const highAppr2 = bridge.emitCodexApproval({ commandPreview: 'rm -rf ./dist_temp' });
    await waitUntil(() => phone.pendingApprovals.some((a) => a.approvalId === highAppr2.approvalId), 5_000, 50, 'highAppr2 pending');
    const bioOk = phone.authenticateWithBiometrics({ simulatedResult: 'success' });
    assert.equal(bioOk.ok, true);
    phone.submitHighRiskApproveWithReceipt(highAppr2.approvalId, mainSid, bioOk.receipt);
    await waitUntil(() => phone.resolvedApprovalIds.includes(highAppr2.approvalId), 5_000, 50, 'highAppr2 resolved via Face ID + PIN baseline');
    assert.equal(bridge.executionLedger.approvals.length, approvalsExecBefore + 3);

    logCase('E2E-4', '高低风险分级审批、无PIN拒止(pin_required)、未设PIN禁FaceID、FaceID取消回退PIN及校验放行闭环', {
      lowRiskApprovedWithoutPin: lowAppr.approvalId,
      highRiskBlockedCode: blockedAck.payload.code,
      biometricBlockedWithoutPinCode: bioWithoutPin.code,
      highRiskApprovedViaPin: highAppr1.approvalId,
      highRiskApprovedViaFaceIdAfterPinSetup: highAppr2.approvalId,
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-5: Recovery Scenario 1 — Kill App + Live Aliyun Relay FIFO Offline Queue Replay + Dedup
    // ═══════════════════════════════════════════════════════════════════════════
    // Switch phone to live Aliyun WAN first so Relay tracks phone presence -> offline transition
    const wanBeforeKill = await phone.connectWan({ relayUrl: LIVE_ALIYUN_RELAY_URL });
    report.wanSocketConnectionsUsed += 1; // Phone WAN #3
    assert.equal(wanBeforeKill.ok, true);
    assert.equal(wanBeforeKill.paired, true);
    await waitUntil(() => bridge.relayClient.peerOnline === true, 8_000, 80, 'Bridge sees phone online on WAN');

    // Save unsent chat draft before killing app
    phone.saveDraft(mainSid, '杀后台前未发送的草稿内容_0ms恢复');
    const notifCountBeforeKill = phone.postedNotifications.length;

    // Kill iOS process -> abrupt disconnect -> wait for Aliyun Relay to mark phone offline
    phone = phone.killProcessAndColdRelaunch();
    await waitUntil(() => bridge.relayClient.peerOnline === false, 10_000, 100, 'Aliyun Relay marks killed phone offline');

    // Emit 4 ordered notifications while phone is completely dead/offline!
    // BridgeTransportRouter buffers them BOTH in Aliyun Relay `offlineQueue` (200 FIFO) AND `lanServer.offlineNotifyQueue`!
    const offlineApprLow = bridge.emitCodexApproval({ commandPreview: 'git log -n 3' }); // #1 approval.pending (low)
    const nDone = bridge.notificationEngine.pushNotify({
      category: 'task.done',
      title: '离线期间任务完成',
      body: '单测全部通过',
      sessionId: mainSid,
      source: 'codex',
      project: 'ios-codex-app',
    }); // #2 task.done
    const nErr = bridge.notificationEngine.pushNotify({
      category: 'task.error',
      title: '离线期间构建告警',
      body: '子步骤返回码 1',
      sessionId: mainSid,
      source: 'codex',
      project: 'ios-codex-app',
    }); // #3 task.error
    const offlineApprHigh = bridge.emitCodexApproval({ commandPreview: 'del /f /q C:\\sandbox\\temp.log' }); // #4 approval.pending (high)
    await sleep(600); // Ensure all 4 frames have landed in live Aliyun Relay's FIFO queue

    // Verify cold-relaunched client restored persisted draft, PIN, WAN & LAN credentials from disk 0ms
    assert.equal(phone.getDraft(mainSid), '杀后台前未发送的草稿内容_0ms恢复');
    assert.equal(phone.hasPin, true);
    assert.equal(phone.isWanPaired, true);
    assert.equal(phone.isLanPaired, true);

    // Cold-relaunched phone connects to live Aliyun Relay -> receives all 4 queued `event.notify` in strict FIFO order!
    const coldWanRes = await phone.connectWan({ relayUrl: LIVE_ALIYUN_RELAY_URL });
    report.wanSocketConnectionsUsed += 1; // Phone WAN #4
    assert.equal(coldWanRes.ok, true);
    assert.equal(coldWanRes.paired, true);

    await waitUntil(
      () => phone.postedNotifications.length >= 4,
      10_000,
      80,
      '4 FIFO offline notifications flushed from live Aliyun Relay'
    );
    const flushedSeqs = phone.postedNotifications.slice(0, 4).map((n) => n.seq);
    const sortedSeqs = [...flushedSeqs].sort((a, b) => a - b);
    assert.deepEqual(flushedSeqs, sortedSeqs, `Offline queue must replay in strict FIFO order, got ${JSON.stringify(flushedSeqs)}`);
    assert.equal(flushedSeqs.length, 4);

    // Verify `seen_notify_ids` suppresses duplicate replay & 15s `task.done` cooldown suppresses duplicate done ping
    const countAfterFlush = phone.postedNotifications.length;
    phone._handleEventNotify({ notifyId: nDone.notifyId, category: 'task.done', sessionId: mainSid, source: 'codex' }, 'dup-1');
    phone._handleEventNotify({ notifyId: crypto.randomUUID(), category: 'task.done', sessionId: mainSid, source: 'codex' }, 'dup-15s');
    assert.equal(
      phone.postedNotifications.length,
      countAfterFlush,
      'seen_notify_ids & 15s per-session task.done cooldown must suppress duplicate banners'
    );
    void notifCountBeforeKill;
    void nErr;

    logCase('E2E-5', '杀后台冷启动恢复：真实阿里云中继离线队列严格FIFO重放、草稿/凭证持久化与notifyId/15s防重', {
      flushedFifoSeqs: flushedSeqs,
      draftRestored: phone.getDraft(mainSid),
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-6: Recovery Scenario 2 — Mid-Generation & Post-Approval Network Drop (0 Duplicate Execution!)
    // ═══════════════════════════════════════════════════════════════════════════
    phone.openSession(mainSid, 'codex');
    bridge.setSessionGenerating(mainSid, true);

    // Send 1 chat message and approve `offlineApprLow` & `offlineApprHigh` BEFORE sudden network drop
    phone.sendChat(mainSid, 'codex', '断网前唯一一次发送指令');
    await waitUntil(() => bridge.executionLedger.chats.some((c) => c.text === '断网前唯一一次发送指令'), 8_000, 60, 'chat executed once');
    const chatExecCountBeforeDrop = bridge.executionLedger.chats.length;

    phone.submitLowRiskQuickApprove(offlineApprLow.approvalId, mainSid);
    const pinOkForHigh = phone.verifyPin('246810');
    phone.submitHighRiskApproveWithReceipt(offlineApprHigh.approvalId, mainSid, pinOkForHigh.receipt);
    await waitUntil(
      () =>
        phone.resolvedApprovalIds.includes(offlineApprLow.approvalId) &&
        phone.resolvedApprovalIds.includes(offlineApprHigh.approvalId),
      8_000,
      60,
      'offline approvals resolved once before drop'
    );
    const apprExecCountBeforeDrop = bridge.executionLedger.approvals.length;

    // Simulate sudden network drop mid-generation!
    phone.simulateSuddenDisconnect();
    await sleep(300);

    // Reconnect on LAN (`127.0.0.1:29891`) -> must recover `generating` metrics state & execute ZERO duplicate writes!
    const dropRecoverRes = await phone.connectLan({ host: '127.0.0.1', port: SANDBOX_LAN_PORT });
    assert.equal(dropRecoverRes.ok, true);
    await waitUntil(
      () => phone.activeMetrics?.sessionId === mainSid && phone.activeMetrics?.state === 'generating',
      6_000,
      60,
      'mid-generation state recovered after network drop'
    );
    await sleep(400);

    assert.equal(
      bridge.executionLedger.chats.length,
      chatExecCountBeforeDrop,
      'IDEMPOTENCY VIOLATION: Reconnect re-executed chat.send!'
    );
    assert.equal(
      bridge.executionLedger.approvals.length,
      apprExecCountBeforeDrop,
      'IDEMPOTENCY VIOLATION: Reconnect re-executed resolved approval.respond!'
    );

    // Attempting duplicate approve on already-resolved ID must be locally blocked with 0 wire sends
    const dupApproveAttempt = phone.submitLowRiskQuickApprove(offlineApprLow.approvalId, mainSid);
    assert.equal(dupApproveAttempt.sentOnWire, false);
    assert.equal(dupApproveAttempt.deduplicated, true);
    bridge.setSessionGenerating(mainSid, false);

    logCase('E2E-6', '断网重连恢复：生成中(generating)指标无损续接，已执行聊天与审批指令 0 重复执行', {
      recoveredMetricsState: 'generating',
      duplicateChatExecutions: bridge.executionLedger.chats.length - chatExecCountBeforeDrop,
      duplicateApprovalExecutions: bridge.executionLedger.approvals.length - apprExecCountBeforeDrop,
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-7: Recovery Scenario 3 — Wi-Fi <-> 5G Smart Roaming, Outside Wi-Fi Fallback & Dual-Queue Dedup
    // ═══════════════════════════════════════════════════════════════════════════
    // Note: Connecting to LAN in E2E-6 ALSO flushed `lanServer.offlineNotifyQueue` (which held the exact same 4
    // `event.notify` frames from E2E-5!). Verify `seen_notify_ids` + `resolved_approval_ids` suppressed 100% of them!
    assert.equal(
      phone.postedNotifications.length,
      countAfterFlush,
      'Dual-channel offlineNotifyQueue flush on LAN switch MUST produce 0 duplicate notifications'
    );
    assert.equal(
      phone.pendingApprovals.some((a) => a.approvalId === offlineApprLow.approvalId || a.approvalId === offlineApprHigh.approvalId),
      false,
      'Resolved approvals MUST NOT resurrect as zombie cards when secondary channel flushes stale event.notify'
    );

    // 7a. Roam to 5G Cellular -> auto-switches LAN -> live Aliyun WAN (closing LAN with 1000)
    const roamTo5g = await phone.handlePhysicalNetworkChange({
      kind: 'cellular',
      networkKey: 'cellular-5g-tower-1',
      label: '5G',
    });
    report.wanSocketConnectionsUsed += 1; // Phone WAN #5
    assert.equal(roamTo5g.switchedTo, 'wan');
    assert.equal(phone.activeMode, 'wan');

    // 7b. Join outside public Wi-Fi (PC unreachable on port 29999) -> auto-probes LAN, misses, falls back to WAN & remembers key!
    // Temporarily clear lanKnownIp so it probes only the unreachable outside Wi-Fi port
    const savedKnownIp = phone.settings.lanKnownIp;
    phone.settings.lanKnownIp = '';
    phone.lanDiscoveryPort = 29998; // unreachable UDP on outside Wi-Fi
    const roamOutsideWifi = await phone.handlePhysicalNetworkChange(
      { kind: 'wifi', networkKey: 'wifi-coffee-shop', label: 'CoffeeShop-WiFi' },
      { lanProbeHost: '127.0.0.1', lanPort: 29999 }
    );
    report.wanSocketConnectionsUsed += 1; // Phone WAN #6
    assert.equal(roamOutsideWifi.switchedTo, 'wan_fallback');
    assert.equal(phone.autoProbeFailedNetworkKey, 'wifi-coffee-shop');
    assert.equal(phone.activeMode, 'wan');

    // Re-evaluating on the SAME outside Wi-Fi must NOT re-probe LAN (anti-oscillation!)
    const repeatOutsideCheck = await phone.handlePhysicalNetworkChange(
      { kind: 'wifi', networkKey: 'wifi-coffee-shop', label: 'CoffeeShop-WiFi' },
      { lanProbeHost: '127.0.0.1', lanPort: 29999 }
    );
    assert.equal(repeatOutsideCheck.switchedTo, 'keep', 'Must remember failed Wi-Fi key and avoid ping-pong loop');

    // 7c. Return to Home Wi-Fi -> auto-switches WAN -> LAN cleanly, then back to WAN for final unpair cleanup
    phone.settings.lanKnownIp = savedKnownIp;
    phone.lanDiscoveryPort = SANDBOX_UDP_PORT;
    const roamHomeWifi = await phone.handlePhysicalNetworkChange(
      { kind: 'wifi', networkKey: 'wifi-home-office', label: 'Home-WiFi' },
      { lanProbeHost: '127.0.0.1', lanPort: SANDBOX_LAN_PORT }
    );
    assert.equal(roamHomeWifi.switchedTo, 'lan');
    assert.equal(phone.activeMode, 'lan');

    assert.equal(
      bridge.executionLedger.chats.length,
      chatExecCountBeforeDrop,
      'Zero duplicate chat executions across 4 network handovers'
    );
    assert.equal(
      bridge.executionLedger.approvals.length,
      apprExecCountBeforeDrop,
      'Zero duplicate approval executions across 4 network handovers'
    );

    logCase('E2E-7', '切网恢复(Wi-Fi↔5G)：单活Socket(Close 1000)、陌生Wi-Fi自动回退防死循环与双通道离线队列零重放', {
      outsideWifiFallbackKey: 'wifi-coffee-shop',
      wanConnectionsBudgetCheck: `${report.wanSocketConnectionsUsed} <= 8`,
    });

    // ═══════════════════════════════════════════════════════════════════════════
    // E2E-8: Clean Unpair Teardown, Token Redaction Audit & Production Zero-Touch Proof
    // ═══════════════════════════════════════════════════════════════════════════
    // 8a. Audit sandbox Local IPC `/api/status` & Bridge logs for zero 64-hex token leakage
    const ipcToken = bridge.getIpcToken();
    const ipcRes = await fetch(`http://127.0.0.1:${SANDBOX_IPC_PORT}/api/status`, {
      headers: { 'X-ClawBridge-Token': ipcToken },
    });
    assert.equal(ipcRes.status, 200);
    const rawIpcText = await ipcRes.text();
    assert.equal(rawIpcText.includes(savedWanTokenBeforeLan), false, 'IPC /api/status MUST NOT leak WAN deviceToken');
    assert.equal(rawIpcText.includes(phone.keychain.lanToken), false, 'IPC /api/status MUST NOT leak LAN lanToken');

    const recentLogsJoined = bridge.getRecentLogs().join('\n');
    assert.equal(recentLogsJoined.includes(savedWanTokenBeforeLan), false, 'Bridge logs MUST NOT leak WAN deviceToken');
    assert.equal(recentLogsJoined.includes(phone.keychain.lanToken), false, 'Bridge logs MUST NOT leak LAN lanToken');

    // 8b. Unpair LAN & unpair live Aliyun WAN pair so zero stale test pairs remain on Aliyun Relay!
    phone.sendEnvelope('pair.unpair', {});
    await phone.waitForFrame((f) => f.type === 'pair.unpaired', 5_000, 'LAN pair.unpaired').catch(() => {});

    await phone.connectWan({ relayUrl: LIVE_ALIYUN_RELAY_URL });
    report.wanSocketConnectionsUsed += 1; // Phone WAN #7 (<= 8 budget!)
    assert.ok(report.wanSocketConnectionsUsed <= 8, `WAN socket budget exceeded: ${report.wanSocketConnectionsUsed}`);
    phone.sendEnvelope('pair.unpair', {});
    const wanUnpaired = await phone.waitForFrame((f) => f.type === 'pair.unpaired', 8_000, 'WAN pair.unpaired');
    assert.ok(wanUnpaired, 'Live Aliyun Relay temporary pair must unpair cleanly');
    await phone.closeActiveTransport(1000, 'e2e_finished');

    // 8c. Verify production `%APPDATA%\clawbridge` was 100% untouched!
    bridge.verifyProductionUntouched();

    logCase('E2E-8', '收尾解绑清理、64位Token全链路脱敏审计与本机生产大号(%APPDATA%\\clawbridge)零触碰校验', {
      wanSocketsTotal: report.wanSocketConnectionsUsed,
      productionUntouched: true,
    });

    if (withIosAudit) {
      report.iosStaticAudit = runIosCodebaseAudit();
      if (!report.iosStaticAudit.ok) {
        console.error('❌ iOS Static Codebase Audit Failed:', report.iosStaticAudit.failed);
        process.exitCode = 1;
      } else {
        console.log(`✅ [IOS-AUDIT] All ${report.iosStaticAudit.total} iOS static security/recovery/platform checks passed (${report.iosStaticAudit.swiftFileCount} Swift files)!`);
      }
    }

    report.completedAt = new Date().toISOString();
    report.ok = !withIosAudit || Boolean(report.iosStaticAudit?.ok);
    return report;
  } finally {
    await phone.closeActiveTransport(1000, 'cleanup').catch(() => {});
    await bridge.shutdown();
  }
}

const args = new Set(process.argv.slice(2));
runFullIsolatedE2ESuite({ withIosAudit: args.has('--with-ios-audit') })
  .then((summary) => {
    console.log('\n=== ISOLATED E2E REGRESSION SUMMARY ===');
    console.log(
      JSON.stringify(
        {
          ok: summary.ok,
          relayUrl: summary.relayUrl,
          sandboxPorts: summary.sandboxPorts,
          wanSocketConnectionsUsed: summary.wanSocketConnectionsUsed,
          passedCases: summary.cases.length,
          iosStaticAudit: summary.iosStaticAudit
            ? {
                ok: summary.iosStaticAudit.ok,
                passed: summary.iosStaticAudit.passed,
                total: summary.iosStaticAudit.total,
                swiftFileCount: summary.iosStaticAudit.swiftFileCount,
              }
            : 'skipped (run with --with-ios-audit)',
        },
        null,
        2
      )
    );
  })
  .catch((err) => {
    console.error('E2E REGRESSION SUITE FAILED:', err);
    process.exit(1);
  });
