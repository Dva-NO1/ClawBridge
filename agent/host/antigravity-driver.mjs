/**
 * Official Local ConnectRPC Driver for Antigravity (`language_server.exe` Hub)
 *
 * Capabilities:
 *   1. Active Hub discovery (`~/.gemini/antigravity/daemon/hub_*.json` + PID liveness)
 *   2. Auto-launch `Antigravity.exe` when not running & poll until Hub + RPC are ready
 *   3. Truthful authentication check (`GetAuthStatus` + `GetUserStatus`) — never fakes success
 *   4. Project registry sync (`ListProjects`, `ReadProject`, `CreateProject`, `DeleteProject`)
 *   5. Async Cascade creation, prompt dispatch, live progress & transcript/output extraction, and cancellation
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { AgentError } from '../shared/errors.mjs';

const IGNORED_DIRS = new Set(['.git', 'node_modules', '.gradle', 'build', '.next', '__pycache__']);
const IGNORED_FILES = new Set(['.clawbridge-project.json']);
const MAX_SNAPSHOT_FILES = 5000;
const MAX_HASH_BYTES = 32 * 1024 * 1024;

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function getGeminiRootDir() {
  const home = process.env.USERPROFILE || os.homedir();
  return path.join(home, '.gemini');
}

function getAntigravityDataDir() {
  return path.join(getGeminiRootDir(), 'antigravity');
}

function isPidAlive(pid) {
  if (!pid || typeof pid !== 'number') return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err.code === 'EPERM';
  }
}

export function fileUriToLocalPath(uri) {
  const raw = String(uri || '').trim();
  if (!raw) return '';
  try {
    if (/^file:\/\//i.test(raw)) {
      return path.resolve(fileURLToPath(raw));
    }
  } catch {
    let s = raw.replace(/^file:\/\/\/?/i, '');
    try { s = decodeURIComponent(s); } catch { /* ignore */ }
    if (/^\/[A-Za-z]:\//.test(s)) s = s.slice(1);
    return path.resolve(s);
  }
  return path.resolve(raw);
}

export function snapshotWorkspace(rootDir) {
  const map = new Map();
  if (!fs.existsSync(rootDir)) return map;
  const absRoot = path.resolve(rootDir);

  function walk(curDir) {
    if (map.size >= MAX_SNAPSHOT_FILES) return;
    let entries = [];
    try {
      entries = fs.readdirSync(curDir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const ent of entries) {
      if (map.size >= MAX_SNAPSHOT_FILES) return;
      if (ent.isDirectory()) {
        if (IGNORED_DIRS.has(ent.name)) continue;
        walk(path.join(curDir, ent.name));
      } else if (ent.isFile()) {
        if (IGNORED_FILES.has(ent.name)) continue;
        const full = path.join(curDir, ent.name);
        const rel = path.relative(absRoot, full).replace(/\\/g, '/');
        try {
          const st = fs.statSync(full);
          let sha256 = null;
          if (st.size <= MAX_HASH_BYTES) {
            const buf = fs.readFileSync(full);
            sha256 = crypto.createHash('sha256').update(buf).digest('hex');
          }
          map.set(rel, {
            sizeBytes: st.size,
            mtimeMs: st.mtimeMs,
            sha256,
          });
        } catch { /* ignore transient file race */ }
      }
    }
  }

  walk(absRoot);
  return map;
}

export function serializeSnapshot(snapshotMap) {
  return Object.fromEntries(snapshotMap.entries());
}

export function deserializeSnapshot(plainObj) {
  const map = new Map();
  if (plainObj && typeof plainObj === 'object') {
    for (const [k, v] of Object.entries(plainObj)) {
      map.set(k, v);
    }
  }
  return map;
}

export function diffWorkspaceSnapshots(projectRoot, beforeMap, afterMap) {
  const changes = [];
  const absRoot = path.resolve(projectRoot);

  for (const [rel, afterInfo] of afterMap.entries()) {
    const beforeInfo = beforeMap.get(rel);
    const absPath = path.join(absRoot, ...rel.split('/'));
    if (!beforeInfo) {
      changes.push({
        path: rel,
        absolutePath: absPath,
        changeType: 'created',
        sizeBytes: afterInfo.sizeBytes,
        sha256: afterInfo.sha256,
      });
    } else {
      const changed =
        beforeInfo.sha256 && afterInfo.sha256
          ? beforeInfo.sha256 !== afterInfo.sha256
          : beforeInfo.sizeBytes !== afterInfo.sizeBytes ||
            Math.abs(afterInfo.mtimeMs - beforeInfo.mtimeMs) > 1;
      if (changed) {
        changes.push({
          path: rel,
          absolutePath: absPath,
          changeType: 'modified',
          sizeBytes: afterInfo.sizeBytes,
          sha256: afterInfo.sha256,
        });
      }
    }
  }

  for (const [rel, beforeInfo] of beforeMap.entries()) {
    if (!afterMap.has(rel)) {
      changes.push({
        path: rel,
        absolutePath: path.join(absRoot, ...rel.split('/')),
        changeType: 'deleted',
        sizeBytes: beforeInfo.sizeBytes,
        sha256: null,
      });
    }
  }

  return changes.sort((a, b) => a.path.localeCompare(b.path));
}

export function createAntigravityDriver({
  dataDir,
  antigravityExePath,
  launchTimeoutMs = 45_000,
  audit,
}) {
  const faultInjectPath = path.join(dataDir, 'fault-inject.json');

  function checkLocalFaultInjection(hookPoint) {
    if (!fs.existsSync(faultInjectPath)) return;
    let fi;
    try {
      fi = JSON.parse(fs.readFileSync(faultInjectPath, 'utf-8'));
    } catch {
      return;
    }
    if (!fi || !fi.enabled) return;
    if (Array.isArray(fi.hooks) && fi.hooks.length > 0 && !fi.hooks.includes(hookPoint)) {
      return;
    }
    if (fi.consumeOnce) {
      try { fs.unlinkSync(faultInjectPath); } catch { /* ignore */ }
    }
    throw new AgentError(
      fi.code || 'ANTIGRAVITY_NOT_LOGGED_IN',
      fi.message || '模拟故障注入：本机 Antigravity 当前未登录或登录已过期',
      { faultInjected: true, hookPoint }
    );
  }

  function discoverActiveHub() {
    const daemonDir = path.join(getAntigravityDataDir(), 'daemon');
    if (!fs.existsSync(daemonDir)) {
      return { ok: false, reason: 'daemon_dir_not_found' };
    }
    let files = [];
    try {
      files = fs
        .readdirSync(daemonDir)
        .filter((f) => f.startsWith('hub_') && f.endsWith('.json'))
        .map((f) => {
          const full = path.join(daemonDir, f);
          let mtimeMs = 0;
          try { mtimeMs = fs.statSync(full).mtimeMs; } catch { /* ignore */ }
          return { name: f, full, mtimeMs };
        })
        .sort((a, b) => b.mtimeMs - a.mtimeMs);
    } catch {
      return { ok: false, reason: 'daemon_dir_unreadable' };
    }

    for (const hf of files) {
      try {
        const raw = JSON.parse(fs.readFileSync(hf.full, 'utf-8'));
        const pid = Number(raw?.pid);
        const httpPort = Number(raw?.httpPort);
        const csrfToken = String(raw?.csrfToken || '');
        if (pid && httpPort && csrfToken && isPidAlive(pid)) {
          return {
            ok: true,
            pid,
            httpPort,
            httpsPort: Number(raw?.httpsPort || 0),
            lsVersion: String(raw?.lsVersion || ''),
            csrfToken,
            hubFile: hf.name,
          };
        }
      } catch { /* try next */ }
    }
    return { ok: false, reason: 'no_live_hub_process' };
  }

  async function callHubRpc(hub, endpoint, body = {}, timeoutMs = 12_000) {
    const res = await fetch(`http://127.0.0.1:${hub.httpPort}/${endpoint}`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Connect-Protocol-Version': '1',
        'x-antigravity-csrf-token': hub.csrfToken,
        'x-codeium-csrf-token': hub.csrfToken,
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs),
    });

    const text = await res.text();
    let json = null;
    try {
      json = text ? JSON.parse(text) : {};
    } catch {
      json = null;
    }

    if (res.status === 401 || res.status === 403) {
      throw new AgentError(
        'ANTIGRAVITY_NOT_LOGGED_IN',
        `Antigravity 本地接口返回鉴权失败 (HTTP ${res.status})`,
        { endpoint, status: res.status }
      );
    }
    if (!res.ok) {
      const msg = json?.message || text.slice(0, 300) || `HTTP ${res.status}`;
      if (/unauthenticated|not logged in|login required|oauth|auth token/i.test(msg)) {
        throw new AgentError('ANTIGRAVITY_NOT_LOGGED_IN', `Antigravity 登录态无效: ${msg}`, {
          endpoint,
          status: res.status,
        });
      }
      throw new AgentError('ANTIGRAVITY_RPC_ERROR', `RPC ${endpoint} 失败 (HTTP ${res.status}): ${msg}`, {
        endpoint,
        status: res.status,
        rpcCode: json?.code || null,
      });
    }
    return json || {};
  }

  let cachedAuthState = {
    checkedAt: 0,
    pid: 0,
    result: null,
  };

  async function checkHubLocalResponsive(hub) {
    await callHubRpc(
      hub,
      'product.v1.ConversationService/ListConversations',
      { pageSize: 1 },
      4000
    );
    return true;
  }

  async function probeAuthOnHub(hub, { allowCache = true } = {}) {
    checkLocalFaultInjection('auth_check');

    if (
      allowCache &&
      cachedAuthState.result?.loggedIn &&
      cachedAuthState.pid === hub.pid &&
      Date.now() - cachedAuthState.checkedAt < 60_000
    ) {
      return cachedAuthState.result;
    }

    // Primary check: GetUserStatus verifies real authenticated profile & quota tier without
    // false-failing on GetAuthStatus's tight internal Go oauth2 context deadline over proxies.
    for (let attempt = 1; attempt <= 2; attempt++) {
      try {
        const userRes = await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/GetUserStatus',
          {},
          12_000
        );
        const us = userRes?.userStatus || {};
        if (us.email || us.name) {
          const okResult = {
            loggedIn: true,
            userName: us.name || null,
            planName: us.planStatus?.planInfo?.planName || null,
            reason: null,
          };
          cachedAuthState = {
            checkedAt: Date.now(),
            pid: hub.pid,
            result: okResult,
          };
          return okResult;
        }
        // Empty userStatus profile -> genuinely logged out
        cachedAuthState = { checkedAt: 0, pid: 0, result: null };
        return {
          loggedIn: false,
          reason: 'GetUserStatus returned empty user profile (not logged in)',
          planName: null,
        };
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          cachedAuthState = { checkedAt: 0, pid: 0, result: null };
          return { loggedIn: false, reason: err.message, planName: null };
        }
        if (attempt === 1) {
          await sleep(500);
          continue;
        }
      }
    }

    // Secondary fallback: GetAuthStatus
    const authData = await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/GetAuthStatus',
      {},
      12_000
    );
    if (authData?.authResult?.hasValidAuth === true) {
      const okResult = {
        loggedIn: true,
        userName: cachedAuthState.result?.userName || null,
        planName: cachedAuthState.result?.planName || null,
        reason: null,
      };
      cachedAuthState = {
        checkedAt: Date.now(),
        pid: hub.pid,
        result: okResult,
      };
      return okResult;
    }

    const uiMsg = String(authData?.authResult?.uiMessage || '');
    if (/deadline exceeded|timeout/i.test(uiMsg)) {
      throw new AgentError(
        'ANTIGRAVITY_RPC_ERROR',
        `Antigravity 校验上游账号超时 (${uiMsg})，请检查本机网络/代理`
      );
    }

    cachedAuthState = { checkedAt: 0, pid: 0, result: null };
    return {
      loggedIn: false,
      reason: uiMsg || 'GetAuthStatus returned hasValidAuth=false',
      planName: null,
    };
  }

  async function getStatus() {
    checkLocalFaultInjection('status');
    const hub = discoverActiveHub();
    if (!hub.ok) {
      return {
        running: false,
        reason: hub.reason,
        pid: null,
        httpPort: null,
        lsVersion: null,
        loggedIn: false,
        planName: null,
        exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
      };
    }

    // First verify local Hub HTTP server is responsive (~10ms)
    try {
      await checkHubLocalResponsive(hub);
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
      return {
        running: false,
        reason: `hub_unreachable: ${err.message}`,
        pid: hub.pid,
        httpPort: hub.httpPort,
        lsVersion: hub.lsVersion,
        loggedIn: false,
        planName: null,
        exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
      };
    }

    const auth = await probeAuthOnHub(hub);
    return {
      running: true,
      pid: hub.pid,
      httpPort: hub.httpPort,
      lsVersion: hub.lsVersion,
      loggedIn: auth.loggedIn,
      authReason: auth.reason,
      userName: auth.userName || null,
      planName: auth.planName || null,
      exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
    };
  }

  let launchingPromise = null;

  async function ensureReady() {
    checkLocalFaultInjection('ensure_ready');

    const existing = discoverActiveHub();
    if (existing.ok) {
      try {
        const auth = await probeAuthOnHub(existing);
        if (!auth.loggedIn) {
          throw new AgentError(
            'ANTIGRAVITY_NOT_LOGGED_IN',
            `本机 Antigravity 当前未登录或登录态已过期 (${auth.reason || 'unauthenticated'})`
          );
        }
        return existing;
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          throw err;
        }
        // Hub socket might be stale during restart; fall through to launch/wait
      }
    }

    if (!antigravityExePath || !fs.existsSync(antigravityExePath)) {
      throw new AgentError(
        'ANTIGRAVITY_NOT_INSTALLED',
        `未找到本机 Antigravity 可执行文件: ${antigravityExePath}`
      );
    }

    if (!launchingPromise) {
      launchingPromise = (async () => {
        audit?.info('Antigravity is not running; auto-launching Antigravity.exe', {
          exe: antigravityExePath,
        });
        const child = spawn(antigravityExePath, [], {
          detached: true,
          stdio: 'ignore',
          windowsHide: false,
        });
        child.unref();

        const deadline = Date.now() + launchTimeoutMs;
        while (Date.now() < deadline) {
          await sleep(1200);
          const hub = discoverActiveHub();
          if (!hub.ok) continue;
          try {
            const auth = await probeAuthOnHub(hub);
            if (!auth.loggedIn) {
              throw new AgentError(
                'ANTIGRAVITY_NOT_LOGGED_IN',
                `Antigravity 已启动但未登录 (${auth.reason || 'unauthenticated'})`
              );
            }
            audit?.info('Antigravity auto-launch succeeded and Hub is ready', {
              pid: hub.pid,
              httpPort: hub.httpPort,
              lsVersion: hub.lsVersion,
            });
            return hub;
          } catch (err) {
            if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
              throw err;
            }
          }
        }

        throw new AgentError(
          'ANTIGRAVITY_LAUNCH_TIMEOUT',
          `自动拉起 Antigravity 超时 (${Math.round(launchTimeoutMs / 1000)}s 内 Hub 未就绪)`
        );
      })().finally(() => {
        launchingPromise = null;
      });
    }

    return launchingPromise;
  }

  // ─── Registered Projects Helpers ───────────────────────────────────────────

  function readRegisteredProjectsFromDisk() {
    const projDir = path.join(getGeminiRootDir(), 'config', 'projects');
    if (!fs.existsSync(projDir)) return [];
    const results = [];
    let files = [];
    try {
      files = fs.readdirSync(projDir).filter((f) => f.endsWith('.json'));
    } catch {
      return [];
    }

    for (const f of files) {
      try {
        const raw = JSON.parse(fs.readFileSync(path.join(projDir, f), 'utf-8'));
        if (!raw || raw.sidecar || !raw.id) continue;
        const folderUri = raw.projectResources?.resources?.[0]?.folderUri || '';
        const localPath = folderUri ? fileUriToLocalPath(folderUri) : '';
        if (!localPath) continue;
        results.push({
          projectId: String(raw.id),
          name: String(raw.name || path.basename(localPath)),
          path: localPath,
          folderUri,
        });
      } catch { /* skip malformed */ }
    }
    return results;
  }

  async function registerProjectInAntigravity(name, absDir) {
    const folderUri = pathToFileURL(absDir).href;
    const hub = discoverActiveHub();
    if (hub.ok) {
      try {
        const res = await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/CreateProject',
          {
            project: {
              name,
              projectResources: {
                resources: [{ folderUri }],
              },
              permissionGrants: { v2Migrated: true },
              settings: {},
              isWorkspaceOnly: false,
            },
          },
          8000
        );
        // Best-effort workspace trust grant so agent runs never block on workspace trust modal
        await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/SetWorkspaceTrust',
          { folderUri, trusted: true },
          4000
        ).catch(() => {});

        if (res?.project?.id) {
          return String(res.project.id);
        }
      } catch {
        // Fallback to disk registration below
      }
    }

    const projDir = path.join(getGeminiRootDir(), 'config', 'projects');
    fs.mkdirSync(projDir, { recursive: true });
    const id = crypto.randomUUID();
    const record = {
      id,
      name,
      projectResources: {
        resources: [{ folderUri }],
      },
      permissionGrants: { v2Migrated: true },
      settings: {},
      isWorkspaceOnly: false,
    };
    fs.writeFileSync(path.join(projDir, `${id}.json`), JSON.stringify(record, null, 2), 'utf-8');
    return id;
  }

  async function unregisterProjectInAntigravity(projectId, absDir) {
    const hub = discoverActiveHub();
    if (projectId && hub.ok) {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/DeleteProject',
        { projectId },
        6000
      ).catch(() => {});
    }

    const projDir = path.join(getGeminiRootDir(), 'config', 'projects');
    if (!fs.existsSync(projDir)) return;
    const targetCmp = absDir ? path.resolve(absDir).toLowerCase() : '';
    for (const f of fs.readdirSync(projDir).filter((x) => x.endsWith('.json'))) {
      const full = path.join(projDir, f);
      try {
        const raw = JSON.parse(fs.readFileSync(full, 'utf-8'));
        if (raw?.sidecar) continue;
        const pUri = raw?.projectResources?.resources?.[0]?.folderUri || '';
        const pLocal = pUri ? fileUriToLocalPath(pUri).toLowerCase() : '';
        if ((projectId && raw?.id === projectId) || (targetCmp && pLocal === targetCmp)) {
          fs.unlinkSync(full);
        }
      } catch { /* ignore */ }
    }
  }

  function readWorkspaceConversationStats() {
    const dbPath = path.join(getAntigravityDataDir(), 'conversation_summaries.db');
    const byPathCmp = new Map();
    if (!fs.existsSync(dbPath)) return byPathCmp;

    let db = null;
    try {
      db = new DatabaseSync(dbPath, { open: true, readOnly: true });
      const rows = db
        .prepare(
          `SELECT conversation_id, workspace_uris, status, not_fully_idle, last_modified_time
             FROM conversation_summaries
            WHERE parent_conversation_id = '' AND killed = 0
            ORDER BY last_modified_time DESC
            LIMIT 200`
        )
        .all();

      for (const r of rows) {
        let uris = [];
        try { uris = JSON.parse(r.workspace_uris || '[]'); } catch { uris = []; }
        if (!Array.isArray(uris) || !uris[0]) continue;
        const localPath = fileUriToLocalPath(uris[0]);
        if (!localPath) continue;
        const key = localPath.toLowerCase();

        const rawStatus = String(r.status || '');
        let st = 'idle';
        if (rawStatus === 'CASCADE_RUN_STATUS_RUNNING' || Number(r.not_fully_idle) === 1) {
          st = 'running';
        } else if (rawStatus.includes('WAIT')) {
          st = 'waiting_approval';
        } else if (rawStatus.includes('ERROR')) {
          st = 'error';
        }

        const existing = byPathCmp.get(key);
        if (!existing) {
          byPathCmp.set(key, {
            conversationCount: 1,
            latestConversationId: r.conversation_id,
            recentStatus: st,
            lastUpdatedAt: r.last_modified_time || null,
          });
        } else {
          existing.conversationCount += 1;
          if (st === 'running') existing.recentStatus = 'running';
        }
      }
    } catch { /* ignore sqlite busy */ } finally {
      try { db?.close(); } catch { /* ignore */ }
    }
    return byPathCmp;
  }

  // ─── Cascade Execution, Transcript Inspection & Cancellation ───────────────

  async function startCascadeTask({
    projectId = '',
    projectName = '',
    projectPath,
    title,
    prompt,
    model = '',
  }) {
    checkLocalFaultInjection('task_send');
    const hub = await ensureReady();
    const absDir = path.resolve(projectPath);
    const wsUri = pathToFileURL(absDir).href;

    let effectiveProjectId = String(projectId || '').trim();
    if (!effectiveProjectId) {
      effectiveProjectId = await registerProjectInAntigravity(
        projectName || path.basename(absDir),
        absDir
      );
    }

    // Ensure workspace trust before dispatching task
    await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/SetWorkspaceTrust',
      { folderUri: wsUri, trusted: true },
      4000
    ).catch(() => {});

    const effectiveModel = String(model || '').trim() || 'pro';
    const createBody = {
      projectId: effectiveProjectId,
      title: String(title || projectName || path.basename(absDir)).slice(0, 120),
      model: effectiveModel,
      tags: ['clawbridge-agent'],
      prompt: [{ text: String(prompt) }],
    };

    const createData = await callHubRpc(
      hub,
      'product.v1.ConversationService/CreateConversation',
      createBody,
      25_000
    );

    const cascadeId = String(
      createData?.conversation?.id || createData?.id || ''
    ).trim();
    if (!cascadeId) {
      throw new AgentError(
        'ANTIGRAVITY_RPC_ERROR',
        'CreateConversation 未返回有效的会话 ID'
      );
    }

    return {
      conversationId: cascadeId,
      projectId: effectiveProjectId,
      model: effectiveModel,
      hubPort: hub.httpPort,
    };
  }

  function parseConversationTranscript(conversationId) {
    const logDir = path.join(getAntigravityDataDir(), 'brain', conversationId, '.system_generated', 'logs');
    const trPath = path.join(logDir, 'transcript.jsonl');
    const trFullPath = path.join(logDir, 'transcript_full.jsonl');

    if (!fs.existsSync(trPath)) {
      return {
        exists: false,
        totalSteps: 0,
        userCount: 0,
        modelStepCount: 0,
        lastStepHasToolCalls: false,
        hasErrorStep: false,
        errorMessage: null,
        replyText: '',
        messages: [],
        toolActions: [],
      };
    }

    const lines = fs.readFileSync(trPath, 'utf-8').split(/\r?\n/).filter(Boolean);
    let fullLines = null;
    const getFullStep = (idx) => {
      if (!fs.existsSync(trFullPath)) return null;
      if (!fullLines) {
        try {
          fullLines = fs.readFileSync(trFullPath, 'utf-8').split(/\r?\n/);
        } catch {
          fullLines = [];
        }
      }
      if (!fullLines[idx]) return null;
      try {
        return JSON.parse(fullLines[idx]);
      } catch {
        return null;
      }
    };

    let userCount = 0;
    let modelStepCount = 0;
    let lastStepHasToolCalls = false;
    let hasErrorStep = false;
    let errorMessage = null;
    const replyParts = [];
    const messages = [];
    const toolActions = [];

    lines.forEach((line, idx) => {
      let step;
      try {
        step = JSON.parse(line);
      } catch {
        return;
      }
      const trunc = Array.isArray(step.truncated_fields) ? step.truncated_fields : [];

      if (step.source === 'USER_EXPLICIT' && step.type === 'USER_INPUT') {
        userCount += 1;
        modelStepCount = 0;
        replyParts.length = 0;
        hasErrorStep = false;
        errorMessage = null;
        lastStepHasToolCalls = false;
        return;
      }

      if (step.status === 'ERROR') {
        hasErrorStep = true;
        let errTxt = String(step.content || step.error || '').trim();
        if (trunc.includes('content')) {
          const full = getFullStep(idx);
          if (full?.content) errTxt = String(full.content).trim();
        }
        errorMessage = errTxt.slice(0, 500) || 'Antigravity step status=ERROR';
      }

      // Detect system-injected fatal/auth errors if any
      if (step.type === 'ERROR_MESSAGE' || step.source === 'ERROR') {
        hasErrorStep = true;
        errorMessage = String(step.content || 'Antigravity execution error').slice(0, 500);
      }

      if (step.source === 'MODEL' && step.type === 'PLANNER_RESPONSE') {
        modelStepCount += 1;
        let content = String(step.content || '').trim();
        let toolCalls = Array.isArray(step.tool_calls) ? step.tool_calls : [];

        if (trunc.includes('content') || trunc.includes('tool_calls')) {
          const full = getFullStep(idx);
          if (full) {
            if (typeof full.content === 'string') content = full.content.trim();
            if (Array.isArray(full.tool_calls)) toolCalls = full.tool_calls;
          }
        }

        lastStepHasToolCalls = toolCalls.length > 0;
        for (const tc of toolCalls) {
          if (tc?.name && tc.name !== 'update_focus' && tc.name !== 'update_steps') {
            toolActions.push({
              stepIndex: step.step_index ?? idx,
              tool: tc.name,
            });
          }
        }

        if (content) {
          replyParts.push(content);
          messages.push({
            stepIndex: step.step_index ?? idx,
            role: 'assistant',
            text: content,
            createdAt: step.created_at || null,
          });
        }
      } else {
        // Tool response or generic step arrived after tool_calls
        if (step.source !== 'MODEL') {
          // Keep lastStepHasToolCalls true until the NEXT MODEL step responds!
        }
      }
    });

    return {
      exists: true,
      totalSteps: lines.length,
      userCount,
      modelStepCount,
      lastStepHasToolCalls,
      hasErrorStep,
      errorMessage,
      replyText: replyParts.join('\n\n').trim(),
      messages,
      toolActions,
    };
  }

  function readDbConversationRow(conversationId) {
    const dbPath = path.join(getAntigravityDataDir(), 'conversation_summaries.db');
    if (!fs.existsSync(dbPath)) return null;
    let db = null;
    try {
      db = new DatabaseSync(dbPath, { open: true, readOnly: true });
      const row = db
        .prepare(
          `SELECT conversation_id, status, not_fully_idle, step_count, last_modified_time
             FROM conversation_summaries
            WHERE conversation_id = ?`
        )
        .get(conversationId);
      const children = db
        .prepare(
          `SELECT conversation_id, status, not_fully_idle
             FROM conversation_summaries
            WHERE parent_conversation_id = ?`
        )
        .all(conversationId);
      const runningSubagents = children.filter(
        (c) => c.status === 'CASCADE_RUN_STATUS_RUNNING' || Number(c.not_fully_idle) === 1
      ).length;
      return row ? { ...row, runningSubagents } : null;
    } catch {
      return null;
    } finally {
      try { db?.close(); } catch { /* ignore */ }
    }
  }

  async function inspectTaskConversation(conversationId) {
    const tr = parseConversationTranscript(conversationId);
    const dbRow = readDbConversationRow(conversationId);
    const hub = discoverActiveHub();

    let rpcRunState = null;
    if (hub.ok) {
      try {
        const conv = await callHubRpc(
          hub,
          'product.v1.ConversationService/GetConversation',
          { conversationId },
          5000
        );
        rpcRunState = conv?.state?.runState || null;
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          return {
            phase: 'error',
            errorCode: 'ANTIGRAVITY_NOT_LOGGED_IN',
            errorMessage: err.message,
            transcript: tr,
          };
        }
      }
    }

    const dbStatus = String(dbRow?.status || '');
    const dbBusy =
      dbStatus === 'CASCADE_RUN_STATUS_RUNNING' ||
      Number(dbRow?.not_fully_idle || 0) === 1 ||
      Number(dbRow?.runningSubagents || 0) > 0;
    const rpcBusy = rpcRunState === 'RUN_STATE_RUNNING' || rpcRunState === 'RUN_STATE_CANCELLING';

    if (dbStatus.includes('ERROR') || tr.hasErrorStep) {
      // Only treat as final error once it is no longer actively retrying inside a running turn
      if (!rpcBusy && !dbBusy) {
        return {
          phase: 'error',
          errorCode: 'ANTIGRAVITY_TASK_ERROR',
          errorMessage: tr.errorMessage || `Antigravity 执行返回错误状态 (${dbStatus || 'STEP_ERROR'})`,
          stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
          transcript: tr,
        };
      }
    }

    if (dbStatus.includes('WAIT') && !rpcBusy) {
      return {
        phase: 'waiting_approval',
        errorCode: 'ANTIGRAVITY_MODAL_BLOCKED',
        errorMessage: `Antigravity 当前处于等待人工确认/弹窗状态 (${dbStatus})`,
        stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
        transcript: tr,
      };
    }

    const isIdleNow = !rpcBusy && !dbBusy && (!hub.ok ? false : rpcRunState === 'RUN_STATE_IDLE' || rpcRunState === null);
    if (isIdleNow && tr.userCount >= 1 && tr.modelStepCount >= 1 && !tr.lastStepHasToolCalls) {
      return {
        phase: 'completed_candidate',
        stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
        transcript: tr,
      };
    }

    return {
      phase: 'running',
      rpcRunState,
      dbStatus,
      stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
      transcript: tr,
    };
  }

  async function cancelCascadeTask(conversationId) {
    const hub = discoverActiveHub();
    if (!hub.ok) return { hubOnline: false };
    const results = {};
    try {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/CancelCascadeInvocation',
        { cascadeId: conversationId },
        6000
      );
      results.cancelInvocation = true;
    } catch (e) {
      results.cancelInvocationError = e.message;
    }
    try {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/ForceStopCascadeTree',
        { conversationId },
        6000
      );
      results.forceStopTree = true;
    } catch (e) {
      results.forceStopTreeError = e.message;
    }
    return { hubOnline: true, ...results };
  }

  return {
    discoverActiveHub,
    getStatus,
    ensureReady,
    readRegisteredProjectsFromDisk,
    registerProjectInAntigravity,
    unregisterProjectInAntigravity,
    readWorkspaceConversationStats,
    startCascadeTask,
    inspectTaskConversation,
    parseConversationTranscript,
    cancelCascadeTask,
  };
}
