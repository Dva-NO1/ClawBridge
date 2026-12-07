/**
 * High-Fidelity iOS Client State-Machine & Dual-Mode Protocol Simulator (`verifier-e2e`)
 *
 * Mirrors the exact contracts of:
 *   - ClawBridgeProtocol (Envelope v1, 53 message types incl. `symbol.manifest.get`/`symbol.manifest.data`, standalone `approval.pending`, `canDownloadFile`)
 *   - ClawBridgeSecurity (KeychainVault WAN/LAN isolation, `SHA-256(saltHex:pin)`, Face ID `hasPin` gate + PIN fallback,
 *                         unforgeable Receipt, `resolved_approval_ids` <=500, `pin_required` auto-gate)
 *   - ClawBridgeNet (Single-active-socket WAN/LAN coordinator, Close 1000 handover, UDP 18792 + `/healthz`,
 *                    `decideAutoNetworkAction` smart roaming, zero blind write replay on reconnect)
 *   - ClawBridgeCore (4-pool quota, sessions, `SymbolManifestStore` 2-level cache & 15-command offline fallback,
 *                     45s optimistic bubble guard, `pendingModelSwitch` guard, 256KB chunked upload/download, drafts & scroll pos, L2 disk cache)
 *   - ClawBridgePlatform (UNNotificationCategory low/high risk actions, `seen_notify_ids` <=500, 15s `task.done` dedup, DND)
 */

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import dgram from 'node:dgram';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { resilientLookup } from '../../../bridge/src/dns-resolver.mjs';

const bridgeRequire = createRequire(new URL('../../../bridge/package.json', import.meta.url));
const WebSocket = bridgeRequire('ws');

const RECEIPT_BRAND = Symbol('ClawBridge.SecurityVerificationReceipt');
const PROTOCOL_VERSION = 1;
const RING_CAP = 500;

export const DEFAULT_BUILTIN_SYMBOL_COMMANDS = Object.freeze([
  { name: 'swarm', description: '以多智能体蜂群模式并行拆解推进复杂任务' },
  { name: 'goal', description: '将后续内容设为本次目标，持续执行验收直至达成' },
  { name: 'plan', description: '在动手执行前先制定清晰的分步实施方案' },
  { name: 'grill-me', description: '通过交互式提问对齐设计决策与关键细节' },
  { name: 'boost', description: '启用深度思考、多视角权衡与严密验证模式' },
  { name: 'teamwork', description: '组建多自治智能体团队协作完成大型工程' },
  { name: 'learn', description: '提炼排错或配置经验并持久化为长期技能规则' },
  { name: 'compact', description: '压缩并摘要当前会话上下文以释放窗口空间' },
  { name: 'schedule', description: '设置一次性延时或周期性定时执行的指令' },
  { name: 'automation', description: '交互式创建后台周期性自动化工作流' },
  { name: 'browser', description: '调用内置浏览器访问网页与操作 Web 应用' },
  { name: 'plugin', description: '管理、启用、禁用或创建扩展插件包' },
  { name: 'usage', description: '查看当前模型配额余量与上下文消耗状态' },
  { name: 'mcp', description: '查看与管理 MCP 服务连接及可用工具' },
  { name: 'skills', description: '查看与管理桌面端当前已安装的技能清单' },
]);

function normalizeSymbolSourceKey(source) {
  const clean = String(source || '').trim().toLowerCase();
  return clean || 'antigravity';
}

function normalizeSymbolWorkspaceKey(workspacePath, sessionId) {
  const cleanWs = String(workspacePath || '')
    .trim()
    .replace(/\\/g, '/')
    .replace(/\/+$/, '')
    .toLowerCase();
  if (cleanWs) return `ws:${cleanWs}`;
  const cleanSid = String(sessionId || '').trim();
  return cleanSid ? `sess:${cleanSid}` : '';
}

function normalizeSymbolItems(raw) {
  const seen = new Set();
  const out = [];
  for (const item of Array.isArray(raw) ? raw : []) {
    let name = String(item?.name || '').trim();
    if (name.startsWith('/') || name.startsWith('$')) name = name.slice(1).trim();
    if (!name) continue;
    const key = name.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({
      name,
      description: String(item?.description || '').trim(),
    });
  }
  return out;
}

function normalizeSymbolFiles(raw) {
  const seen = new Set();
  const out = [];
  for (const entry of Array.isArray(raw) ? raw : []) {
    const clean = String(entry || '')
      .trim()
      .replace(/\\/g, '/')
      .replace(/^\/+/, '');
    if (!clean || seen.has(clean)) continue;
    seen.add(clean);
    out.push(clean);
  }
  return out;
}

export function filterSymbolCandidates({ kind, query = '', manifest, maxFileItems = 80 }) {
  const q = String(query || '').trim();
  const qLower = q.toLowerCase();
  if (kind === '/') {
    return (manifest?.commands || [])
      .filter((c) => !qLower || c.name.toLowerCase().startsWith(qLower))
      .map((c) => ({ kind: '/', token: `/${c.name}`, displayName: `/${c.name}`, description: c.description, insertText: `/${c.name}` }));
  }
  if (kind === '$') {
    return (manifest?.skills || [])
      .filter((s) => !qLower || s.name.toLowerCase().startsWith(qLower))
      .map((s) => ({ kind: '$', token: `$${s.name}`, displayName: `$${s.name}`, description: s.description, insertText: `$${s.name}` }));
  }
  if (kind === '@') {
    const limit = Math.max(1, maxFileItems);
    const files = normalizeSymbolFiles(manifest?.files || []);
    if (!qLower) {
      return files.slice(0, limit).map((f) => ({ kind: '@', token: `@${f}`, displayName: f, description: '', insertText: `@${f}` }));
    }
    const qNorm = q.replace(/\\/g, '/').replace(/^\/+/, '').toLowerCase();
    const seen = new Set();
    const matched = [];
    for (const f of files) {
      if (f.toLowerCase().startsWith(qNorm) && !seen.has(f)) {
        seen.add(f);
        matched.push(f);
        if (matched.length >= limit) break;
      }
    }
    if (matched.length < limit && !qNorm.includes('/')) {
      for (const f of files) {
        const base = f.includes('/') ? f.slice(f.lastIndexOf('/') + 1) : f;
        if (base.toLowerCase().startsWith(qNorm) && !seen.has(f)) {
          seen.add(f);
          matched.push(f);
          if (matched.length >= limit) break;
        }
      }
    }
    return matched.map((f) => ({ kind: '@', token: `@${f}`, displayName: f, description: '', insertText: `@${f}` }));
  }
  return [];
}

function readJsonOrDefault(filePath, fallback) {
  try {
    if (fs.existsSync(filePath)) {
      return JSON.parse(fs.readFileSync(filePath, 'utf-8'));
    }
  } catch { /* ignore */ }
  return structuredClone(fallback);
}

function writeJsonAtomic(filePath, data) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  const tmp = `${filePath}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(data, null, 2), 'utf-8');
  fs.renameSync(tmp, filePath);
}

export function hashPinSha256(pin, saltHex) {
  return crypto.createHash('sha256').update(`${saltHex}:${pin}`, 'utf-8').digest('hex');
}

export function decideAutoNetworkAction({
  net, // { kind: 'wifi' | 'ethernet' | 'cellular' | 'none', networkKey: string, label: string }
  currentMode, // 'wan' | 'lan'
  autoNetworkSwitchEnabled,
  isWanConfiguredOrPaired,
  manualOverrideNetworkKey,
  autoProbeFailedNetworkKey,
}) {
  if (!autoNetworkSwitchEnabled) return { type: 'keep' };
  if (manualOverrideNetworkKey && manualOverrideNetworkKey === net.networkKey) {
    return { type: 'keep' };
  }
  if (net.kind === 'wifi' || net.kind === 'ethernet') {
    if (autoProbeFailedNetworkKey && autoProbeFailedNetworkKey === net.networkKey) {
      return { type: 'keep' };
    }
    if (currentMode !== 'lan') {
      return { type: 'switch_lan_probe', hint: `检测到 ${net.label}，自动尝试内网直连` };
    }
    return { type: 'keep' };
  }
  if (net.kind === 'cellular') {
    if (currentMode !== 'wan' && isWanConfiguredOrPaired) {
      return { type: 'switch_wan', hint: '检测到 5G/4G 蜂窝网络，自动切换外网中继' };
    }
    return { type: 'keep' };
  }
  return { type: 'keep' };
}

export class SimulatedIOSClient extends EventEmitter {
  constructor({
    storageDir,
    defaultRelayUrl = process.env.CLAWBRIDGE_E2E_WAN_URL || 'wss://relay.example.com',
    deviceName = 'iPhone 16 Pro (TestSmallAccount)',
    lanDiscoveryPort = 29892,
  }) {
    super();
    this.storageDir = storageDir;
    this.deviceName = deviceName;
    this.lanDiscoveryPort = lanDiscoveryPort;

    this.keychainPath = path.join(storageDir, 'keychain.json');
    this.settingsPath = path.join(storageDir, 'appgroup_settings.json');
    this.seenNotifyPath = path.join(storageDir, 'seen_notify_ids.json');
    this.resolvedApprovalsPath = path.join(storageDir, 'resolved_approval_ids.json');
    this.draftsPath = path.join(storageDir, 'drafts.json');
    this.scrollPosPath = path.join(storageDir, 'scroll_pos.json');
    this.recentSessionsPath = path.join(storageDir, 'recent_sessions.json');
    this.symbolManifestCachePath = path.join(storageDir, 'symbol_manifest_cache.json');
    this.downloadsDir = path.join(storageDir, 'downloads');
    fs.mkdirSync(this.downloadsDir, { recursive: true });

    // Load persisted Keychain (WAN & LAN strictly separated!)
    this.keychain = readJsonOrDefault(this.keychainPath, {
      deviceId: `test-ios-phone-${crypto.randomUUID().slice(0, 8)}`,
      wanDeviceToken: '',
      wanPairedBridgeId: '',
      lanToken: '',
      pinSalt: '',
      pinHash: '',
      pinFailedCount: 0,
      pinCooldownUntilMs: 0,
    });
    assert.ok(
      this.keychain.deviceId.startsWith('test-ios-phone-'),
      'Test iOS client MUST use isolated test-ios-phone-* deviceId'
    );
    this._saveKeychain();

    // Load App Group UserDefaults
    this.settings = readJsonOrDefault(this.settingsPath, {
      relayUrl: defaultRelayUrl,
      trustSelfSigned: false,
      connectionMode: 'wan',
      autoNetworkSwitch: true,
      biometricUnlockEnabled: true,
      requirePinForSend: false,
      notificationsEnabled: true,
      taskDoneNotifyEnabled: true,
      dndEnabled: false,
      dndStart: '23:30',
      dndEnd: '07:00',
      lanKnownIp: '',
      lanKnownPort: 29891,
      lanManualHost: '',
      lanBridgeName: '',
      projectsRootDir: '',
      pinnedSessionIds: [],
    });
    this._saveSettings();

    this.seenNotifyIds = readJsonOrDefault(this.seenNotifyPath, []);
    this.resolvedApprovalIds = readJsonOrDefault(this.resolvedApprovalsPath, []);
    this.drafts = readJsonOrDefault(this.draftsPath, {});
    this.scrollPositions = readJsonOrDefault(this.scrollPosPath, {});

    // Runtime state
    this.activeMode = this.settings.connectionMode; // 'wan' | 'lan'
    this.ws = null;
    this.socketStatus = 'disconnected';
    this.desktopOnline = false;
    this.latencyMs = null;
    this.protocolError = null;
    this.lastError = null;

    this.physicalNet = { kind: 'cellular', networkKey: 'cell-5g-init', label: '5G' };
    this.manualOverrideNetworkKey = null;
    this.autoProbeFailedNetworkKey = null;

    // Telemetry for E2E assertions
    this.socketHistory = []; // { mode, event: 'open'|'close', code, reason, ts }
    this.sentFramesLog = []; // { mode, type, reqId, payload, ts }
    this.receivedFramesLog = [];
    this.postedNotifications = []; // notifications actually surfaced to user banner
    this.recentTaskDoneBySession = new Map();

    // Core Store state
    this.quota = null;
    this.sessions = readJsonOrDefault(this.recentSessionsPath, []);
    this.models = { antigravity: [], codex: [], dsh: [] };
    this.symbolManifestCache = readJsonOrDefault(this.symbolManifestCachePath, {
      catalogBySource: {},
      filesByWorkspace: {},
    });
    this.symbolManifest = this.resolveSymbolManifest({ sessionId: '', source: 'antigravity', workspacePath: '' });
    this.activeDetail = null;
    this.activeMetrics = null;
    this.pendingModelSwitch = null;
    this.pendingApprovals = [];
    this.inFlightApprovalIds = new Set();
    this.activeApprovalGate = null; // { approvalId, sessionId, riskLevel, forcedByBridgePinRequired }
    this.previewArtifact = null;
    this.completedDownloads = []; // { fileName, mimeType, sizeBytes, sha256, savedPath, exportPolicy }
    this.chunkAccumulators = new Map();

    this._waiters = [];
  }

  // ─── Persistence Helpers ───────────────────────────────────────────────────
  _saveKeychain() { writeJsonAtomic(this.keychainPath, this.keychain); }
  _saveSettings() { writeJsonAtomic(this.settingsPath, this.settings); }
  _saveSeenNotify() { writeJsonAtomic(this.seenNotifyPath, this.seenNotifyIds); }
  _saveResolvedApprovals() { writeJsonAtomic(this.resolvedApprovalsPath, this.resolvedApprovalIds); }
  _saveSymbolManifestCache() { writeJsonAtomic(this.symbolManifestCachePath, this.symbolManifestCache); }

  // ─── Symbol Manifest Store (2-Level Cache + Offline 15-Command Fallback) ───
  resolveSymbolManifest({ sessionId = '', source = 'antigravity', workspacePath = '' } = {}) {
    const srcKey = normalizeSymbolSourceKey(source);
    const catalog =
      this.symbolManifestCache.catalogBySource?.[srcKey] ||
      this.symbolManifestCache.catalogBySource?.__latest__ ||
      null;
    const wsKey = normalizeSymbolWorkspaceKey(workspacePath, sessionId);
    const cleanSid = String(sessionId || '').trim();
    const filesEntry = wsKey
      ? this.symbolManifestCache.filesByWorkspace?.[wsKey] ||
        (cleanSid ? this.symbolManifestCache.filesByWorkspace?.[`sess:${cleanSid}`] : null) ||
        null
      : null;

    if (catalog && Array.isArray(catalog.commands) && catalog.commands.length > 0) {
      return {
        sessionId: cleanSid,
        source: srcKey,
        workspacePath: filesEntry?.workspacePath || workspacePath || '',
        commands: catalog.commands.map((c) => ({ ...c })),
        skills: (catalog.skills || []).map((s) => ({ ...s })),
        files: [...(filesEntry?.files || [])],
        fetchedAt: Math.max(Number(catalog.fetchedAt || 0), Number(filesEntry?.fetchedAt || 0)),
        fromCache: true,
        isDefaultFallback: false,
      };
    }

    return {
      sessionId: cleanSid,
      source: srcKey,
      workspacePath: workspacePath || '',
      commands: DEFAULT_BUILTIN_SYMBOL_COMMANDS.map((c) => ({ ...c })),
      skills: [],
      files: [...(filesEntry?.files || [])],
      fetchedAt: Number(filesEntry?.fetchedAt || 0),
      fromCache: Boolean(filesEntry),
      isDefaultFallback: true,
    };
  }

  getEffectiveSymbolManifest({ sessionId = '', source = 'antigravity', workspacePath = '' } = {}) {
    const live = this.symbolManifest;
    const cleanSid = String(sessionId || '').trim();
    if (
      live &&
      !live.fromCache &&
      !live.isDefaultFallback &&
      Array.isArray(live.commands) &&
      live.commands.length > 0 &&
      (!cleanSid || !live.sessionId || live.sessionId === cleanSid)
    ) {
      return live;
    }
    return this.resolveSymbolManifest({ sessionId, source, workspacePath });
  }

  requestSymbolManifest({ sessionId = '', source = 'antigravity', workspacePath = '' } = {}) {
    const cleanSid = String(sessionId || '').trim();
    const cleanSource = normalizeSymbolSourceKey(source);
    const cleanWs = String(workspacePath || '').trim();

    // 0ms immediate offline/cached hydration (matches MonitorStore.openSession/requestSymbolManifest)
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN || !this.desktopOnline) {
      this.symbolManifest = this.resolveSymbolManifest({
        sessionId: cleanSid,
        source: cleanSource,
        workspacePath: cleanWs,
      });
      return { sent: false, reqId: null, manifest: this.symbolManifest };
    }

    // Strict Protocol v1 wire schema: ONLY { sessionId, source, workspacePath? } (NEVER extra `force` or blank `workspacePath`)
    const payload = {
      sessionId: cleanSid,
      source: cleanSource,
      ...(cleanWs ? { workspacePath: cleanWs } : {}),
    };
    return this.sendEnvelope('symbol.manifest.get', payload);
  }

  get hasPin() {
    return Boolean(this.keychain.pinSalt && this.keychain.pinHash);
  }

  get isWanPaired() {
    return Boolean(this.keychain.wanDeviceToken && this.keychain.wanPairedBridgeId);
  }

  get isLanPaired() {
    return Boolean(this.keychain.lanToken);
  }

  saveDraft(sessionId, text) {
    if (!text) delete this.drafts[sessionId];
    else this.drafts[sessionId] = text;
    writeJsonAtomic(this.draftsPath, this.drafts);
  }

  getDraft(sessionId) {
    return this.drafts[sessionId] || '';
  }

  // ─── Security Module (PIN + Face ID with Strict `hasPin` Precondition) ─────
  setupOrUpdatePin(pin) {
    const clean = String(pin || '').trim();
    if (!/^\d{4,6}$/.test(clean)) {
      throw new Error('PIN 必须为 4~6 位数字');
    }
    const saltHex = crypto.randomBytes(16).toString('hex');
    const hashHex = hashPinSha256(clean, saltHex);
    this.keychain.pinSalt = saltHex;
    this.keychain.pinHash = hashHex;
    this.keychain.pinFailedCount = 0;
    this.keychain.pinCooldownUntilMs = 0;
    this._saveKeychain();
    return {
      [RECEIPT_BRAND]: true,
      method: 'pinSetup',
      verifiedAt: Date.now(),
    };
  }

  verifyPin(pin) {
    if (!this.hasPin) {
      return { ok: false, code: 'pin_not_configured', message: '尚未配置安全 PIN' };
    }
    const now = Date.now();
    if (this.keychain.pinCooldownUntilMs > now) {
      const remSec = Math.ceil((this.keychain.pinCooldownUntilMs - now) / 1000);
      return { ok: false, code: 'pin_cooldown', retryAfterSec: remSec, message: `请等待 ${remSec}s 后重试` };
    }
    const candidateHash = hashPinSha256(String(pin || '').trim(), this.keychain.pinSalt);
    const a = Buffer.from(candidateHash, 'hex');
    const b = Buffer.from(this.keychain.pinHash, 'hex');
    const match = a.length === b.length && crypto.timingSafeEqual(a, b);
    if (match) {
      this.keychain.pinFailedCount = 0;
      this.keychain.pinCooldownUntilMs = 0;
      this._saveKeychain();
      return {
        ok: true,
        receipt: { [RECEIPT_BRAND]: true, method: 'pin', verifiedAt: now },
      };
    }
    this.keychain.pinFailedCount += 1;
    if (this.keychain.pinFailedCount >= 5) {
      const exp = Math.min(300, 30 * Math.pow(2, this.keychain.pinFailedCount - 5));
      this.keychain.pinCooldownUntilMs = now + exp * 1000;
    }
    this._saveKeychain();
    return { ok: false, code: 'invalid_pin', failedCount: this.keychain.pinFailedCount };
  }

  /**
   * Face ID / Touch ID (`LocalAuthentication`) simulation:
   * HARD RED LINE: Strictly forbidden when `hasPin == false`!
   * On cancel / failure / lockout -> returns `{ ok: false, fallbackToPin: true }`.
   */
  authenticateWithBiometrics({ simulatedResult = 'success' } = {}) {
    if (!this.hasPin) {
      return {
        ok: false,
        code: 'pin_baseline_required',
        fallbackToPin: true,
        requiresPinSetup: true,
        message: '安全铁律：未设置安全 PIN 前严禁使用 Face ID 放行高风险操作',
      };
    }
    if (!this.settings.biometricUnlockEnabled) {
      return {
        ok: false,
        code: 'biometric_disabled',
        fallbackToPin: true,
        message: 'Face ID 快捷解锁未启用，请输入安全 PIN',
      };
    }
    if (simulatedResult !== 'success') {
      return {
        ok: false,
        code: simulatedResult, // e.g. 'userCancel' | 'biometryLockout' | 'authenticationFailed'
        fallbackToPin: true,
        message: `Face ID 未通过 (${simulatedResult})，已无缝切换至安全 PIN 键盘`,
      };
    }
    // Re-verify `hasPin` post-evaluation (double assertion per mod-d-sec #10)
    assert.equal(this.hasPin, true, 'Post-biometric hasPin invariant failed');
    return {
      ok: true,
      receipt: { [RECEIPT_BRAND]: true, method: 'biometricWithPinBaseline', verifiedAt: Date.now() },
    };
  }

  // ─── Frame Waiter Utility ──────────────────────────────────────────────────
  waitForFrame(predicate, timeoutMs = 12_000, label = 'frame') {
    const existingIdx = this.receivedFramesLog.findIndex((f) => !f._consumedByWaiter && predicate(f));
    if (existingIdx >= 0) {
      this.receivedFramesLog[existingIdx]._consumedByWaiter = true;
      return Promise.resolve(this.receivedFramesLog[existingIdx]);
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const idx = this._waiters.indexOf(entry);
        if (idx >= 0) this._waiters.splice(idx, 1);
        reject(new Error(`Timed out (${timeoutMs}ms) waiting for ${label}`));
      }, timeoutMs);
      const entry = { predicate, resolve, timer };
      this._waiters.push(entry);
    });
  }

  sendEnvelope(type, payload = {}, reqId = crypto.randomUUID()) {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) {
      return { sent: false, reqId };
    }
    const frame = {
      v: PROTOCOL_VERSION,
      type,
      reqId,
      ts: Date.now(),
      payload,
    };
    this.sentFramesLog.push({ mode: this.activeMode, ...frame });
    this.ws.send(JSON.stringify(frame));
    return { sent: true, reqId };
  }

  // ─── Dual-Mode Connection & Handover (Single Active Socket) ────────────────
  async closeActiveTransport(code = 1000, reason = 'normal_close') {
    if (!this.ws) return;
    const oldWs = this.ws;
    const closingMode = this.activeMode;
    this.ws = null;
    this.socketStatus = 'disconnected';
    this.desktopOnline = false;
    await new Promise((resolve) => {
      const done = () => resolve();
      if (oldWs.readyState === WebSocket.CLOSED) return resolve();
      oldWs.once('close', done);
      try {
        oldWs.close(code, reason);
      } catch {
        resolve();
      }
      setTimeout(done, 1500).unref?.();
    });
    this.socketHistory.push({ mode: closingMode, event: 'close', code, reason, ts: Date.now() });
  }

  /**
   * Simulates OS kill / sudden network drop (abrupt socket termination without graceful close)
   */
  simulateSuddenDisconnect() {
    if (!this.ws) return;
    const oldWs = this.ws;
    const droppedMode = this.activeMode;
    this.ws = null;
    this.socketStatus = 'disconnected';
    this.desktopOnline = false;
    try {
      oldWs.terminate();
    } catch { /* ignore */ }
    this.socketHistory.push({ mode: droppedMode, event: 'drop', code: 1006, reason: 'network_drop', ts: Date.now() });
  }

  async connectWan({ relayUrl = this.settings.relayUrl } = {}) {
    // Enforce single active socket: close any existing socket with 1000 first
    if (this.ws) {
      await this.closeActiveTransport(1000, 'switch_to_wan');
    }
    const normalized = String(relayUrl || '').trim().replace(/\/+$/, '');
    if (normalized.startsWith('ws://') && !normalized.includes('127.0.0.1') && !normalized.includes('localhost')) {
      this.socketStatus = 'error';
      this.lastError = '安全策略拒绝外网明文 ws:// 连接';
      return { ok: false, error: this.lastError };
    }

    this.activeMode = 'wan';
    this.settings.connectionMode = 'wan';
    this.settings.relayUrl = normalized;
    this._saveSettings();
    this.socketStatus = 'connecting';

    const ws = await new Promise((resolve, reject) => {
      const sock = new WebSocket(normalized, {
        handshakeTimeout: 10_000,
        rejectUnauthorized: !this.settings.trustSelfSigned,
        lookup: normalized.startsWith('wss://') ? resilientLookup : undefined,
      });
      sock.once('open', () => resolve(sock));
      sock.once('error', reject);
    });

    this._bindSocket(ws, 'wan');
    this.sendEnvelope('hello', {
      role: 'phone',
      deviceId: this.keychain.deviceId,
      deviceToken: this.keychain.wanDeviceToken || '',
      deviceName: this.deviceName,
      appVersion: '2.3.5-ios',
    });

    const ack = await this.waitForFrame((f) => f.type === 'hello.ack' || f.type === 'hello.error', 10_000, 'hello.ack');
    if (ack.type === 'hello.error') {
      if (ack.payload?.code === 'invalid_token') {
        this.keychain.wanDeviceToken = '';
        this.keychain.wanPairedBridgeId = '';
        this._saveKeychain();
      }
      return { ok: false, code: ack.payload?.code, message: ack.payload?.message };
    }
    return {
      ok: true,
      paired: Boolean(ack.payload?.paired),
      peerOnline: Boolean(ack.payload?.peerOnline),
    };
  }

  async discoverLanViaUdp({ host = '127.0.0.1', port = this.lanDiscoveryPort, timeoutMs = 2000 } = {}) {
    return new Promise((resolve) => {
      const sock = dgram.createSocket('udp4');
      const timer = setTimeout(() => {
        try { sock.close(); } catch { /* ignore */ }
        resolve(null);
      }, timeoutMs);

      sock.on('message', (buf, rinfo) => {
        clearTimeout(timer);
        try { sock.close(); } catch { /* ignore */ }
        try {
          const obj = JSON.parse(buf.toString('utf-8'));
          if (!obj.lanEnabled) return resolve(null);
          resolve({
            host: rinfo.address === '0.0.0.0' ? host : rinfo.address,
            port: Number(obj.lanPort || 29891),
            deviceId: obj.deviceId || '',
            deviceName: obj.deviceName || '',
            raw: obj,
          });
        } catch {
          resolve(null);
        }
      });

      sock.send(Buffer.from('CLAWBRIDGE_DISCOVER v1', 'utf-8'), port, host);
    });
  }

  async probeLanHealthz(host, port, timeoutMs = 1200) {
    try {
      const res = await fetch(`http://${host}:${port}/healthz`, {
        signal: AbortSignal.timeout(timeoutMs),
      });
      if (!res.ok) return null;
      const data = await res.json();
      if (!data?.ok || !data?.lanEnabled) return null;
      return { host, port, deviceName: data.deviceName || '' };
    } catch {
      return null;
    }
  }

  async connectLan({ host, port = 29891, submitPairCode = null } = {}) {
    if (this.ws) {
      await this.closeActiveTransport(1000, 'switch_to_lan');
    }
    this.activeMode = 'lan';
    this.settings.connectionMode = 'lan';
    this._saveSettings();
    this.socketStatus = 'connecting';

    let endpoint = null;
    if (host) {
      endpoint = await this.probeLanHealthz(host, port);
    } else if (this.settings.lanKnownIp) {
      endpoint = await this.probeLanHealthz(this.settings.lanKnownIp, this.settings.lanKnownPort);
    }
    if (!endpoint) {
      endpoint = await this.discoverLanViaUdp({ host: host || '127.0.0.1', port: this.lanDiscoveryPort });
    }
    if (!endpoint) {
      this.socketStatus = 'error';
      this.lastError = '局域网未发现电脑';
      return { ok: false, discoveryFailed: true, error: this.lastError };
    }

    this.settings.lanKnownIp = endpoint.host;
    this.settings.lanKnownPort = endpoint.port;
    this._saveSettings();

    // Unpaired without code -> ready for 6-digit LAN code input
    if (!this.isLanPaired && !submitPairCode) {
      this.socketStatus = 'connected';
      return { ok: true, paired: false, awaitingPairCode: true, endpoint };
    }

    const ws = await new Promise((resolve, reject) => {
      const sock = new WebSocket(`ws://${endpoint.host}:${endpoint.port}`, { handshakeTimeout: 4000 });
      sock.once('open', () => resolve(sock));
      sock.once('error', reject);
    });
    this._bindSocket(ws, 'lan');

    if (submitPairCode) {
      this.sendEnvelope('pair.request', {
        code: String(submitPairCode).trim(),
        deviceId: this.keychain.deviceId,
        deviceName: this.deviceName,
      });
      const res = await this.waitForFrame((f) => f.type === 'pair.result' || f.type === 'auth.error', 5000, 'LAN pair.result');
      if (res.type === 'auth.error' || !res.payload?.success) {
        await this.closeActiveTransport(1000, 'lan_pair_failed');
        return { ok: false, code: res.payload?.code, message: res.payload?.message };
      }
      return { ok: true, paired: true, lanTokenIssued: true };
    }

    // Paired LAN reconnect: first frame MUST be `auth`
    this.sendEnvelope('auth', {
      deviceId: this.keychain.deviceId,
      lanToken: this.keychain.lanToken,
      deviceName: this.deviceName,
      mode: 'lan',
    });
    const ack = await this.waitForFrame((f) => f.type === 'auth.ack' || f.type === 'auth.error', 5000, 'LAN auth.ack');
    if (ack.type === 'auth.error' || !ack.payload?.ok) {
      if (ack.payload?.code === 'invalid_lan_token') {
        this.keychain.lanToken = '';
        this._saveKeychain();
      }
      return { ok: false, code: ack.payload?.code, message: ack.payload?.message };
    }
    return { ok: true, paired: true, peerOnline: true };
  }

  /**
   * Smart Wi-Fi / 5G Roaming (`NWPathMonitor` transition simulation)
   */
  async handlePhysicalNetworkChange(newNet, { lanProbeHost = '127.0.0.1', lanPort = 29891 } = {}) {
    const prevKey = this.physicalNet.networkKey;
    this.physicalNet = newNet;
    if (prevKey !== newNet.networkKey) {
      if (this.manualOverrideNetworkKey && this.manualOverrideNetworkKey !== newNet.networkKey) {
        this.manualOverrideNetworkKey = null;
      }
      if (this.autoProbeFailedNetworkKey && this.autoProbeFailedNetworkKey !== newNet.networkKey) {
        this.autoProbeFailedNetworkKey = null;
      }
    }

    const decision = decideAutoNetworkAction({
      net: newNet,
      currentMode: this.activeMode,
      autoNetworkSwitchEnabled: this.settings.autoNetworkSwitch,
      isWanConfiguredOrPaired: Boolean(this.settings.relayUrl || this.isWanPaired),
      manualOverrideNetworkKey: this.manualOverrideNetworkKey,
      autoProbeFailedNetworkKey: this.autoProbeFailedNetworkKey,
    });

    if (decision.type === 'switch_lan_probe') {
      const lanRes = await this.connectLan({ host: lanProbeHost, port: lanPort });
      if (!lanRes.ok && lanRes.discoveryFailed && (this.settings.relayUrl || this.isWanPaired)) {
        // Outside public Wi-Fi fallback to WAN without infinite loop!
        this.autoProbeFailedNetworkKey = newNet.networkKey;
        const wanRes = await this.connectWan();
        return { switchedTo: 'wan_fallback', autoProbeFailedNetworkKey: this.autoProbeFailedNetworkKey, wanRes };
      }
      return { switchedTo: 'lan', lanRes };
    }

    if (decision.type === 'switch_wan') {
      const wanRes = await this.connectWan();
      return { switchedTo: 'wan', wanRes };
    }

    return { switchedTo: 'keep', mode: this.activeMode };
  }

  _bindSocket(ws, mode) {
    this.ws = ws;
    this.socketStatus = 'connected';
    this.socketHistory.push({ mode, event: 'open', code: 0, reason: '', ts: Date.now() });

    ws.on('message', (data, isBinary) => {
      if (this.ws !== ws || isBinary) return;
      this._onRawFrame(data.toString('utf-8'));
    });

    ws.on('close', () => {
      if (this.ws === ws) {
        this.ws = null;
        this.socketStatus = 'disconnected';
        this.desktopOnline = false;
      }
    });
  }

  _onRawFrame(rawText) {
    let env;
    try {
      env = JSON.parse(rawText);
    } catch {
      return;
    }
    if (env.v !== PROTOCOL_VERSION) {
      this.protocolError = `协议版本不匹配: expected 1, got ${String(env.v)}`;
      this.sendEnvelope('protocol.error', {
        code: 'version_mismatch',
        message: this.protocolError,
        expectedVersion: PROTOCOL_VERSION,
      }, env.reqId);
      return;
    }

    const frame = {
      v: env.v,
      type: env.type,
      reqId: env.reqId || crypto.randomUUID(),
      ts: env.ts || Date.now(),
      payload: env.payload || {},
    };
    this.receivedFramesLog.push(frame);

    // State machine dispatch BEFORE resolving test waiters so state is always up to date!
    this._processIncomingFrame(frame);

    for (let i = 0; i < this._waiters.length; i++) {
      const w = this._waiters[i];
      if (w.predicate(frame)) {
        frame._consumedByWaiter = true;
        clearTimeout(w.timer);
        this._waiters.splice(i, 1);
        w.resolve(frame);
        break;
      }
    }
  }

  /**
   * Read-only state sync upon authenticated online transition.
   * IRON IDEMPOTENCY RULE: NEVER replays `chat.send`, `quick.command`, `approval.respond`,
   * `project.create`, or `upload.complete`!
   */
  _triggerReadOnlyOnlineSync() {
    this.sendEnvelope('client.mode', { mode: this.activeMode });
    this.sendEnvelope('ping', {});
    this.sendEnvelope('quota.get', { force: false });
    this.sendEnvelope('session.list.get', {});
    this.sendEnvelope('model.list.get', { force: false });
    this.sendEnvelope('approval.list.get', {});
    this.sendEnvelope('projects.config.get', {});

    if (this.activeDetail?.session?.id) {
      const { id, source, workspacePath } = this.activeDetail.session;
      this.sendEnvelope('session.open', { sessionId: id, source });
      this.sendEnvelope('metrics.get', { sessionId: id, source });
      this.requestSymbolManifest({ sessionId: id, source, workspacePath: workspacePath || '' });
    } else {
      this.requestSymbolManifest({ sessionId: '', source: 'antigravity' });
    }
  }

  _processIncomingFrame(frame) {
    const { type, payload } = frame;
    switch (type) {
      case 'hello.ack': {
        const paired = Boolean(payload.paired);
        const peerOnline = Boolean(payload.peerOnline);
        if (!paired) {
          this.keychain.wanDeviceToken = '';
          this.keychain.wanPairedBridgeId = '';
          this._saveKeychain();
        }
        this.desktopOnline = paired && peerOnline;
        // Per #17: on WAN, ONLY send `client.mode` & sync when `paired && peerOnline`!
        if (paired && peerOnline) {
          this._triggerReadOnlyOnlineSync();
        }
        break;
      }
      case 'auth.ack': {
        if (payload.ok) {
          this.settings.lanBridgeName = payload.bridgeDeviceName || '';
          this._saveSettings();
          this.desktopOnline = true;
          this._triggerReadOnlyOnlineSync();
        }
        break;
      }
      case 'pair.result': {
        if (payload.success) {
          if (this.activeMode === 'wan' && payload.deviceToken) {
            // Save WAN credentials ONLY (never overwrite lanToken!)
            this.keychain.wanDeviceToken = payload.deviceToken;
            this.keychain.wanPairedBridgeId = payload.bridgeDeviceId || '';
            this._saveKeychain();
            this.desktopOnline = Boolean(payload.bridgeOnline ?? true);
            if (this.desktopOnline) this._triggerReadOnlyOnlineSync();
          } else if (this.activeMode === 'lan' && payload.lanToken) {
            // Save LAN credentials ONLY (never overwrite wanDeviceToken!)
            this.keychain.lanToken = payload.lanToken;
            this._saveKeychain();
            this.settings.lanBridgeName = payload.bridgeDeviceName || '';
            this._saveSettings();
            this.desktopOnline = true;
            this._triggerReadOnlyOnlineSync();
          }
        }
        break;
      }
      case 'pair.unpaired': {
        if (this.activeMode === 'wan') {
          this.keychain.wanDeviceToken = '';
          this.keychain.wanPairedBridgeId = '';
        } else {
          this.keychain.lanToken = '';
        }
        this._saveKeychain();
        this.desktopOnline = false;
        break;
      }
      case 'presence': {
        const wasOnline = this.desktopOnline;
        this.desktopOnline = Boolean(payload.online);
        if (!wasOnline && this.desktopOnline) {
          this._triggerReadOnlyOnlineSync();
        }
        break;
      }
      case 'pong': {
        if (typeof payload.clientTs === 'number') {
          this.latencyMs = Math.max(1, Date.now() - payload.clientTs);
        }
        if (this.activeMode === 'wan' && typeof payload.peerOnline === 'boolean' && this.isWanPaired) {
          this.desktopOnline = payload.peerOnline;
        }
        break;
      }
      case 'desktop_offline': {
        this.desktopOnline = false;
        break;
      }
      case 'quota.data': {
        this.quota = payload;
        break;
      }
      case 'session.list': {
        if (Array.isArray(payload.sessions)) {
          this.sessions = payload.sessions;
          writeJsonAtomic(this.recentSessionsPath, this.sessions.slice(0, 40));
        }
        break;
      }
      case 'model.list': {
        if (Array.isArray(payload.antigravityModels)) this.models.antigravity = payload.antigravityModels;
        if (Array.isArray(payload.codexModels)) this.models.codex = payload.codexModels;
        if (Array.isArray(payload.dshModels)) this.models.dsh = payload.dshModels;
        break;
      }
      case 'session.model.ack': {
        if (this.pendingModelSwitch?.sessionId === payload.sessionId) {
          this.pendingModelSwitch = null;
        }
        if (payload.ok && this.activeDetail?.session?.id === payload.sessionId) {
          this.activeDetail.session.currentModelId = payload.currentModelId || this.activeDetail.session.currentModelId;
          this.activeDetail.session.currentModelLabel = payload.currentModelLabel || this.activeDetail.session.currentModelLabel;
        }
        break;
      }
      case 'session.stream': {
        this._handleSessionStream(payload);
        break;
      }
      case 'symbol.manifest.data': {
        this._handleSymbolManifestData(payload);
        break;
      }
      case 'metrics.data': {
        if (this.activeDetail?.session?.id && payload.sessionId === this.activeDetail.session.id) {
          this.activeMetrics = payload;
        }
        break;
      }
      case 'artifact.data': {
        if (payload.ok) {
          this.previewArtifact = {
            ...payload,
            // Wire key `canDownloadFile` mapped cleanly per #17!
            canDownload: Boolean(payload.canDownloadFile ?? payload.canDownload ?? true),
          };
        } else {
          this.previewArtifact = { ok: false, artifactId: payload.artifactId, error: payload.error };
        }
        break;
      }
      case 'artifact.chunk': {
        this._handleArtifactChunk(payload);
        break;
      }
      case 'event.notify': {
        this._handleEventNotify(payload, frame.reqId);
        break;
      }
      case 'approval.pending': {
        // Standalone `approval.pending` companion frame (#12 & #17)
        this._mergeSingleApprovalItem(payload);
        break;
      }
      case 'approval.list': {
        this._handleApprovalList(payload);
        break;
      }
      case 'approval.ack': {
        this._handleApprovalAck(payload);
        break;
      }
    }
  }

  _handleSymbolManifestData(payload) {
    if (!payload || payload.ok === false) {
      // Never clobber existing live/cached manifest on error frames
      return;
    }
    const srcKey = normalizeSymbolSourceKey(payload.source);
    const sid = String(payload.sessionId || '').trim();
    const ws = String(payload.workspacePath || '').trim();
    const normalizedCommands = normalizeSymbolItems(payload.commands);
    const effectiveCommands =
      normalizedCommands.length > 0
        ? normalizedCommands
        : DEFAULT_BUILTIN_SYMBOL_COMMANDS.map((c) => ({ ...c }));
    const normalizedSkills = normalizeSymbolItems(payload.skills);
    const normalizedFiles = normalizeSymbolFiles(payload.files);
    const ts = Number(payload.fetchedAt || Date.now());

    const catalogEntry = {
      commands: effectiveCommands,
      skills: normalizedSkills,
      fetchedAt: ts,
    };
    const filesEntry = {
      workspacePath: ws,
      files: normalizedFiles,
      fetchedAt: ts,
    };

    this.symbolManifestCache.catalogBySource = this.symbolManifestCache.catalogBySource || {};
    this.symbolManifestCache.filesByWorkspace = this.symbolManifestCache.filesByWorkspace || {};
    this.symbolManifestCache.catalogBySource[srcKey] = catalogEntry;
    this.symbolManifestCache.catalogBySource.__latest__ = catalogEntry;
    const wsKey = normalizeSymbolWorkspaceKey(ws, sid);
    if (wsKey) {
      this.symbolManifestCache.filesByWorkspace[wsKey] = filesEntry;
    }
    if (sid) {
      this.symbolManifestCache.filesByWorkspace[`sess:${sid}`] = filesEntry;
    }
    this._saveSymbolManifestCache();

    this.symbolManifest = {
      sessionId: sid,
      source: srcKey,
      workspacePath: ws,
      commands: effectiveCommands,
      skills: normalizedSkills,
      files: normalizedFiles,
      fetchedAt: ts,
      fromCache: false,
      isDefaultFallback: false,
    };
  }

  _handleSessionStream(p) {
    if (p.ok === false) return;
    if (p.mode === 'live_tail') {
      if (!this.activeDetail || this.activeDetail.session.id !== p.sessionId) return;
      const withoutLive = this.activeDetail.messages.filter((m) => m.id !== 'cdp-live-tail');
      this.activeDetail.messages = [...withoutLive, p.liveMessage];
      if (p.liveMessage?.status === 'streaming') {
        this.activeDetail.session.status = 'running';
      }
      return;
    }
    if (!p.session) return;
    const sess = { ...p.session };
    // `pendingModelSwitch` anti-rollback guard
    if (
      this.pendingModelSwitch &&
      this.pendingModelSwitch.sessionId === sess.id &&
      Date.now() < this.pendingModelSwitch.expiresAt
    ) {
      sess.currentModelId = this.pendingModelSwitch.modelId;
      sess.currentModelLabel = this.pendingModelSwitch.modelLabel;
    }
    const remoteMsgs = Array.isArray(p.messages) ? p.messages : [];
    const now = Date.now();
    // 45s optimistic bubble anti-flicker guard
    const optimisticKeep = (this.activeDetail?.session?.id === sess.id ? this.activeDetail.messages : []).filter(
      (m) =>
        m.role === 'user' &&
        (String(m.id).startsWith('local-') || String(m.id).startsWith('quick-')) &&
        now - m.ts < 45_000 &&
        !remoteMsgs.some((rm) => rm.role === 'user' && rm.text?.trim() === m.text?.trim())
    );
    this.activeDetail = {
      session: sess,
      availableModels: p.availableModels || [],
      messages: [...remoteMsgs, ...optimisticKeep],
      subagents: p.subagents || [],
      artifacts: p.artifacts || [],
      ts: p.ts || now,
    };
  }

  _handleArtifactChunk(p) {
    const { transferId, name, mimeType, chunkIndex, totalChunks, base64Chunk } = p;
    if (!transferId || !base64Chunk) return;
    let acc = this.chunkAccumulators.get(transferId);
    if (!acc) {
      acc = {
        name: name || 'download.bin',
        mimeType: mimeType || 'application/octet-stream',
        totalChunks: Math.max(1, Number(totalChunks || 1)),
        chunks: new Array(Math.max(1, Number(totalChunks || 1))).fill(null),
      };
      this.chunkAccumulators.set(transferId, acc);
    }
    acc.chunks[chunkIndex] = Buffer.from(base64Chunk, 'base64');
    if (acc.chunks.every((c) => c !== null)) {
      this.chunkAccumulators.delete(transferId);
      const full = Buffer.concat(acc.chunks);
      const savedPath = path.join(this.downloadsDir, acc.name);
      fs.writeFileSync(savedPath, full);
      const isApk =
        acc.mimeType === 'application/vnd.android.package-archive' ||
        acc.name.toLowerCase().endsWith('.apk');
      this.completedDownloads.push({
        fileName: acc.name,
        mimeType: acc.mimeType,
        sizeBytes: full.length,
        sha256: crypto.createHash('sha256').update(full).digest('hex'),
        savedPath,
        // P5 Platform prohibition rule: iOS NEVER installs `.apk`/`.ipa`, exposes QuickLook / ShareSheet export only!
        exportPolicy: isApk
          ? { canDirectInstall: false, reason: 'iOS 平台安全模型禁止直接安装可执行安装包 (.apk/.ipa)，请通过系统分享面板或 AirDrop 导出', actions: ['ShareSheet', 'SaveToFiles', 'AirDrop'] }
          : { canDirectInstall: false, actions: ['QuickLook', 'ShareSheet', 'SaveToFiles'] },
      });
    }
  }

  _normalizeRiskLevel(rawRisk, commandPreview) {
    // Fail-closed per Security Iron Rule: only explicit "low" with non-empty command is low!
    if (rawRisk === 'low' && String(commandPreview || '').trim().length > 0) {
      return 'low';
    }
    return 'high';
  }

  _markSeenNotify(notifyId) {
    if (!notifyId) return;
    this.seenNotifyIds.push(notifyId);
    if (this.seenNotifyIds.length > RING_CAP) {
      this.seenNotifyIds = this.seenNotifyIds.slice(-RING_CAP);
    }
    this._saveSeenNotify();
  }

  _markResolvedApproval(approvalId) {
    if (!approvalId) return;
    if (!this.resolvedApprovalIds.includes(approvalId)) {
      this.resolvedApprovalIds.push(approvalId);
      if (this.resolvedApprovalIds.length > RING_CAP) {
        this.resolvedApprovalIds = this.resolvedApprovalIds.slice(-RING_CAP);
      }
      this._saveResolvedApprovals();
    }
    this.inFlightApprovalIds.delete(approvalId);
    this.pendingApprovals = this.pendingApprovals.filter((a) => a.approvalId !== approvalId);
  }

  _mergeSingleApprovalItem(raw) {
    const approvalId = String(raw?.approvalId || '').trim();
    if (!approvalId) return;
    // CRITICAL IDEMPOTENCY FILTER: never resurrect resolved approvals on dual-queue flush!
    if (this.resolvedApprovalIds.includes(approvalId)) return;

    const cmd = raw.commandPreview || raw.body || '';
    const item = {
      approvalId,
      sessionId: raw.sessionId || '',
      source: raw.source || 'codex',
      project: raw.project || 'Project',
      title: raw.title || '待确认操作',
      commandPreview: cmd,
      riskLevel: this._normalizeRiskLevel(raw.riskLevel, cmd),
      // Supports both `ts` (`approval.pending` / `event.notify`) and `createdAt` (`approval.list`) per #17!
      ts: Number(raw.ts ?? raw.createdAt ?? Date.now()),
    };
    this.pendingApprovals = [
      item,
      ...this.pendingApprovals.filter((x) => x.approvalId !== approvalId),
    ].slice(0, 50);
  }

  _handleApprovalList(payload) {
    if (!Array.isArray(payload.approvals)) return;
    const incomingIds = new Set(payload.approvals.map((a) => a?.approvalId).filter(Boolean));

    // Reconcile any in-flight approvals that Bridge already executed before a disconnect!
    for (const inFlightId of [...this.inFlightApprovalIds]) {
      if (!incomingIds.has(inFlightId)) {
        this._markResolvedApproval(inFlightId);
      }
    }

    const parsed = [];
    for (const raw of payload.approvals) {
      const aid = String(raw?.approvalId || '').trim();
      if (!aid || this.resolvedApprovalIds.includes(aid)) continue;
      const cmd = raw.commandPreview || raw.body || '';
      parsed.push({
        approvalId: aid,
        sessionId: raw.sessionId || '',
        source: raw.source || 'codex',
        project: raw.project || 'Project',
        title: raw.title || '待确认操作',
        commandPreview: cmd,
        riskLevel: this._normalizeRiskLevel(raw.riskLevel, cmd),
        ts: Number(raw.ts ?? raw.createdAt ?? Date.now()),
      });
    }
    this.pendingApprovals = parsed;
  }

  _handleApprovalAck(payload) {
    const aid = String(payload.approvalId || '').trim();
    const ok = Boolean(payload.ok);
    if (ok) {
      this._markResolvedApproval(aid);
      if (this.activeApprovalGate?.approvalId === aid) {
        this.activeApprovalGate = null;
      }
      return;
    }
    this.inFlightApprovalIds.delete(aid);
    if (payload.code === 'pin_required') {
      // Auto-upgrade to high-risk & immediately pop PIN/Face ID gate per Alignment Doc #36!
      const existing = this.pendingApprovals.find((a) => a.approvalId === aid);
      if (existing) existing.riskLevel = 'high';
      this.activeApprovalGate = {
        approvalId: aid,
        sessionId: existing?.sessionId || payload.sessionId || '',
        riskLevel: 'high',
        forcedByBridgePinRequired: true,
      };
    }
  }

  _handleEventNotify(payload, fallbackReqId) {
    const notifyId = String(payload.notifyId || fallbackReqId || '').trim();
    if (notifyId && this.seenNotifyIds.includes(notifyId)) {
      return; // Idempotent drop!
    }
    this._markSeenNotify(notifyId);

    if (payload.category === 'approval.pending') {
      this._mergeSingleApprovalItem(payload);
    }

    if (!this.settings.notificationsEnabled) return;
    if (payload.category === 'task.done' && !this.settings.taskDoneNotifyEnabled) return;

    if (payload.category === 'task.done' && payload.sessionId) {
      const sKey = `${String(payload.source || 'codex').toLowerCase()}:${payload.sessionId}`;
      const prev = this.recentTaskDoneBySession.get(sKey) || 0;
      const now = Date.now();
      if (now - prev < 15_000) return; // 15s per-session task.done anti-double-ping
      this.recentTaskDoneBySession.set(sKey, now);
    }

    const risk = this._normalizeRiskLevel(payload.riskLevel, payload.commandPreview || payload.body);
    const categoryId =
      payload.category === 'approval.pending'
        ? risk === 'low'
          ? 'CLAWBRIDGE_APPROVAL_LOW'
          : 'CLAWBRIDGE_APPROVAL_HIGH'
        : 'CLAWBRIDGE_ALERT';

    this.postedNotifications.push({
      notifyId,
      seq: payload.seq ?? null,
      category: payload.category,
      unCategoryId: categoryId,
      title: payload.title || '',
      body: payload.body || '',
      sessionId: payload.sessionId || '',
      source: payload.source || '',
      approvalId: payload.approvalId || '',
      riskLevel: risk,
      ts: payload.ts || Date.now(),
    });
  }

  // ─── User / Notification Approval Actions ──────────────────────────────────
  triggerLockscreenNotificationAction(notif, actionIdentifier) {
    if (notif.unCategoryId === 'CLAWBRIDGE_APPROVAL_HIGH') {
      // P3 Hard Rule: High-risk notification actions MUST carry `.foreground + .authenticationRequired`
      // and NEVER send `approval.respond` directly from background!
      this.activeApprovalGate = {
        approvalId: notif.approvalId,
        sessionId: notif.sessionId,
        riskLevel: 'high',
        forcedByBridgePinRequired: false,
      };
      return {
        sentOnWire: false,
        openedForegroundApp: true,
        requiresPinOrBiometric: true,
      };
    }

    if (notif.unCategoryId === 'CLAWBRIDGE_APPROVAL_LOW' && actionIdentifier === 'APPROVE_LOW') {
      return this.submitLowRiskQuickApprove(notif.approvalId, notif.sessionId);
    }

    return { sentOnWire: false, openedForegroundApp: true };
  }

  submitLowRiskQuickApprove(approvalId, sessionId = '') {
    if (this.resolvedApprovalIds.includes(approvalId) || this.inFlightApprovalIds.has(approvalId)) {
      return { sentOnWire: false, deduplicated: true };
    }
    this.inFlightApprovalIds.add(approvalId);
    const { sent, reqId } = this.sendEnvelope('approval.respond', {
      approvalId,
      sessionId,
      decision: 'approve',
      pinVerified: false,
    });
    return { sentOnWire: sent, reqId };
  }

  submitHighRiskApproveWithReceipt(approvalId, sessionId, receipt) {
    if (!receipt || receipt[RECEIPT_BRAND] !== true) {
      throw new Error('SECURITY BLOCK: Cannot set pinVerified=true without valid SecurityVerificationReceipt');
    }
    if (this.resolvedApprovalIds.includes(approvalId) || this.inFlightApprovalIds.has(approvalId)) {
      return { sentOnWire: false, deduplicated: true };
    }
    this.inFlightApprovalIds.add(approvalId);
    const { sent, reqId } = this.sendEnvelope('approval.respond', {
      approvalId,
      sessionId,
      decision: 'approve',
      pinVerified: true,
    });
    return { sentOnWire: sent, reqId };
  }

  // ─── High-Level Session & Upload Helpers ───────────────────────────────────
  openSession(sessionId, source = 'codex', workspacePath = '') {
    this.activeDetail = {
      session: { id: sessionId, source, workspacePath, title: '加载中...', status: 'done' },
      availableModels: [],
      messages: [],
      subagents: [],
      artifacts: [],
      ts: Date.now(),
    };
    this.symbolManifest = this.resolveSymbolManifest({ sessionId, source, workspacePath });
    const r1 = this.sendEnvelope('session.open', { sessionId, source });
    const r2 = this.sendEnvelope('metrics.get', { sessionId, source });
    const r3 = this.requestSymbolManifest({ sessionId, source, workspacePath });
    return { openReqId: r1.reqId, metricsReqId: r2.reqId, symbolManifestReqId: r3.reqId };
  }

  switchSessionModel(sessionId, source, modelId, modelLabel) {
    this.pendingModelSwitch = {
      sessionId,
      source,
      modelId,
      modelLabel,
      expiresAt: Date.now() + 6_000,
    };
    if (this.activeDetail?.session?.id === sessionId) {
      this.activeDetail.session.currentModelId = modelId;
      this.activeDetail.session.currentModelLabel = modelLabel;
    }
    return this.sendEnvelope('session.model.set', {
      sessionId,
      source,
      modelId,
      modelLabel,
    });
  }

  sendChat(sessionId, source, text) {
    const trimmed = String(text || '').trim();
    if (this.activeDetail?.session?.id === sessionId) {
      this.activeDetail.messages.push({
        id: `local-${Date.now()}`,
        role: 'user',
        text: trimmed,
        thinkingSummary: '',
        toolSteps: [],
        status: 'done',
        ts: Date.now(),
      });
    }
    this.saveDraft(sessionId, '');
    const modelId = this.activeDetail?.session?.id === sessionId ? this.activeDetail.session.currentModelId : undefined;
    return this.sendEnvelope('chat.send', {
      sessionId,
      source,
      text: trimmed,
      ...(modelId ? { modelId } : {}),
    });
  }

  async uploadBufferInChunks({ sessionId, source = 'codex', fileName, mimeType, buffer, deliverToChat = true, promptText = '' }) {
    const uploadId = crypto.randomUUID();
    const chunkSize = 256 * 1024;
    const totalChunks = Math.max(1, Math.ceil(buffer.length / chunkSize));
    for (let i = 0; i < totalChunks; i++) {
      const slice = buffer.subarray(i * chunkSize, Math.min(buffer.length, (i + 1) * chunkSize));
      const { sent } = this.sendEnvelope('upload.chunk', {
        uploadId,
        sessionId,
        source,
        fileName,
        mimeType,
        chunkIndex: i,
        totalChunks,
        base64Chunk: slice.toString('base64'),
      });
      if (!sent) throw new Error('Upload interrupted: socket closed');
    }
    const { reqId } = this.sendEnvelope('upload.complete', {
      uploadId,
      sessionId,
      source,
      deliverToChat,
      promptText,
    });
    const ack = await this.waitForFrame((f) => f.type === 'upload.ack' && f.reqId === reqId, 10_000, 'upload.ack');
    return ack.payload;
  }

  /**
   * Simulates swiping away the iOS App from App Switcher (Kill Background Process)
   * and cold-launching a brand-new process reading ONLY from Keychain + App Group disk!
   */
  killProcessAndColdRelaunch() {
    this.simulateSuddenDisconnect();
    return new SimulatedIOSClient({
      storageDir: this.storageDir,
      defaultRelayUrl: this.settings.relayUrl,
      deviceName: this.deviceName,
      lanDiscoveryPort: this.lanDiscoveryPort,
    });
  }
}
