/**
 * ClawBridge Agent Edition — Resident Local Host Daemon (Zero-VPS-Change Edition)
 *
 * Connects outbound over WSS to an existing unmodified ClawBridge Relay
 * (configured via `CLAWBRIDGE_AGENT_RELAY_URL` or `config.json`, e.g. `wss://relay.example.com`)
 * using an isolated dedicated `(hostBridgeId <-> callerPhoneId)` pair:
 *   - Zero changes to Relay server or Mobile ClawBridge
 *   - Zero inbound listening ports opened on the Windows laptop
 *   - Dual-layer authentication: Relay SHA-256 `deviceToken` + Host SHA-256 `appSecret` verification
 *   - Persistent task state (`tasks.json`) & full audit logs (`commands.jsonl`, `deletions.jsonl`)
 */

import fs from 'node:fs';
import os from 'node:os';
import crypto from 'node:crypto';
import WebSocket from 'ws';
import { getAgentDataDir, loadHostConfig } from './config.mjs';
import { createAuditLogger } from './audit-logger.mjs';
import { createAntigravityDriver } from './antigravity-driver.mjs';
import { createProjectManager } from './project-manager.mjs';
import { createTaskManager } from './task-manager.mjs';
import { AgentError } from '../shared/errors.mjs';
import { resilientLookup } from '../shared/dns-resolver.mjs';
import { safeVerifySecretAgainstSha256 } from '../shared/token-codec.mjs';

const PROTOCOL_VERSION = 1;
const HEARTBEAT_PING_MS = 25_000;
const HEARTBEAT_DEAD_MS = 75_000;

function loadHostVersion() {
  try {
    const pkg = JSON.parse(fs.readFileSync(new URL('../package.json', import.meta.url), 'utf-8'));
    return pkg?.version ? String(pkg.version) : null;
  } catch {
    return null;
  }
}

const HOST_VERSION = loadHostVersion();

const dataDir = getAgentDataDir();
const config = loadHostConfig(dataDir);
const audit = createAuditLogger(dataDir);

if (
  !config.relayUrl ||
  !config.hostDeviceId ||
  !config.hostDeviceToken ||
  !config.callerSecretSha256
) {
  audit.error(
    'Missing relayUrl or provisioned Host credentials in config.json. Set CLAWBRIDGE_AGENT_RELAY_URL or run `node scripts/provision-pair.mjs --relay wss://relay.example.com` / `scripts/install-agent-service.ps1`.'
  );
  process.exit(2);
}

const driver = createAntigravityDriver({
  dataDir,
  antigravityExePath: config.antigravityExePath,
  launchTimeoutMs: config.launchTimeoutMs,
  audit,
});

let taskManagerRef = null;

const projectManager = createProjectManager({
  dataDir,
  getWorkspaceRootDir: () => config.workspaceRootDir,
  driver,
  audit,
  getActiveTaskForProjectPath: (projectPath) =>
    taskManagerRef ? taskManagerRef.getActiveTaskForProjectPath(projectPath) : null,
});

const taskManager = createTaskManager({
  dataDir,
  driver,
  projectManager,
  audit,
  maxTaskRuntimeMs: config.maxTaskRuntimeMs,
  getAutoAnswerRecommendedMinutes: () => config.autoAnswerRecommendedMinutes,
});
taskManagerRef = taskManager;

await taskManager.reconcileOnStartup();

// ─── Command Router ──────────────────────────────────────────────────────────

async function dispatchCommand(command, params = {}, caller = {}, reqId = null) {
  switch (command) {
    case 'status': {
      const ag = await driver.getStatus();
      if (ag.running && !ag.loggedIn) {
        throw new AgentError(
          'ANTIGRAVITY_NOT_LOGGED_IN',
          `本机 Antigravity 进程在运行但未登录或凭证已失效 (${ag.authReason || 'unauthenticated'})`,
          {
            hostOnline: true,
            hostVersion: HOST_VERSION,
            hostname: os.hostname(),
            antigravity: ag,
            queue: taskManager.getQueueSummary(),
          }
        );
      }
      return {
        hostOnline: true,
        hostVersion: HOST_VERSION,
        hostDeviceId: config.hostDeviceId,
        hostname: os.hostname(),
        platform: process.platform,
        uptimeSec: Math.floor(process.uptime()),
        workspaceRootDir: config.workspaceRootDir,
        dataDir,
        auditLogsDir: audit.logsDir,
        autoAnswerRecommendedMinutes: config.autoAnswerRecommendedMinutes,
        antigravity: ag,
        queue: taskManager.getQueueSummary(),
      };
    }

    case 'projects.list':
      return projectManager.listProjects();

    case 'projects.create':
      return await projectManager.createProject(params, caller);

    case 'projects.delete':
      return await projectManager.deleteProject(params, caller, reqId);

    case 'projects.purge':
      return await projectManager.purgeProjects(params, caller, reqId);

    case 'task.send':
      return await taskManager.sendTask(params, caller);

    case 'task.message':
      return await taskManager.sendTaskMessage(params, caller);

    case 'tasks.list':
      return taskManager.listTasks(params);

    case 'task.status':
      return taskManager.getTaskStatus(params);

    case 'task.output':
      return taskManager.getTaskOutput(params);

    case 'task.answer':
      return await taskManager.answerTask(params, caller);

    case 'task.cancel':
      return await taskManager.cancelTask(params, caller);

    default:
      throw new AgentError('UNKNOWN_COMMAND', `不支持的指令: ${String(command)}`);
  }
}

// ─── Outbound WSS Connection & Auto-Reconnect Loop ───────────────────────────

let stopping = false;
let currentWs = null;
let reconnectAttempt = 0;
let reconnectTimer = null;
let heartbeatTimer = null;
let lastPongAt = 0;

function sendV1(ws, type, payload = {}, reqId = crypto.randomUUID(), route = null) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    const env = {
      v: PROTOCOL_VERSION,
      type,
      reqId,
      ts: Date.now(),
      payload,
    };
    if (route && typeof route === 'object') {
      env._route = route;
    }
    ws.send(JSON.stringify(env));
  }
}

function scheduleReconnect() {
  if (stopping || reconnectTimer) return;
  const delays = [1000, 2000, 5000, 10000, 15000];
  const delayMs = delays[Math.min(reconnectAttempt, delays.length - 1)];
  reconnectAttempt += 1;
  // Keep reconnectTimer referenced so the resident daemon never exits during network outages
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connectToRelay();
  }, delayMs);
}

function clearHeartbeat() {
  if (heartbeatTimer) {
    clearInterval(heartbeatTimer);
    heartbeatTimer = null;
  }
}

function connectToRelay() {
  if (stopping) return;

  audit.info('Connecting outbound to Relay', {
    relayUrl: config.relayUrl,
    hostDeviceId: config.hostDeviceId,
    attempt: reconnectAttempt + 1,
  });

  const wsOptions = {
    handshakeTimeout: 15_000,
    lookup: resilientLookup,
  };
  if (config.trustSelfSigned) {
    wsOptions.rejectUnauthorized = false;
  }

  const ws = new WebSocket(config.relayUrl, wsOptions);
  currentWs = ws;
  lastPongAt = Date.now();

  ws.on('open', () => {
    lastPongAt = Date.now();
    sendV1(ws, 'hello', {
      role: 'bridge',
      deviceId: config.hostDeviceId,
      deviceToken: config.hostDeviceToken,
      deviceName: `AgentHost-${os.hostname()}`,
    });

    clearHeartbeat();
    heartbeatTimer = setInterval(() => {
      if (ws.readyState !== WebSocket.OPEN) return;
      if (Date.now() - lastPongAt > HEARTBEAT_DEAD_MS) {
        audit.warn('Relay heartbeat timed out (>75s); reconnecting');
        ws.terminate();
        return;
      }
      try {
        ws.ping();
        sendV1(ws, 'ping', {});
      } catch { /* ignore */ }
    }, HEARTBEAT_PING_MS);
    heartbeatTimer.unref?.();
  });

  ws.on('pong', () => {
    lastPongAt = Date.now();
  });

  ws.on('message', async (rawBuf) => {
    lastPongAt = Date.now();
    let msg;
    try {
      msg = JSON.parse(rawBuf.toString('utf-8'));
    } catch {
      return;
    }

    if (msg.type === 'hello.ack') {
      reconnectAttempt = 0;
      audit.info('Authenticated and online on Relay', {
        hostDeviceId: config.hostDeviceId,
        paired: msg.payload?.paired,
        peerOnline: msg.payload?.peerOnline,
      });
      return;
    }

    if (msg.type === 'hello.error' || msg.type === 'protocol.error') {
      audit.error(`Relay returned ${msg.type}`, msg.payload);
      return;
    }

    if (msg.type === 'pong' || msg.type === 'presence' || msg.type === 'pair.result') {
      return;
    }

    if (msg.type === 'agent.request') {
      const reqId = msg.reqId || crypto.randomUUID();
      const route = msg._route || null;
      const payload = msg.payload && typeof msg.payload === 'object' ? msg.payload : {};
      const command = payload.command;
      const params = payload.params && typeof payload.params === 'object' ? payload.params : {};
      const callerId = String(payload.callerId || route?.phoneId || 'agent_caller').slice(0, 80);
      const caller = {
        callerId,
        ip: 'relay_pair',
      };
      const startedMs = Date.now();

      // End-to-end application secret verification (defense-in-depth on top of Relay pair auth)
      if (!safeVerifySecretAgainstSha256(payload.authSecret, config.callerSecretSha256)) {
        audit.recordCommand({
          reqId,
          callerId,
          callerIp: caller.ip,
          command: command || 'unknown',
          params: {},
          ok: false,
          errorCode: 'AUTH_FAILED',
          errorMessage: 'Caller application secret verification failed',
          durationMs: Date.now() - startedMs,
        });
        sendV1(
          ws,
          'agent.response',
          {
            ok: false,
            command,
            error: {
              code: 'AUTH_FAILED',
              message: 'Caller token secret mismatch',
            },
          },
          reqId,
          route
        );
        return;
      }

      try {
        const data = await dispatchCommand(command, params, caller, reqId);
        const durationMs = Date.now() - startedMs;
        audit.recordCommand({
          reqId,
          callerId,
          callerIp: caller.ip,
          command,
          params,
          ok: true,
          resultSummary: {
            taskId: data?.taskId || null,
            status: data?.status || null,
            total: data?.total ?? null,
          },
          durationMs,
        });
        sendV1(
          ws,
          'agent.response',
          {
            ok: true,
            command,
            data,
          },
          reqId,
          route
        );
      } catch (err) {
        const durationMs = Date.now() - startedMs;
        const agentErr =
          err instanceof AgentError
            ? err
            : new AgentError('INTERNAL_ERROR', err?.message || 'Unknown host error');

        audit.recordCommand({
          reqId,
          callerId,
          callerIp: caller.ip,
          command,
          params,
          ok: false,
          errorCode: agentErr.code,
          errorMessage: agentErr.message,
          durationMs,
        });

        sendV1(
          ws,
          'agent.response',
          {
            ok: false,
            command,
            error: agentErr.toJSON(),
          },
          reqId,
          route
        );
      }
    }
  });

  ws.on('close', (code, reasonBuf) => {
    clearHeartbeat();
    if (currentWs === ws) currentWs = null;
    const reason = reasonBuf ? reasonBuf.toString('utf-8') : '';
    audit.warn('Relay WebSocket closed', { code, reason });
    scheduleReconnect();
  });

  ws.on('error', (err) => {
    audit.warn('Relay WebSocket error', { error: err.message });
  });
}

// Keep resident event loop alive until explicit shutdown
const daemonKeepAliveTimer = setInterval(() => {}, 60_000);

function gracefulShutdown(signal) {
  if (stopping) return;
  stopping = true;
  audit.info(`Shutting down ClawBridge Agent Host (${signal})`);
  clearInterval(daemonKeepAliveTimer);
  clearHeartbeat();
  if (reconnectTimer) clearTimeout(reconnectTimer);
  taskManager.stop();
  if (currentWs) {
    try { currentWs.close(1000, 'host_shutdown'); } catch { /* ignore */ }
  }
  process.exit(0);
}

process.on('SIGINT', () => gracefulShutdown('SIGINT'));
process.on('SIGTERM', () => gracefulShutdown('SIGTERM'));

audit.info('ClawBridge Agent Host daemon started', {
  hostVersion: HOST_VERSION,
  hostDeviceId: config.hostDeviceId,
  workspaceRootDir: config.workspaceRootDir,
  dataDir,
});
connectToRelay();
