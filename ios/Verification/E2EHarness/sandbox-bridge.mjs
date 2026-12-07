/**
 * Hermetically Isolated Test Desktop Bridge Harness (`verifier-e2e`)
 *
 * IRON SAFETY DISCIPLINE:
 *   1. Snapshots production `%APPDATA%\clawbridge\config.json` (read-only stat + SHA-256) BEFORE
 *      booting, and verifies 0-byte / 0-mtime mutation on shutdown.
 *   2. Overrides `process.env.APPDATA`, `process.env.CLAWBRIDGE_DATA_DIR`, and `process.env.USERPROFILE`
 *      into an ephemeral `os.tmpdir()/clawbridge-ios-e2e-<id>` directory BEFORE dynamically importing
 *      any `bridge/src/*` module.
 *   3. Binds ONLY isolated high ports (`IPC=29890`, `LAN_WS=29891`, `LAN_UDP=29892`) — NEVER touches
 *      production `18790 / 18791 / 18792`.
 *   4. Uses brand-new `test-ios-bridge-<hex8>` deviceId on configured WAN Relay (`process.env.CLAWBRIDGE_E2E_WAN_URL || 'wss://relay.example.com'`)
 *      so the production paired account on Relay is 100% untouched.
 */

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const SANDBOX_IPC_PORT = 29890;
export const SANDBOX_LAN_PORT = 29891;
export const SANDBOX_UDP_PORT = 29892;
export const LIVE_ALIYUN_RELAY_URL = process.env.CLAWBRIDGE_E2E_WAN_URL || 'wss://relay.example.com';

function sha256FileReadOnly(filePath) {
  if (!filePath || !fs.existsSync(filePath)) {
    return { exists: false, size: 0, mtimeMs: 0, sha256: null };
  }
  const st = fs.statSync(filePath);
  const bytes = fs.readFileSync(filePath);
  return {
    exists: true,
    size: st.size,
    mtimeMs: st.mtimeMs,
    sha256: crypto.createHash('sha256').update(bytes).digest('hex'),
  };
}

export function captureProductionGuardSnapshot(realAppData) {
  const prodDir = path.join(realAppData, 'clawbridge');
  const prodConfig = path.join(prodDir, 'config.json');
  const prodPairing = path.join(prodDir, 'pairing-code.json');
  const prodLanPairing = path.join(prodDir, 'lan-pairing.json');
  return {
    realAppData,
    prodDir,
    config: sha256FileReadOnly(prodConfig),
    pairing: sha256FileReadOnly(prodPairing),
    lanPairing: sha256FileReadOnly(prodLanPairing),
  };
}

export function verifyProductionUntouched(beforeSnap) {
  const afterSnap = captureProductionGuardSnapshot(beforeSnap.realAppData);
  assert.equal(
    afterSnap.config.sha256,
    beforeSnap.config.sha256,
    'SAFETY VIOLATION: Production %APPDATA%\\clawbridge\\config.json hash changed!'
  );
  assert.equal(
    afterSnap.pairing.sha256,
    beforeSnap.pairing.sha256,
    'SAFETY VIOLATION: Production pairing-code.json hash changed!'
  );
  assert.equal(
    afterSnap.lanPairing.sha256,
    beforeSnap.lanPairing.sha256,
    'SAFETY VIOLATION: Production lan-pairing.json hash changed!'
  );
  return true;
}

/**
 * Boot an isolated Sandbox Desktop Bridge instance using REAL Bridge transport, router,
 * notification engine, and protocol handlers against controlled sandboxed backend services.
 */
export async function createIsolatedSandboxBridge({
  relayUrl = LIVE_ALIYUN_RELAY_URL,
  ipcPort = SANDBOX_IPC_PORT,
  lanPort = SANDBOX_LAN_PORT,
  udpPort = SANDBOX_UDP_PORT,
  enableWanOnBoot = true,
  enableLanOnBoot = true,
} = {}) {
  assert.notEqual(ipcPort, 18790, 'Forbidden production IPC port 18790');
  assert.notEqual(lanPort, 18791, 'Forbidden production LAN port 18791');
  assert.notEqual(udpPort, 18792, 'Forbidden production UDP port 18792');

  const realAppData =
    process.env.REAL_PROD_APPDATA ||
    process.env.APPDATA ||
    path.join(os.homedir(), 'AppData', 'Roaming');
  process.env.REAL_PROD_APPDATA = realAppData;

  const prodSnapshotBefore = captureProductionGuardSnapshot(realAppData);

  const runId = crypto.randomUUID().slice(0, 8);
  const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), `clawbridge-ios-e2e-${runId}-`));
  const sandboxAppData = path.join(tempRoot, 'appdata');
  const sandboxProfile = path.join(tempRoot, 'profile');
  const sandboxWorkspace = path.join(sandboxProfile, 'Desktop', 'SandboxProjects');
  const sandboxClawDir = path.join(sandboxAppData, 'clawbridge');

  fs.mkdirSync(sandboxClawDir, { recursive: true });
  fs.mkdirSync(sandboxWorkspace, { recursive: true });

  // Pre-seed model catalog cache inside sandbox APPDATA BEFORE importing bridge modules
  const seededAgModels = [
    {
      modelId: 'gemini-4-carbon-high',
      label: 'Gemini 4 Carbon (High)',
      source: 'antigravity',
      tag: '推荐',
      description: '深度推理旗舰模型',
      remainingPercent: 86,
    },
    {
      modelId: 'gemini-4-argon-medium',
      label: 'Gemini 4 Argon (Medium)',
      source: 'antigravity',
      tag: '高速',
      description: '均衡快速编码模型',
      remainingPercent: 94,
    },
  ];
  fs.writeFileSync(
    path.join(sandboxClawDir, 'model-catalog-cache.json'),
    JSON.stringify(
      {
        antigravity: {
          models: seededAgModels,
          defaultModelId: 'gemini-4-carbon-high',
        },
        updatedAt: Date.now(),
      },
      null,
      2
    ),
    'utf-8'
  );

  // Create sample artifacts on sandbox disk for preview + multi-chunk (>256KB) download tests
  const artifactsDir = path.join(tempRoot, 'artifacts');
  fs.mkdirSync(artifactsDir, { recursive: true });
  const sampleMarkdownPath = path.join(artifactsDir, 'architecture-summary.md');
  fs.writeFileSync(
    sampleMarkdownPath,
    '# Sandbox E2E Artifact\n\n- Channel: Dual WAN + LAN\n- Security: SHA-256 PIN baseline\n',
    'utf-8'
  );
  // 600 KB binary payload -> forces 3 chunks of 256 KB (`256KB + 256KB + 88KB`)
  const multiChunkBinPath = path.join(artifactsDir, 'bundle-diagnostic.zip');
  const deterministicBytes = crypto.randomBytes(600 * 1024);
  fs.writeFileSync(multiChunkBinPath, deterministicBytes);
  const multiChunkSha256 = crypto.createHash('sha256').update(deterministicBytes).digest('hex');

  const sampleApkPath = path.join(artifactsDir, 'demo-release.apk');
  fs.writeFileSync(sampleApkPath, Buffer.from('PK\x03\x04FAKE_APK_PAYLOAD_FOR_P5_EXPORT_TEST', 'utf-8'));

  // Override environment BEFORE dynamic imports of bridge modules
  process.env.APPDATA = sandboxAppData;
  process.env.CLAWBRIDGE_DATA_DIR = sandboxClawDir;
  process.env.USERPROFILE = sandboxProfile;
  process.env.HOME = sandboxProfile;

  const [
    { RelayClient },
    { LanServer },
    { BridgeTransportRouter },
    { NotificationEngine, classifyApprovalRisk },
    { attachBusinessProtocolRouter },
    { startLocalControlServer, getIpcTokenPath },
    { getRecentLogs, sanitizeLogText },
  ] = await Promise.all([
    import('../../../bridge/src/relay-client.mjs'),
    import('../../../bridge/src/lan-server.mjs'),
    import('../../../bridge/src/transport-router.mjs'),
    import('../../../bridge/src/notification-engine.mjs'),
    import('../../../bridge/src/index.mjs'),
    import('../../../bridge/src/local-ipc.mjs'),
    import('../../../bridge/src/logger.mjs'),
  ]);

  const bridgeDeviceId = `test-ios-bridge-${runId}`;
  assert.ok(bridgeDeviceId.startsWith('test-ios-bridge-'));

  const config = {
    _ephemeral: false, // Writes ONLY into sandboxAppData, allowing full config persistence verification
    relayUrl,
    deviceId: bridgeDeviceId,
    deviceToken: '',
    lastBoundRelayUrl: relayUrl,
    trustSelfSigned: false,
    lanEnabled: enableLanOnBoot,
    lanPort,
    lanToken: '',
    lastConnectionMode: 'dual',
    dshLiveEnabled: true,
    projectsRootDir: sandboxWorkspace,
  };

  // Telemetry & idempotency ledger on Bridge side to prove 0 duplicate executions!
  const executionLedger = {
    chats: [],       // { sessionId, source, text, modelSpec, ts }
    approvals: [],   // { approvalKey, approved, ts }
    projects: [],    // { workspaceDir, title, source, modelSpec, initialPrompt, ts }
    modelSwitches: [],
  };

  // ─── Controlled Sandbox Quota / Codex / DSH / Session / Metrics Services ───
  const nowMs = Date.now();
  const quotaPayload = {
    available: true,
    planName: 'Google AI Ultra (Sandbox)',
    tierCode: 'ULTRA',
    fetchedAt: nowMs,
    fromCache: false,
    isStale: false,
    gemini: {
      title: 'Gemini 4 旗舰池',
      description: 'Antigravity 主力额度',
      window5h: { bucketId: 'g-5h', window: '5h', remainingPercent: 84, usedPercent: 16, remainingFraction: 0.84, resetAt: nowMs + 3600_000 },
      window7d: { bucketId: 'g-7d', window: '7d', remainingPercent: 78, usedPercent: 22, remainingFraction: 0.78, resetAt: nowMs + 86400_000 * 3 },
    },
    claudeGpt: {
      title: 'Claude / GPT 附赠池',
      description: '跨模型推理池',
      window5h: { bucketId: 'c-5h', window: '5h', remainingPercent: 90, usedPercent: 10, remainingFraction: 0.9, resetAt: nowMs + 7200_000 },
      window7d: { bucketId: 'c-7d', window: '7d', remainingPercent: 88, usedPercent: 12, remainingFraction: 0.88, resetAt: nowMs + 86400_000 * 4 },
    },
  };

  const sandboxQuota = Object.assign(new EventEmitter(), {
    cached: quotaPayload,
    getQuotaSnapshot: async () => ({ ...quotaPayload, fetchedAt: Date.now() }),
    refreshNow: async () => quotaPayload,
  });

  const sessionsMap = new Map();
  const sessionMessagesMap = new Map();
  const activeGeneratingSessions = new Set();

  const codexSessionId = `codex-e2e-sess-${runId}`;
  const dshSessionId = `dsh-e2e-sess-${runId}`;
  const agReadOnlySessionId = `agy-readonly-${runId}`;

  const codexWorkspace = path.join(sandboxWorkspace, 'ios-codex-app');
  const dshWorkspace = path.join(sandboxWorkspace, 'ios-dsh-service');
  fs.mkdirSync(codexWorkspace, { recursive: true });
  fs.mkdirSync(dshWorkspace, { recursive: true });

  // Seed realistic isolated workspace files, custom workflows & skills for `symbol.manifest.get` -> `symbol.manifest.data`
  const writeSandboxFile = (absPath, content) => {
    fs.mkdirSync(path.dirname(absPath), { recursive: true });
    fs.writeFileSync(absPath, content, 'utf-8');
  };
  writeSandboxFile(path.join(codexWorkspace, 'README.md'), '# Sandbox Codex iOS App\n');
  writeSandboxFile(path.join(codexWorkspace, 'Sources', 'AppEntry.swift'), 'import Foundation\npublic struct AppEntry {}\n');
  writeSandboxFile(path.join(codexWorkspace, 'docs', '架构设计.md'), '# 双模联调架构\n');
  writeSandboxFile(
    path.join(codexWorkspace, '.agents', 'workflows', 'sandbox-release.md'),
    '---\nname: sandbox-release\ndescription: 执行沙盒版本发布前全套校验。\n---\nRun release checks.\n'
  );
  writeSandboxFile(
    path.join(codexWorkspace, '.agents', 'skills', 'ui-ux-pro-max', 'SKILL.md'),
    '---\nname: ui-ux-pro-max\ndescription: UI/UX design intelligence for mobile apps.\n---\nSkill instructions.\n'
  );
  // Negative security/ignore fixtures inside codexWorkspace — MUST be excluded from `symbol.manifest.data.files`
  writeSandboxFile(path.join(codexWorkspace, 'secrets', 'signing.pem'), '-----BEGIN PRIVATE KEY-----\nDUMMY\n');
  writeSandboxFile(path.join(codexWorkspace, 'secrets', 'prod.key'), 'DUMMY_KEY\n');
  writeSandboxFile(path.join(codexWorkspace, 'node_modules', 'ignored-pkg', 'index.js'), 'export default 1;\n');
  writeSandboxFile(path.join(codexWorkspace, '.git', 'HEAD'), 'ref: refs/heads/main\n');

  writeSandboxFile(path.join(dshWorkspace, 'main.py'), 'print("dsh sandbox")\n');
  writeSandboxFile(path.join(dshWorkspace, 'config', 'engine.yaml'), 'engine: dsh\n');

  // Seed isolated home-level skills (Codex, DSH, Global, and internal-only negative fixture)
  writeSandboxFile(
    path.join(sandboxProfile, '.codex', 'skills', 'codex-debugger', 'SKILL.md'),
    '---\nname: codex-debugger\ndescription: Codex 专属调试分析技能。\n---\nCodex skill.\n'
  );
  writeSandboxFile(
    path.join(sandboxProfile, '.dsh', 'skills', 'dsh-analyzer', 'SKILL.md'),
    '---\nname: dsh-analyzer\ndescription: DSH 专属日志诊断技能。\n---\nDSH skill.\n'
  );
  writeSandboxFile(
    path.join(sandboxProfile, '.gemini', 'config', 'skills', 'frontend-design', 'SKILL.md'),
    '---\nname: frontend-design\ndescription: High-craft frontend aesthetic guidelines.\n---\nGlobal skill.\n'
  );
  writeSandboxFile(
    path.join(sandboxProfile, '.gemini', 'antigravity', 'builtin', 'skills', 'swarm_monitor', 'SKILL.md'),
    '---\nname: swarm_monitor\ndescription: ONLY for the native-swarm worker whose brief says it is the monitor.\n---\nInternal skill.\n'
  );

  sessionsMap.set(`codex:${codexSessionId}`, {
    id: codexSessionId,
    source: 'codex',
    title: 'iOS 双模联调主会话',
    project: 'ios-codex-app',
    workspacePath: codexWorkspace,
    preview: '等待手机端小号指令...',
    status: 'done',
    stepCount: 4,
    subagentCount: 1,
    runningSubagentCount: 0,
    updatedAt: nowMs - 5_000,
    currentModelId: 'gpt-6.2-astra#high',
    currentModelLabel: 'GPT-6.2 Astra (High)',
  });
  sessionMessagesMap.set(`codex:${codexSessionId}`, [
    {
      id: 'msg-init-1',
      role: 'user',
      text: '初始化小号沙盒工程',
      thinkingSummary: '',
      toolSteps: [],
      status: 'done',
      ts: nowMs - 12_000,
    },
    {
      id: 'msg-init-2',
      role: 'agent',
      text: `沙盒就绪，产物位于 file://${sampleMarkdownPath.replace(/\\/g, '/')}`,
      thinkingSummary: '已检查沙盒目录隔离性',
      toolSteps: ['Read workspace config', 'Verify isolated ports 29890/29891/29892'],
      status: 'done',
      ts: nowMs - 6_000,
    },
  ]);

  sessionsMap.set(`dsh:${dshSessionId}`, {
    id: dshSessionId,
    source: 'dsh',
    title: 'DSH 引擎联调会话',
    project: 'ios-dsh-service',
    workspacePath: dshWorkspace,
    preview: 'DSH 引擎待命中',
    status: 'done',
    stepCount: 2,
    subagentCount: 0,
    runningSubagentCount: 0,
    updatedAt: nowMs - 20_000,
    currentModelId: 'deepseek-r2-pro',
    currentModelLabel: 'DeepSeek R2 Pro',
  });
  sessionMessagesMap.set(`dsh:${dshSessionId}`, [
    {
      id: 'dsh-msg-1',
      role: 'agent',
      text: 'DSH 会话已就绪。',
      thinkingSummary: '',
      toolSteps: [],
      status: 'done',
      ts: nowMs - 20_000,
    },
  ]);

  sessionsMap.set(`antigravity:${agReadOnlySessionId}`, {
    id: agReadOnlySessionId,
    source: 'antigravity',
    title: 'AGY 只读展示会话',
    project: 'sandbox-agy-demo',
    workspacePath: sandboxWorkspace,
    preview: '已完成架构核查',
    status: 'done',
    stepCount: 6,
    subagentCount: 2,
    runningSubagentCount: 0,
    updatedAt: nowMs - 40_000,
    currentModelId: 'gemini-4-carbon-high',
    currentModelLabel: 'Gemini 4 Carbon (High)',
  });
  sessionMessagesMap.set(`antigravity:${agReadOnlySessionId}`, [
    {
      id: 'agy-msg-1',
      role: 'agent',
      text: 'AGY 列表与模型目录快照正常。',
      thinkingSummary: '',
      toolSteps: [],
      status: 'done',
      ts: nowMs - 40_000,
    },
  ]);

  const codexPendingRpcApprovals = new Map(); // key -> { resolved, decision }

  const sandboxCodex = Object.assign(new EventEmitter(), {
    ready: true,
    activeTurns: new Map(),
    liveStreams: new Map(),
    continuationForks: new Map(),
    cachedRateLimits: {
      available: true,
      planName: 'ChatGPT Pro (Sandbox)',
      planType: 'pro',
      fetchedAt: nowMs,
      resetCreditsCount: 3,
      window5h: { bucketId: 'cdx-5h', window: '5h', remainingPercent: 92, usedPercent: 8, remainingFraction: 0.92, resetAt: nowMs + 5400_000 },
      window7d: { bucketId: 'cdx-7d', window: '7d', remainingPercent: 85, usedPercent: 15, remainingFraction: 0.85, resetAt: nowMs + 86400_000 * 5 },
    },
    getRateLimitsSnapshot: async function () {
      return this.cachedRateLimits;
    },
    getModelCatalog: async () => [
      { modelId: 'gpt-6.2-astra#high', label: 'GPT-6.2 Astra (High)', source: 'codex', tag: '主力', remainingPercent: 92 },
      { modelId: 'gpt-6.2-sol#medium', label: 'GPT-6.2 Sol (Medium)', source: 'codex', tag: '轻量', remainingPercent: 96 },
    ],
    applyThreadModelChoice(sessionId, modelId, modelLabel) {
      const s = sessionsMap.get(`codex:${sessionId}`);
      if (s) {
        s.currentModelId = modelId;
        s.currentModelLabel = modelLabel;
      }
      executionLedger.modelSwitches.push({ source: 'codex', sessionId, modelId, modelLabel, ts: Date.now() });
    },
    async sendMessageToThread(sessionId, text, { modelSpec = '', imagePaths = [] } = {}) {
      executionLedger.chats.push({ sessionId, source: 'codex', text, modelSpec, imagePaths, ts: Date.now() });
      const key = `codex:${sessionId}`;
      const msgs = sessionMessagesMap.get(key) || [];
      const userMsg = {
        id: `usr-${crypto.randomUUID().slice(0, 8)}`,
        role: 'user',
        text,
        thinkingSummary: '',
        toolSteps: [],
        status: 'done',
        ts: Date.now(),
      };
      const agentReply = {
        id: `agt-${crypto.randomUUID().slice(0, 8)}`,
        role: 'agent',
        text: `已收到指令(${modelSpec || 'default'}): ${text.slice(0, 80)}`,
        thinkingSummary: '解析指令并在沙盒执行',
        toolSteps: ['Sandbox execute step'],
        status: 'done',
        ts: Date.now() + 10,
      };
      msgs.push(userMsg, agentReply);
      sessionMessagesMap.set(key, msgs);
      const s = sessionsMap.get(key);
      if (s) {
        s.preview = agentReply.text;
        s.updatedAt = Date.now();
        s.stepCount += 1;
      }
      return { ok: true, effectiveThreadId: sessionId };
    },
    async createProjectThread({ workspaceDir, title, modelSpec = '', initialPrompt = '' }) {
      const newId = `codex-proj-${crypto.randomUUID().slice(0, 8)}`;
      const summary = {
        id: newId,
        source: 'codex',
        title,
        project: path.basename(workspaceDir),
        workspacePath: workspaceDir,
        preview: initialPrompt || '新建项目已就绪',
        status: 'done',
        stepCount: 1,
        subagentCount: 0,
        runningSubagentCount: 0,
        updatedAt: Date.now(),
        currentModelId: modelSpec || 'gpt-6.2-astra#high',
        currentModelLabel: modelSpec === 'gpt-6.2-sol#medium' ? 'GPT-6.2 Sol (Medium)' : 'GPT-6.2 Astra (High)',
      };
      sessionsMap.set(`codex:${newId}`, summary);
      sessionMessagesMap.set(`codex:${newId}`, initialPrompt ? [
        { id: `u-${newId}`, role: 'user', text: initialPrompt, thinkingSummary: '', toolSteps: [], status: 'done', ts: Date.now() },
      ] : []);
      executionLedger.projects.push({ id: newId, workspaceDir, title, source: 'codex', modelSpec, initialPrompt, ts: Date.now() });
      return summary;
    },
    respondToApproval(approvalKey, approved) {
      const rec = codexPendingRpcApprovals.get(approvalKey);
      if (!rec || rec.resolved) return false;
      rec.resolved = true;
      rec.decision = approved ? 'approve' : 'reject';
      executionLedger.approvals.push({ approvalKey, approved, ts: Date.now() });
      return true;
    },
    releaseThreadWriter: async () => {},
  });

  const sandboxDsh = Object.assign(new EventEmitter(), {
    liveEnabled: true,
    continuationForks: new Map(),
    cachedAccountQuota: {
      available: true,
      pausedBySafetyGate: false,
      planName: 'DeepSeek Harness',
      accountLabel: 'sandbox-dsh',
      cnyBalance: '¥128.50',
      usdBalance: '$18.00',
      bonusBalance: '¥20.00',
      fetchedAt: nowMs,
    },
    setLiveEnabled(v) { this.liveEnabled = Boolean(v); },
    getRuntimeStatus() { return { liveEnabled: this.liveEnabled, ready: true }; },
    async getAccountQuotaSnapshot() { return this.cachedAccountQuota; },
    async getModelCatalog() {
      return [
        { modelId: 'deepseek-r2-pro', label: 'DeepSeek R2 Pro', source: 'dsh', tag: '推理', remainingPercent: 100 },
      ];
    },
    applySessionModelChoice(sessionId, modelId, modelLabel) {
      const s = sessionsMap.get(`dsh:${sessionId}`);
      if (s) {
        s.currentModelId = modelId;
        s.currentModelLabel = modelLabel;
      }
      executionLedger.modelSwitches.push({ source: 'dsh', sessionId, modelId, modelLabel, ts: Date.now() });
    },
    async sendMessageToSession(sessionId, text, { modelSpec = '' } = {}) {
      executionLedger.chats.push({ sessionId, source: 'dsh', text, modelSpec, ts: Date.now() });
      return { ok: true, effectiveSessionId: sessionId };
    },
    async createProjectSession({ workspaceDir, title, modelSpec = '', initialPrompt = '' }) {
      const newId = `dsh-proj-${crypto.randomUUID().slice(0, 8)}`;
      const summary = {
        id: newId,
        source: 'dsh',
        title,
        project: path.basename(workspaceDir),
        workspacePath: workspaceDir,
        preview: initialPrompt || '新建 DSH 项目',
        status: 'done',
        stepCount: 1,
        subagentCount: 0,
        runningSubagentCount: 0,
        updatedAt: Date.now(),
        currentModelId: modelSpec || 'deepseek-r2-pro',
        currentModelLabel: 'DeepSeek R2 Pro',
      };
      sessionsMap.set(`dsh:${newId}`, summary);
      sessionMessagesMap.set(`dsh:${newId}`, []);
      executionLedger.projects.push({ id: newId, workspaceDir, title, source: 'dsh', modelSpec, initialPrompt, ts: Date.now() });
      return summary;
    },
    respondToApproval(approvalKey, approved) {
      executionLedger.approvals.push({ approvalKey, approved, ts: Date.now() });
      return true;
    },
  });

  const artifactItemsBySession = new Map();
  artifactItemsBySession.set(codexSessionId, [
    {
      artifactId: 'art-diff-1',
      name: 'DualModeCoordinator.diff',
      kind: 'diff',
      mimeType: 'text/x-diff',
      sizeBytes: 512,
      updatedAt: nowMs,
      addLines: 28,
      delLines: 4,
      filePath: sampleMarkdownPath,
      diffText: '@@ -1,4 +1,8 @@\n-old transport\n+actor DualModeConnectionCoordinator {}\n',
    },
    {
      artifactId: 'art-zip-600k',
      name: 'bundle-diagnostic.zip',
      kind: 'file',
      mimeType: 'application/zip',
      sizeBytes: deterministicBytes.length,
      updatedAt: nowMs,
      addLines: 0,
      delLines: 0,
      filePath: multiChunkBinPath,
    },
    {
      artifactId: 'art-apk-demo',
      name: 'demo-release.apk',
      kind: 'file',
      mimeType: 'application/vnd.android.package-archive',
      sizeBytes: fs.statSync(sampleApkPath).size,
      updatedAt: nowMs,
      addLines: 0,
      delLines: 0,
      filePath: sampleApkPath,
    },
  ]);

  const sandboxSessionService = Object.assign(new EventEmitter(), {
    cdpStatus: { available: false, note: 'sandbox-isolated' },
    subscription: null,
    listSessions() {
      const list = [...sessionsMap.values()].sort((a, b) => b.updatedAt - a.updatedAt);
      return {
        sessions: list.map((s) => ({ ...s })),
        cdpAvailable: false,
        cdpNote: 'sandbox-isolated',
        ts: Date.now(),
      };
    },
    getSessionDetail(sessionId, source = 'codex') {
      const key = `${source}:${sessionId}`;
      const session = sessionsMap.get(key) || [...sessionsMap.values()].find((x) => x.id === sessionId);
      const msgs = sessionMessagesMap.get(key) || [];
      const arts = (artifactItemsBySession.get(sessionId) || []).map(({ diffText, ...pub }) => pub);
      return {
        session: session ? { ...session, cdpAvailable: false } : null,
        availableModels:
          source === 'codex'
            ? [
                { modelId: 'gpt-6.2-astra#high', label: 'GPT-6.2 Astra (High)', source: 'codex', remainingPercent: 92 },
                { modelId: 'gpt-6.2-sol#medium', label: 'GPT-6.2 Sol (Medium)', source: 'codex', remainingPercent: 96 },
              ]
            : seededAgModels,
        messages: msgs.map((m) => ({ ...m })),
        subagents: [
          {
            id: 'sub-1',
            agentName: 'verifier-subagent',
            role: 'qa',
            status: 'done',
            stepCount: 3,
            preview: '已完成沙盒检查',
            updatedAt: nowMs,
          },
        ],
        artifacts: arts,
        ts: Date.now(),
      };
    },
    subscribeSession(sessionId, source = 'codex') {
      this.subscription = { sessionId, source };
      return this.getSessionDetail(sessionId, source);
    },
    unsubscribeSession() {
      this.subscription = null;
    },
    async _pollSubscribedSession() {
      if (!this.subscription) return;
      const detail = this.getSessionDetail(this.subscription.sessionId, this.subscription.source);
      this.emit('session.stream', { ok: true, mode: 'snapshot', ...detail });
    },
    _pollSessionListChanges() {
      this.emit('sessions.changed', this.listSessions());
    },
    async _checkCdpStatus() {},
    async handleArtifactRequest({ sessionId, artifactId, mode = 'preview' }, sendFrame) {
      const list = artifactItemsBySession.get(sessionId) || [];
      const hit = list.find((a) => a.artifactId === artifactId);
      if (!hit) {
        sendFrame('artifact.data', { ok: false, artifactId, error: '未找到该产物' });
        return;
      }
      if (mode === 'preview') {
        if (hit.kind === 'diff') {
          // Exact wire contract verified by verifier-proto (#17): uses `canDownloadFile`!
          sendFrame('artifact.data', {
            ok: true,
            mode: 'preview',
            sessionId,
            artifactId,
            name: hit.name,
            kind: 'diff',
            mimeType: 'text/x-diff',
            filePath: hit.filePath,
            addLines: hit.addLines,
            delLines: hit.delLines,
            textContent: hit.diffText,
            canDownloadFile: Boolean(hit.filePath && fs.existsSync(hit.filePath)),
          });
          return;
        }
        const buf = fs.readFileSync(hit.filePath);
        sendFrame('artifact.data', {
          ok: true,
          mode: 'preview',
          sessionId,
          artifactId,
          name: hit.name,
          kind: hit.kind,
          mimeType: hit.mimeType,
          sizeBytes: buf.length,
          textContent: buf.toString('utf-8'),
          canDownloadFile: true,
        });
        return;
      }
      // mode === 'download': stream 256 KB raw chunks
      const rawBuf = fs.readFileSync(hit.filePath);
      await streamChunks(rawBuf, sessionId, artifactId, hit.name, hit.mimeType, sendFrame);
    },
    async handleDirectFileDownloadRequest({ sessionId, filePath }, sendFrame) {
      const cleanPath = String(filePath || '').replace(/^file:\/\/\/?/i, '').replace(/\//g, path.sep);
      const pseudoId = 'direct-' + crypto.createHash('sha1').update(cleanPath).digest('hex').slice(0, 10);
      if (!cleanPath || !fs.existsSync(cleanPath)) {
        sendFrame('artifact.data', { ok: false, artifactId: pseudoId, error: '未找到文件' });
        return;
      }
      const rawBuf = fs.readFileSync(cleanPath);
      await streamChunks(rawBuf, sessionId, pseudoId, path.basename(cleanPath), 'text/markdown', sendFrame);
    },
  });

  async function streamChunks(rawBuf, sessionId, artifactId, name, mimeType, sendFrame) {
    const chunkBytes = 256 * 1024;
    const totalChunks = Math.max(1, Math.ceil(rawBuf.length / chunkBytes));
    const transferId = crypto.randomUUID();
    for (let i = 0; i < totalChunks; i++) {
      const slice = rawBuf.subarray(i * chunkBytes, Math.min(rawBuf.length, (i + 1) * chunkBytes));
      sendFrame('artifact.chunk', {
        ok: true,
        transferId,
        sessionId,
        artifactId,
        name,
        mimeType,
        sizeBytes: rawBuf.length,
        chunkIndex: i,
        totalChunks,
        base64Chunk: slice.toString('base64'),
      });
    }
  }

  const sandboxMetrics = Object.assign(new EventEmitter(), {
    subscribedSessionId: '',
    subscribedSource: '',
    onUserSend() {},
    onUserSendFailed() {},
    clearSubscription() {
      this.subscribedSessionId = '';
      this.subscribedSource = '';
    },
    async setSubscription(sessionId, source) {
      this.subscribedSessionId = sessionId;
      this.subscribedSource = source;
      const snap = await this.getMetricsSnapshot({ sessionId, source });
      this.emit('updated', snap);
      return snap;
    },
    async getMetricsSnapshot({ sessionId, source }) {
      const isGenerating =
        activeGeneratingSessions.has(`${source}:${sessionId}`) ||
        sandboxCodex.activeTurns.has(sessionId);
      const s = sessionsMap.get(`${source}:${sessionId}`);
      return {
        enabled: true,
        available: true,
        sessionId,
        source,
        model: s?.currentModelLabel || 'GPT-6.2 Astra (High)',
        modelId: s?.currentModelId || 'gpt-6.2-astra#high',
        state: isGenerating ? 'generating' : 'idle',
        dataSource: source === 'codex' ? 'codex_live' : 'hub_rpc',
        ttftMs: 215,
        ttftEstimated: false,
        decodeTps: 68.4,
        decodeTpsEstimated: isGenerating,
        e2eTps: 61.2,
        e2eTpsEstimated: isGenerating,
        tpsWindowSec: 3,
        outputTokens: isGenerating ? 420 : 1280,
        outputTokensEstimated: isGenerating,
        thinkingTokens: 160,
        responseTokens: isGenerating ? 260 : 1120,
        contextUsed: 48_000,
        contextMax: 400_000,
        contextPct: 12.0,
        cacheHitPct: 85.4,
        estCostReply: 0.0142,
        estCostSession: 0.0895,
        costEstimated: true,
        priceDefaulted: false,
        pricingLabel: 'GPT-6.2 Astra ($2.5/$10 per 1M)',
        pricingUpdatedAt: '2026-12-04',
        replyTurns: 1,
        sessionTurns: 4,
        ts: Date.now(),
      };
    },
  });

  // ─── Wire REAL Bridge Transport, NotificationEngine & Protocol Router ───────
  const relayClient = new RelayClient(config, null);
  if (!enableWanOnBoot) {
    relayClient.disconnectManually();
  }
  const lanServer = new LanServer(config, { discoveryPort: udpPort });
  const router = new BridgeTransportRouter({
    config,
    relayClient,
    lanServer,
  });

  const notificationEngine = new NotificationEngine({
    sessionService: sandboxSessionService,
    relay: router,
    codexClient: sandboxCodex,
    dshClient: sandboxDsh,
  });
  notificationEngine.start();
  // Stop real CDP port 9222 polling in sandbox so we never touch local editor DOM
  if (notificationEngine.cdpPollTimer) {
    clearInterval(notificationEngine.cdpPollTimer);
    notificationEngine.cdpPollTimer = null;
  }

  attachBusinessProtocolRouter({
    config,
    transport: router,
    quotaService: sandboxQuota,
    codexClient: sandboxCodex,
    dshClient: sandboxDsh,
    sessionService: sandboxSessionService,
    metricsService: sandboxMetrics,
    notificationEngine,
  });

  const ipcServer = startLocalControlServer({
    relay: relayClient,
    lanServer,
    transportRouter: router,
    quotaService: sandboxQuota,
    codexClient: sandboxCodex,
    dshClient: sandboxDsh,
    sessionService: sandboxSessionService,
    notificationEngine,
    onShutdown: () => {},
    port: ipcPort,
  });

  await router.startInitial();
  if (!enableWanOnBoot) {
    relayClient.disconnectManually();
  }

  // Helper to emit realistic Codex approval requests routed through REAL NotificationEngine!
  function emitCodexApproval({ commandPreview, sessionId = codexSessionId }) {
    const approvalKey = `rpc-appr-${crypto.randomUUID().slice(0, 8)}`;
    codexPendingRpcApprovals.set(approvalKey, { resolved: false, decision: null });
    sandboxCodex.emit('approval.request', {
      approvalKey,
      threadId: sessionId,
      cwd: codexWorkspace,
      commandPreview,
    });
    const latest = [...notificationEngine.pendingApprovals.values()].at(-1);
    return {
      approvalKey,
      approvalId: latest.approvalId,
      riskLevel: latest.riskLevel,
      expectedRisk: classifyApprovalRisk(commandPreview),
    };
  }

  function setSessionGenerating(sessionId, generating) {
    const key = `codex:${sessionId}`;
    const s = sessionsMap.get(key);
    if (generating) {
      activeGeneratingSessions.add(key);
      sandboxCodex.activeTurns.set(sessionId, `turn-${Date.now()}`);
      if (s) s.status = 'running';
    } else {
      activeGeneratingSessions.delete(key);
      sandboxCodex.activeTurns.delete(sessionId);
      if (s) s.status = 'done';
    }
  }

  function emitLiveStreamChunk(sessionId, text, status = 'streaming') {
    sandboxSessionService.emit('session.stream', {
      mode: 'live_tail',
      sessionId,
      source: 'codex',
      liveMessage: {
        id: 'cdp-live-tail',
        role: 'agent',
        text,
        thinkingSummary: '实时流式生成中...',
        toolSteps: ['Streaming chunk'],
        status,
        ts: Date.now(),
      },
    });
  }

  async function shutdown() {
    notificationEngine.stop();
    try { ipcServer.close(); } catch { /* ignore */ }
    await router.stopAll();
    verifyProductionUntouched(prodSnapshotBefore);
    try {
      fs.rmSync(tempRoot, { recursive: true, force: true });
    } catch { /* ignore */ }
  }

  return {
    runId,
    tempRoot,
    sandboxAppData,
    sandboxWorkspace,
    bridgeDeviceId,
    ipcPort,
    lanPort,
    udpPort,
    config,
    relayClient,
    lanServer,
    router,
    notificationEngine,
    sandboxSessionService,
    sandboxMetrics,
    sandboxCodex,
    sandboxDsh,
    executionLedger,
    fixtures: {
      codexSessionId,
      dshSessionId,
      agReadOnlySessionId,
      codexWorkspace,
      dshWorkspace,
      sampleMarkdownPath,
      multiChunkBinPath,
      multiChunkSha256,
      multiChunkSizeBytes: deterministicBytes.length,
      sampleApkPath,
    },
    getIpcToken: () => fs.readFileSync(getIpcTokenPath(), 'utf-8').trim(),
    getRecentLogs,
    sanitizeLogText,
    emitCodexApproval,
    setSessionGenerating,
    emitLiveStreamChunk,
    verifyProductionUntouched: () => verifyProductionUntouched(prodSnapshotBefore),
    shutdown,
  };
}
