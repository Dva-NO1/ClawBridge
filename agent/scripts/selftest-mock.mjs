#!/usr/bin/env node
/**
 * ClawBridge Agent Edition — Fast Cross-Platform Mock Relay Self-Test Suite
 *
 * Runs completely offline on localhost (`ws://127.0.0.1:<ephemeral>`) with zero
 * Windows Scheduled Task, Antigravity IDE, or external network dependencies.
 *
 * Covers:
 *   1. Dual-token codec (`shared/token-codec.mjs`) & SHA-256 secret verification
 *   2. CLI argument validation & `--help` schema (`cli/clawbridge-agent.mjs`)
 *   3. Regression test for Item #2 (`--prompt` literal vs `@file` / `--prompt-file` / `--prompt-text`)
 *   4. Real `host/index.mjs` outbound Protocol v1 connection, auth, `status` (`hostVersion`), `tasks.list`, `projects.purge`, `UNKNOWN_COMMAND`, and `HOST_OFFLINE`
 *   5. Real `createTaskManager` + `createProjectManager` + `createAuditLogger` (mock driver) for `tasks.list`, `projects.delete`, `projects.purge` (`list`, `--name`, `PROJECT_NOT_FOUND`, `--all`), and `deletions.jsonl`
 *   6. Backward compatibility against mock old Host (`hostVersion` omitted, `UNKNOWN_COMMAND`, malformed `PROTOCOL_ERROR`)
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import crypto from 'node:crypto';
import assert from 'node:assert/strict';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawn } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { WebSocketServer, WebSocket } from 'ws';

import {
  sha256Hex,
  safeVerifySecretAgainstSha256,
  encodeCallerToken,
  decodeCallerToken,
  encodeHostToken,
  decodeHostToken,
} from '../shared/token-codec.mjs';
import { AgentError } from '../shared/errors.mjs';
import { createAuditLogger } from '../host/audit-logger.mjs';
import { createProjectManager } from '../host/project-manager.mjs';
import { createTaskManager } from '../host/task-manager.mjs';
import {
  createAntigravityDriver,
  normalizePendingAskQuestion,
  buildAskQuestionInteractionPayload,
  buildStructuredCascadeItems,
  validateLeadingSlashCommands,
  inspectSwarmArtifacts,
  UNSUPPORTED_UI_ONLY_SLASH_COMMANDS,
  fileUriToLocalPath,
} from '../host/antigravity-driver.mjs';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const AGENT_BRIDGE_DIR = path.resolve(SCRIPT_DIR, '..');
const CLI_PATH = path.join(AGENT_BRIDGE_DIR, 'cli', 'clawbridge-agent.mjs');
const HOST_PATH = path.join(AGENT_BRIDGE_DIR, 'host', 'index.mjs');
const PKG = JSON.parse(fs.readFileSync(path.join(AGENT_BRIDGE_DIR, 'package.json'), 'utf-8'));

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function logSection(title) {
  console.log(`\n=== ${title} ===`);
}

function logPass(name) {
  console.log(`  [PASS] ${name}`);
}

/**
 * Generates an isolated dual-token credential pair matching `provision-pair.mjs`.
 */
function createTestCredentials() {
  const hostDeviceId = `test-host-${crypto.randomBytes(6).toString('hex')}`;
  const hostDeviceToken = crypto.randomBytes(32).toString('hex');
  const callerDeviceId = `test-caller-${crypto.randomBytes(6).toString('hex')}`;
  const callerDeviceToken = crypto.randomBytes(32).toString('hex');
  const appSecret = crypto.randomBytes(32).toString('hex');
  const callerSecretSha256 = sha256Hex(appSecret);

  return {
    hostDeviceId,
    hostDeviceToken,
    callerDeviceId,
    callerDeviceToken,
    appSecret,
    callerSecretSha256,
    pairId: `pair-${crypto.randomBytes(6).toString('hex')}`,
    hostToken: encodeHostToken({ hostDeviceId, hostDeviceToken, callerSecretSha256 }),
    callerToken: encodeCallerToken({ callerDeviceId, callerDeviceToken, appSecret }),
  };
}

/**
 * In-process mock Protocol v1 Relay (`ws://127.0.0.1:<ephemeral>`).
 * Supports routing to either an in-process bridge handler OR a real `host/index.mjs` bridge socket.
 */
async function createMockRelay(creds) {
  const server = http.createServer();
  const wss = new WebSocketServer({ server });

  let bridgeSocket = null;
  let bridgeHandler = null;
  let bridgeOnlineWaiters = [];
  const pendingPhoneRoutes = new Map();
  const recordedRequests = [];

  function isBridgeAvailable() {
    return Boolean(bridgeHandler) || Boolean(bridgeSocket && bridgeSocket.readyState === WebSocket.OPEN);
  }

  function resolveBridgeOnlineWaiters() {
    if (!bridgeSocket || bridgeSocket.readyState !== WebSocket.OPEN) return;
    const waiters = bridgeOnlineWaiters.splice(0, bridgeOnlineWaiters.length);
    for (const w of waiters) {
      clearTimeout(w.timer);
      w.resolve();
    }
  }

  function sendV1(ws, type, payload = {}, reqId = crypto.randomUUID(), route = null) {
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    const env = { v: 1, type, reqId, ts: Date.now(), payload };
    if (route && typeof route === 'object') env._route = route;
    ws.send(JSON.stringify(env));
  }

  async function handlePhoneAgentRequest(ws, ctx, msg) {
    const reqId = msg.reqId || crypto.randomUUID();
    const payload = msg.payload && typeof msg.payload === 'object' ? msg.payload : {};
    recordedRequests.push({
      reqId,
      command: payload.command,
      params: payload.params,
      callerId: payload.callerId,
      hasAuthSecret: Boolean(payload.authSecret),
    });

    if (bridgeHandler) {
      if (!safeVerifySecretAgainstSha256(payload.authSecret, creds.callerSecretSha256)) {
        sendV1(
          ws,
          'agent.response',
          {
            ok: false,
            command: payload.command,
            error: { code: 'AUTH_FAILED', message: 'Caller token secret mismatch' },
          },
          reqId
        );
        return;
      }
      try {
        const resPayload = await bridgeHandler(payload, reqId);
        sendV1(ws, 'agent.response', resPayload, reqId);
      } catch (err) {
        const agentErr =
          err instanceof AgentError
            ? err
            : new AgentError('INTERNAL_ERROR', err?.message || 'Mock host error');
        sendV1(
          ws,
          'agent.response',
          { ok: false, command: payload.command, error: agentErr.toJSON() },
          reqId
        );
      }
      return;
    }

    if (bridgeSocket && bridgeSocket.readyState === WebSocket.OPEN) {
      pendingPhoneRoutes.set(reqId, ws);
      const forwarded = {
        ...msg,
        reqId,
        _route: { phoneId: ctx.deviceId, pairId: creds.pairId },
      };
      bridgeSocket.send(JSON.stringify(forwarded));
      return;
    }

    sendV1(
      ws,
      'desktop_offline',
      { reason: 'bridge_offline', requestType: 'agent.request', message: '桌面桥当前不在线' },
      reqId
    );
  }

  wss.on('connection', (ws) => {
    const ctx = { role: null, deviceId: null, authenticated: false };

    ws.on('message', async (rawBuf) => {
      let msg;
      try {
        msg = JSON.parse(rawBuf.toString('utf-8'));
      } catch {
        return;
      }

      if (msg.type === 'ping') {
        sendV1(ws, 'pong', {}, msg.reqId);
        return;
      }

      if (msg.type === 'hello') {
        const p = msg.payload || {};
        if (p.role === 'bridge') {
          if (p.deviceId !== creds.hostDeviceId || p.deviceToken !== creds.hostDeviceToken) {
            sendV1(ws, 'hello.error', { code: 'invalid_token', message: 'Invalid bridge token' }, msg.reqId);
            ws.close(4003, 'invalid_token');
            return;
          }
          ctx.role = 'bridge';
          ctx.deviceId = p.deviceId;
          ctx.authenticated = true;
          bridgeSocket = ws;
          sendV1(
            ws,
            'hello.ack',
            {
              role: 'bridge',
              deviceId: p.deviceId,
              paired: true,
              pairId: creds.pairId,
              peerDeviceId: creds.callerDeviceId,
              peerOnline: false,
            },
            msg.reqId
          );
          resolveBridgeOnlineWaiters();
          return;
        }

        if (p.role === 'phone') {
          const validPhone =
            p.deviceId === creds.callerDeviceId && p.deviceToken === creds.callerDeviceToken;
          if (!validPhone) {
            sendV1(
              ws,
              'hello.ack',
              { role: 'phone', deviceId: p.deviceId, paired: false, peerOnline: false },
              msg.reqId
            );
            return;
          }
          ctx.role = 'phone';
          ctx.deviceId = p.deviceId;
          ctx.authenticated = true;
          sendV1(
            ws,
            'hello.ack',
            {
              role: 'phone',
              deviceId: p.deviceId,
              paired: true,
              pairId: creds.pairId,
              peerDeviceId: creds.hostDeviceId,
              peerOnline: isBridgeAvailable(),
            },
            msg.reqId
          );
          return;
        }

        sendV1(ws, 'hello.error', { code: 'invalid_hello', message: 'Invalid role' }, msg.reqId);
        ws.close(4002, 'invalid_hello');
        return;
      }

      if (msg.type === 'agent.request' && ctx.role === 'phone' && ctx.authenticated) {
        await handlePhoneAgentRequest(ws, ctx, msg);
        return;
      }

      if (msg.type === 'agent.response' && ctx.role === 'bridge' && ctx.authenticated) {
        const targetPhone = pendingPhoneRoutes.get(msg.reqId);
        pendingPhoneRoutes.delete(msg.reqId);
        if (targetPhone && targetPhone.readyState === WebSocket.OPEN) {
          const clean = { ...msg };
          delete clean._route;
          targetPhone.send(JSON.stringify(clean));
        }
      }
    });

    ws.on('close', () => {
      if (bridgeSocket === ws) {
        bridgeSocket = null;
      }
      for (const [rid, phoneWs] of pendingPhoneRoutes.entries()) {
        if (phoneWs === ws) pendingPhoneRoutes.delete(rid);
      }
    });
  });

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });

  const addr = server.address();
  const url = `ws://127.0.0.1:${addr.port}`;

  return {
    url,
    setBridgeHandler(fn) {
      bridgeHandler = fn;
    },
    clearBridgeHandler() {
      bridgeHandler = null;
    },
    getRecordedRequests() {
      return [...recordedRequests];
    },
    clearRecordedRequests() {
      recordedRequests.length = 0;
    },
    waitForBridgeOnline(timeoutMs = 10_000) {
      if (bridgeSocket && bridgeSocket.readyState === WebSocket.OPEN) {
        return Promise.resolve();
      }
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          bridgeOnlineWaiters = bridgeOnlineWaiters.filter((w) => w.timer !== timer);
          reject(new Error(`Timed out waiting for Host bridge socket within ${timeoutMs}ms`));
        }, timeoutMs);
        bridgeOnlineWaiters.push({ resolve, timer });
      });
    },
    async close() {
      for (const w of bridgeOnlineWaiters.splice(0, bridgeOnlineWaiters.length)) {
        clearTimeout(w.timer);
      }
      for (const client of wss.clients) {
        try {
          client.terminate();
        } catch {
          /* ignore */
        }
      }
      await new Promise((resolve) => wss.close(() => resolve()));
      await new Promise((resolve) => server.close(() => resolve()));
    },
  };
}

/**
 * Spawns `cli/clawbridge-agent.mjs` asynchronously so the in-process mock Relay
 * continues serving WebSocket traffic on the parent event loop.
 */
function runCli(args, { env = {}, cwd = AGENT_BRIDGE_DIR, timeoutMs = 12_000 } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [CLI_PATH, ...args], {
      cwd,
      env: { ...process.env, ...env },
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true,
    });

    let stdout = '';
    let stderr = '';
    let finished = false;

    const timer = setTimeout(() => {
      if (finished) return;
      finished = true;
      try {
        child.kill();
      } catch {
        /* ignore */
      }
      reject(new Error(`CLI timed out after ${timeoutMs}ms: ${args.join(' ')}\nStderr: ${stderr}`));
    }, timeoutMs);

    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString('utf-8');
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString('utf-8');
    });
    child.on('error', (err) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      reject(err);
    });
    child.on('close', (code) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      const trimmed = stdout.trim();
      let json = null;
      try {
        json = trimmed ? JSON.parse(trimmed) : null;
      } catch (err) {
        reject(
          new Error(
            `CLI emitted invalid JSON (exit=${code}): ${err.message}\nArgs: ${args.join(' ')}\nStdout: ${trimmed}\nStderr: ${stderr}`
          )
        );
        return;
      }
      resolve({
        exitCode: code ?? -1,
        json,
        rawStdout: trimmed,
        rawStderr: stderr.trim(),
      });
    });
  });
}

function sendRawCallerRequest(relayUrl, creds, command, params = {}, timeoutMs = 8000) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(relayUrl);
    const reqId = crypto.randomUUID();
    let settled = false;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try {
        ws.close(1000, 'done');
      } catch {
        /* ignore */
      }
      if (err) reject(err);
      else resolve(val);
    };

    const timer = setTimeout(() => finish(new Error(`Raw caller timeout on ${command}`)), timeoutMs);

    ws.on('open', () => {
      ws.send(
        JSON.stringify({
          v: 1,
          type: 'hello',
          reqId: crypto.randomUUID(),
          ts: Date.now(),
          payload: {
            role: 'phone',
            deviceId: creds.callerDeviceId,
            deviceToken: creds.callerDeviceToken,
            deviceName: 'raw-caller',
          },
        })
      );
    });
    ws.on('message', (rawBuf) => {
      const msg = JSON.parse(rawBuf.toString('utf-8'));
      if (msg.type === 'hello.ack') {
        ws.send(
          JSON.stringify({
            v: 1,
            type: 'agent.request',
            reqId,
            ts: Date.now(),
            payload: {
              command,
              params,
              callerId: 'raw-caller',
              authSecret: creds.appSecret,
            },
          })
        );
      } else if (msg.type === 'agent.response' && msg.reqId === reqId) {
        finish(null, msg.payload);
      }
    });
    ws.on('error', (err) => finish(err));
  });
}

function createMockDriver() {
  const registeredProjects = new Map();
  return {
    async getStatus() {
      return {
        running: true,
        pid: 99999,
        httpPort: 19999,
        lsVersion: 'mock-1.0',
        loggedIn: true,
        planName: 'MockPro',
        exeInstalled: true,
      };
    },
    async ensureReady() {
      return { ok: true };
    },
    readRegisteredProjectsFromDisk() {
      return [...registeredProjects.values()];
    },
    readWorkspaceConversationStats() {
      return new Map();
    },
    async registerProjectInAntigravity(name, absDir) {
      const projectId = crypto.randomUUID();
      registeredProjects.set(projectId, {
        projectId,
        name,
        path: absDir,
        folderUri: `file://${absDir}`,
      });
      return projectId;
    },
    async unregisterProjectInAntigravity(projectId, absDir) {
      if (projectId && registeredProjects.has(projectId)) {
        registeredProjects.delete(projectId);
        return;
      }
      const target = absDir ? path.resolve(absDir).toLowerCase() : '';
      for (const [id, item] of registeredProjects.entries()) {
        if (target && path.resolve(item.path).toLowerCase() === target) {
          registeredProjects.delete(id);
        }
      }
    },
    parseConversationTranscript() {
      return { replyText: '', messages: [], toolActions: [], totalSteps: 0, modelStepCount: 0 };
    },
    async startCascadeTask() {
      return { conversationId: `mock-conv-${crypto.randomBytes(4).toString('hex')}` };
    },
    async inspectTaskConversation() {
      return { phase: 'completed_candidate', stepCount: 1, transcript: { replyText: 'mock done' } };
    },
    async cancelCascadeTask() {
      return { cancelled: true };
    },
  };
}

function buildPrepopulatedTasks(workspaceRootDir) {
  const baseMs = Date.UTC(2026, 0, 1, 0, 0, 0);
  const statuses = ['completed', 'failed', 'cancelled'];
  const list = [];
  for (let i = 0; i < 25; i++) {
    const projectName = i < 15 ? 'alpha-proj' : 'beta-proj';
    const createdAtMs = baseMs + i * 60_000;
    const createdAt = new Date(createdAtMs).toISOString();
    const status = statuses[i % statuses.length];
    const finishedAt = new Date(createdAtMs + 5000).toISOString();
    list.push({
      taskId: `task_seed_${String(i).padStart(2, '0')}`,
      projectId: `proj_${projectName}`,
      projectName,
      projectPath: path.join(workspaceRootDir, projectName),
      title: `Seeded Task #${i}`,
      prompt: `Prompt #${i}`,
      model: 'flash',
      callerId: 'selftest-seed',
      status,
      conversationId: null,
      stepCount: 1,
      createdAt,
      createdAtMs,
      startedAt: new Date(createdAtMs + 1000).toISOString(),
      finishedAt,
      updatedAt: finishedAt,
      error: status === 'failed' ? { code: 'TASK_FAILED', message: 'seeded failure' } : null,
      warning: null,
      output: { replyText: `output ${i}`, messages: [], toolActions: [], filesChanged: [] },
    });
  }
  return list;
}

async function stopChildProcess(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  await new Promise((resolve) => {
    const timer = setTimeout(() => {
      try {
        child.kill('SIGKILL');
      } catch {
        /* ignore */
      }
      resolve();
    }, 3000);
    child.once('exit', () => {
      clearTimeout(timer);
      resolve();
    });
    try {
      child.kill();
    } catch {
      clearTimeout(timer);
      resolve();
    }
  });
}

// ─── Test Suites ─────────────────────────────────────────────────────────────

function testTokenCodec(creds) {
  logSection('(a) Token Codec & SHA-256 Verification');

  const decodedCaller = decodeCallerToken(creds.callerToken);
  assert.equal(decodedCaller.callerDeviceId, creds.callerDeviceId);
  assert.equal(decodedCaller.callerDeviceToken, creds.callerDeviceToken);
  assert.equal(decodedCaller.appSecret, creds.appSecret);

  const decodedHost = decodeHostToken(creds.hostToken);
  assert.equal(decodedHost.hostDeviceId, creds.hostDeviceId);
  assert.equal(decodedHost.hostDeviceToken, creds.hostDeviceToken);
  assert.equal(decodedHost.callerSecretSha256, creds.callerSecretSha256);

  assert.throws(
    () => decodeCallerToken(creds.hostToken),
    (err) => err instanceof AgentError && err.code === 'AUTH_FAILED'
  );
  assert.throws(
    () => decodeHostToken(creds.callerToken),
    (err) => err instanceof AgentError && err.code === 'AUTH_FAILED'
  );

  for (const bad of ['', '   ', 'cbag_legacy_abc', 'cbag1_!!!not-json!!!']) {
    assert.throws(
      () => decodeCallerToken(bad),
      (err) => err instanceof AgentError && err.code === 'AUTH_FAILED'
    );
  }
  const badPayloadCaller =
    'cbag1_' +
    Buffer.from(JSON.stringify({ v: 1, r: 'caller', d: 'id', t: 'short', s: 'tiny' })).toString('base64url');
  assert.throws(
    () => decodeCallerToken(badPayloadCaller),
    (err) => err instanceof AgentError && err.code === 'AUTH_FAILED'
  );

  for (const badHost of ['', 'cbhost_wrong_prefix', 'cbhost1_not-valid-json']) {
    assert.throws(
      () => decodeHostToken(badHost),
      (err) => err instanceof AgentError && err.code === 'AUTH_FAILED'
    );
  }

  assert.equal(safeVerifySecretAgainstSha256(creds.appSecret, creds.callerSecretSha256), true);
  assert.equal(
    safeVerifySecretAgainstSha256(creds.appSecret, creds.callerSecretSha256.toUpperCase()),
    true
  );
  assert.equal(safeVerifySecretAgainstSha256('wrong-secret', creds.callerSecretSha256), false);
  assert.equal(safeVerifySecretAgainstSha256('', creds.callerSecretSha256), false);
  assert.equal(safeVerifySecretAgainstSha256(creds.appSecret, 'not-a-hex-hash'), false);

  logPass('Token round-trips, role mismatch rejection, malformed payloads, and SHA-256 verification');
}

async function testCliValidation(cliEnv, tmpRoot) {
  logSection('(b) CLI Parameter Validation & Help Output');

  const helpRes = await runCli(['--help'], { env: cliEnv });
  assert.equal(helpRes.exitCode, 0);
  assert.equal(helpRes.json.ok, true);
  const commandsList = helpRes.json.data?.commands || [];
  assert.ok(commandsList.some((c) => c.startsWith('tasks list')));
  assert.ok(commandsList.some((c) => c.startsWith('projects purge')));
  assert.ok(commandsList.some((c) => c.includes('--prompt <text-or-@file>')));
  assert.ok(commandsList.some((c) => c.includes('--auto-answer-minutes')));
  assert.ok(commandsList.some((c) => c.startsWith('task message --id <task_id>')));
  assert.ok(commandsList.some((c) => c.startsWith('task answer --id <task_id>')));
  assert.equal(helpRes.json.data?.exitCodes?.RESOURCE_OR_SANDBOX_ERROR, 7);
  assert.equal(helpRes.json.data?.exitCodes?.TASK_EXECUTION_ERROR, 8);

  const invalidArgCases = [
    { args: [], expectedCode: 'INVALID_ARGS' },
    { args: ['nonexistent', 'cmd'], expectedCode: 'UNKNOWN_COMMAND' },
    { args: ['projects', 'create'], expectedCode: 'INVALID_ARGS' },
    { args: ['projects', 'delete'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'send', '--prompt', 'hello'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'send', '--project', 'demo'], expectedCode: 'INVALID_ARGS' },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', 'hi', '--auto-answer-minutes', '-1'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', 'hi', '--auto-answer-minutes', '-0.05'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', 'hi', '--auto-answer-minutes', 'abc'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', 'hi', '--auto-answer-minutes'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', 'hi', '--auto-answer-minutes='],
      expectedCode: 'INVALID_ARGS',
    },
    { args: ['task', 'status'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'output'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'cancel'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--prompt', 'hello'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id', '   ', '--prompt', 'hello'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id', 'task_123'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id', 'task_123', '--prompt'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id', 'task_123', '--prompt', '   '], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'message', '--id', 'task_123', '--prompt', 'hi', '--model'], expectedCode: 'INVALID_ARGS' },
    {
      args: [
        'task',
        'message',
        '--id',
        'task_123',
        '--prompt-file',
        path.join(tmpRoot, 'no-such-file.txt'),
      ],
      expectedCode: 'PROMPT_FILE_NOT_FOUND',
    },
    { args: ['task', 'answer'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--option', '1'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', '   ', '--option', '1'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123'], expectedCode: 'INVALID_ARGS' },
    {
      args: ['task', 'answer', '--id', 'task_123', '--option', '1', '--text', 'custom'],
      expectedCode: 'INVALID_ARGS',
    },
    { args: ['task', 'answer', '--id', 'task_123', '--option', '0'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option', '-1'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option', '1.5'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option', 'abc'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option', '1,0'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option', '1,'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--option'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--text'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'answer', '--id', 'task_123', '--text', '   '], expectedCode: 'INVALID_ARGS' },
    {
      args: ['task', 'answer', '--id', 'task_123', '--option', '1', '--question', '-1'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'answer', '--id', 'task_123', '--option', '1', '--question', 'abc'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'answer', '--id', 'task_123', '--option', '1', '--question'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: ['task', 'answer', '--input-json', '{"id":"task_123","answers":[]}'],
      expectedCode: 'INVALID_ARGS',
    },
    {
      args: [
        'task',
        'answer',
        '--option',
        '1',
        '--input-json',
        '{"id":"task_123","answers":[{"questionIndex":0,"option":1}]}',
      ],
      expectedCode: 'INVALID_ARGS',
    },
    { args: ['tasks', 'list', '--limit', '0'], expectedCode: 'INVALID_ARGS' },
    { args: ['tasks', 'list', '--limit', '-1'], expectedCode: 'INVALID_ARGS' },
    { args: ['tasks', 'list', '--limit', 'abc'], expectedCode: 'INVALID_ARGS' },
    { args: ['tasks', 'list', '--limit', '1.5'], expectedCode: 'INVALID_ARGS' },
    { args: ['tasks', 'list', '--limit'], expectedCode: 'INVALID_ARGS' },
    { args: ['tasks', 'list', '--project'], expectedCode: 'INVALID_ARGS' },
    { args: ['projects', 'purge', '--name'], expectedCode: 'INVALID_ARGS' },
    { args: ['projects', 'purge', '--name', 'foo', '--all'], expectedCode: 'INVALID_ARGS' },
    { args: ['projects', 'purge', '--all', '--name', 'foo'], expectedCode: 'INVALID_ARGS' },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt', `@${path.join(tmpRoot, 'no-such-file.txt')}`],
      expectedCode: 'PROMPT_FILE_NOT_FOUND',
    },
    {
      args: ['task', 'send', '--project', 'demo', '--prompt-file', path.join(tmpRoot, 'no-such-file.txt')],
      expectedCode: 'PROMPT_FILE_NOT_FOUND',
    },
  ];

  for (const tc of invalidArgCases) {
    const res = await runCli(tc.args, { env: cliEnv });
    assert.equal(res.exitCode, 2, `Expected exitCode 2 for [${tc.args.join(' ')}], got ${res.exitCode}`);
    assert.equal(res.json.ok, false);
    assert.equal(
      res.json.error?.code,
      tc.expectedCode,
      `Expected ${tc.expectedCode} for [${tc.args.join(' ')}], got ${res.json.error?.code}`
    );
  }

  const emptyAtRes = await runCli(['task', 'send', '--project', 'demo', '--prompt', '@'], { env: cliEnv });
  assert.equal(emptyAtRes.exitCode, 2);
  assert.equal(emptyAtRes.json.ok, false);
  assert.ok(['INVALID_ARGS', 'PROMPT_FILE_NOT_FOUND'].includes(emptyAtRes.json.error?.code));

  const missingRelayRes = await runCli(['status'], {
    env: { ...cliEnv, CLAWBRIDGE_AGENT_RELAY_URL: '' },
  });
  assert.equal(missingRelayRes.exitCode, 2);
  assert.equal(missingRelayRes.json.ok, false);
  assert.equal(missingRelayRes.json.error?.code, 'MISSING_CONFIG');

  const missingTokenRes = await runCli(['status'], {
    env: { ...cliEnv, CLAWBRIDGE_AGENT_TOKEN: '' },
  });
  assert.equal(missingTokenRes.exitCode, 2);
  assert.equal(missingTokenRes.json.ok, false);
  assert.equal(missingTokenRes.json.error?.code, 'MISSING_CONFIG');

  logPass(`Validated --help + ${invalidArgCases.length + 3} CLI argument/error cases`);
}

async function testPromptResolutionRegression(relay, cliEnv, tmpRoot) {
  logSection('(c) Item #2 Regression Test — resolvePromptValue');

  const promptDir = path.join(tmpRoot, 'prompt-cwd');
  fs.mkdirSync(promptDir, { recursive: true });
  const filename = 'same-name-prompt.txt';
  const secretDiskContent = 'SECRET_DISK_FILE_CONTENT_DO_NOT_SEND';
  fs.writeFileSync(path.join(promptDir, filename), secretDiskContent, 'utf-8');

  relay.setBridgeHandler(async (payload) => {
    if (payload.command === 'task.send') {
      return {
        ok: true,
        command: 'task.send',
        data: { taskId: 'task_mock_prompt', status: 'queued', promptLength: payload.params?.prompt?.length || 0 },
      };
    }
    throw new AgentError('UNKNOWN_COMMAND', `Unexpected mock command: ${payload.command}`);
  });

  try {
    // Bare --prompt matching an existing file in cwd MUST remain literal text
    for (const literalInput of [filename, `./${filename}`]) {
      relay.clearRecordedRequests();
      const resLiteral = await runCli(['task', 'send', '--project', 'demo', '--prompt', literalInput], {
        env: cliEnv,
        cwd: promptDir,
      });
      assert.equal(resLiteral.exitCode, 0);
      assert.equal(resLiteral.json.ok, true);
      const reqLiteral = relay.getRecordedRequests().find((r) => r.command === 'task.send');
      assert.equal(
        reqLiteral?.params?.prompt,
        literalInput,
        `Bare --prompt "${literalInput}" matching disk file must send literal string, NEVER disk file content`
      );
    }

    // Explicit --prompt @file MUST read disk file content
    relay.clearRecordedRequests();
    const resAtFile = await runCli(['task', 'send', '--project', 'demo', '--prompt', `@${filename}`], {
      env: cliEnv,
      cwd: promptDir,
    });
    assert.equal(resAtFile.exitCode, 0);
    const reqAtFile = relay.getRecordedRequests().find((r) => r.command === 'task.send');
    assert.equal(reqAtFile?.params?.prompt, secretDiskContent);

    // Explicit --prompt-file MUST read disk file content
    relay.clearRecordedRequests();
    const resPromptFile = await runCli(['task', 'send', '--project', 'demo', '--prompt-file', filename], {
      env: cliEnv,
      cwd: promptDir,
    });
    assert.equal(resPromptFile.exitCode, 0);
    const reqPromptFile = relay.getRecordedRequests().find((r) => r.command === 'task.send');
    assert.equal(reqPromptFile?.params?.prompt, secretDiskContent);

    // Explicit --prompt-text MUST remain literal text
    relay.clearRecordedRequests();
    const resPromptText = await runCli(['task', 'send', '--project', 'demo', '--prompt-text', filename], {
      env: cliEnv,
      cwd: promptDir,
    });
    assert.equal(resPromptText.exitCode, 0);
    const reqPromptText = relay.getRecordedRequests().find((r) => r.command === 'task.send');
    assert.equal(reqPromptText?.params?.prompt, filename);
  } finally {
    relay.clearBridgeHandler();
  }

  logPass('Verified --prompt literal safety vs @file, --prompt-file, and --prompt-text');
}

async function testRealHostIntegration(relay, creds, cliEnv, tmpRoot, fakeHome) {
  logSection('(d) & (e) Real host/index.mjs Integration — hostVersion, tasks.list, auth & offline');

  const hostDataDir = path.join(tmpRoot, 'real-host-data');
  const hostWorkspaceDir = path.join(tmpRoot, 'real-host-workspace');
  fs.mkdirSync(hostDataDir, { recursive: true });
  fs.mkdirSync(hostWorkspaceDir, { recursive: true });

  fs.writeFileSync(
    path.join(hostDataDir, 'config.json'),
    JSON.stringify(
      {
        relayUrl: relay.url,
        hostToken: creds.hostToken,
        hostDeviceId: creds.hostDeviceId,
        hostDeviceToken: creds.hostDeviceToken,
        callerDeviceId: creds.callerDeviceId,
        callerSecretSha256: creds.callerSecretSha256,
        workspaceRootDir: hostWorkspaceDir,
        antigravityExePath: path.join(tmpRoot, 'nonexistent-antigravity.exe'),
      },
      null,
      2
    ),
    'utf-8'
  );

  const seededTasks = buildPrepopulatedTasks(hostWorkspaceDir);
  fs.writeFileSync(
    path.join(hostDataDir, 'tasks.json'),
    JSON.stringify({ version: 1, updatedAt: new Date().toISOString(), tasks: seededTasks }, null, 2),
    'utf-8'
  );

  let hostLogs = '';
  const hostProc = spawn(process.execPath, [HOST_PATH], {
    cwd: AGENT_BRIDGE_DIR,
    env: {
      ...process.env,
      CLAWBRIDGE_AGENT_DATA_DIR: hostDataDir,
      CLAWBRIDGE_AGENT_WORKSPACE_ROOT: hostWorkspaceDir,
      USERPROFILE: fakeHome,
      HOME: fakeHome,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true,
  });
  hostProc.stdout.on('data', (d) => {
    hostLogs += d.toString('utf-8');
  });
  hostProc.stderr.on('data', (d) => {
    hostLogs += d.toString('utf-8');
  });

  try {
    await relay.waitForBridgeOnline(10_000);

    // 1. status includes hostVersion === pkg.version
    const statusRes = await runCli(['status'], { env: cliEnv });
    assert.equal(statusRes.exitCode, 0, `Real host status failed. Host logs:\n${hostLogs}`);
    assert.equal(statusRes.json.ok, true);
    assert.equal(statusRes.json.data.hostOnline, true);
    assert.equal(statusRes.json.data.hostVersion, PKG.version);
    assert.equal(statusRes.json.data.autoAnswerRecommendedMinutes, 0);
    assert.equal(typeof statusRes.json.data.queue?.waitingInputCount, 'number');
    assert.equal(statusRes.json.data.antigravity.running, false);
    assert.equal(statusRes.json.data.antigravity.loggedIn, false);

    // Verify real host/index.mjs routes task.answer with deterministic exit codes (7 & 8)
    const missingAnswerRes = await runCli(
      ['task', 'answer', '--id', 'task_nonexistent_real_host', '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(missingAnswerRes.exitCode, 7);
    assert.equal(missingAnswerRes.json.ok, false);
    assert.equal(missingAnswerRes.json.error.code, 'TASK_NOT_FOUND');

    const finishedAnswerRes = await runCli(
      ['task', 'answer', '--id', 'task_seed_24', '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(finishedAnswerRes.exitCode, 8);
    assert.equal(finishedAnswerRes.json.ok, false);
    assert.equal(finishedAnswerRes.json.error.code, 'TASK_ALREADY_FINISHED');

    // Verify legacy seeded tasks.json entries default safely for activatedCommands, swarmState, goalState
    const legacyStatusRes = await runCli(['task', 'status', '--id', 'task_seed_24'], {
      env: cliEnv,
    });
    assert.equal(legacyStatusRes.exitCode, 0);
    assert.deepEqual(legacyStatusRes.json.data.activatedCommands, []);
    assert.equal(legacyStatusRes.json.data.swarmState, null);
    assert.equal(legacyStatusRes.json.data.goalState, null);

    const legacyOutputRes = await runCli(['task', 'output', '--id', 'task_seed_24'], {
      env: cliEnv,
    });
    assert.equal(legacyOutputRes.exitCode, 0);
    assert.deepEqual(legacyOutputRes.json.data.activatedCommands, []);
    assert.equal(legacyOutputRes.json.data.swarmState, null);
    assert.equal(legacyOutputRes.json.data.goalState, null);

    // Verify real host/index.mjs routes task.message with deterministic error codes (7 & 2)
    const missingMsgRes = await runCli(
      ['task', 'message', '--id', 'task_nonexistent_real_host', '--prompt', 'Follow-up hello'],
      { env: cliEnv }
    );
    assert.equal(missingMsgRes.exitCode, 7);
    assert.equal(missingMsgRes.json.ok, false);
    assert.equal(missingMsgRes.json.error.code, 'TASK_NOT_FOUND');

    const unsupportedMsgRes = await runCli(
      ['task', 'message', '--id', 'task_seed_24', '--prompt', '/usage'],
      { env: cliEnv }
    );
    assert.equal(unsupportedMsgRes.exitCode, 2);
    assert.equal(unsupportedMsgRes.json.ok, false);
    assert.equal(unsupportedMsgRes.json.error.code, 'UNSUPPORTED_SLASH_COMMAND');

    // 2. Auth failure checks (wrong caller token + host token swapped as caller)
    const wrongTokRes = await runCli(['status'], {
      env: {
        ...cliEnv,
        CLAWBRIDGE_AGENT_TOKEN: encodeCallerToken({
          callerDeviceId: creds.callerDeviceId,
          callerDeviceToken: crypto.randomBytes(32).toString('hex'),
          appSecret: creds.appSecret,
        }),
      },
    });
    assert.equal(wrongTokRes.exitCode, 3);
    assert.equal(wrongTokRes.json.error.code, 'AUTH_FAILED');

    const swapTokRes = await runCli(['status'], {
      env: { ...cliEnv, CLAWBRIDGE_AGENT_TOKEN: creds.hostToken },
    });
    assert.equal(swapTokRes.exitCode, 3);
    assert.equal(swapTokRes.json.error.code, 'AUTH_FAILED');

    // 3. tasks list (default limit 20, newest first across 25 seeded tasks)
    const tasksDefaultRes = await runCli(['tasks', 'list'], { env: cliEnv });
    assert.equal(tasksDefaultRes.exitCode, 0);
    assert.equal(tasksDefaultRes.json.ok, true);
    assert.equal(tasksDefaultRes.json.data.total, 20);
    assert.equal(tasksDefaultRes.json.data.totalMatched, 25);
    assert.equal(tasksDefaultRes.json.data.limit, 20);
    assert.equal(tasksDefaultRes.json.data.tasks.length, 20);
    assert.equal(tasksDefaultRes.json.data.tasks[0].taskId, 'task_seed_24');
    assert.equal(tasksDefaultRes.json.data.tasks[19].taskId, 'task_seed_05');
    for (const item of tasksDefaultRes.json.data.tasks) {
      assert.equal(item.id, item.taskId);
      assert.ok(item.project);
      assert.ok(item.title);
      assert.ok(item.status);
      assert.ok(item.createdAt);
    }

    // 4. tasks list --project alpha-proj --limit 3 (15 alpha tasks, indices 0..14 -> newest are 14, 13, 12)
    const tasksFilteredRes = await runCli(
      ['tasks', 'list', '--project', 'alpha-proj', '--limit', '3'],
      { env: cliEnv }
    );
    assert.equal(tasksFilteredRes.exitCode, 0);
    assert.equal(tasksFilteredRes.json.data.total, 3);
    assert.equal(tasksFilteredRes.json.data.totalMatched, 15);
    assert.deepEqual(
      tasksFilteredRes.json.data.tasks.map((t) => t.taskId),
      ['task_seed_14', 'task_seed_13', 'task_seed_12']
    );
    assert.ok(tasksFilteredRes.json.data.tasks.every((t) => t.project === 'alpha-proj'));

    // Case-insensitive project filter
    const tasksCiRes = await runCli(['tasks', 'list', '--project', 'ALPHA-PROJ', '--limit', '2'], {
      env: cliEnv,
    });
    assert.equal(tasksCiRes.exitCode, 0);
    assert.equal(tasksCiRes.json.data.total, 2);
    assert.equal(tasksCiRes.json.data.totalMatched, 15);

    // 5. projects purge (empty list via real host)
    const purgeEmptyRes = await runCli(['projects', 'purge'], { env: cliEnv });
    assert.equal(purgeEmptyRes.exitCode, 0);
    assert.equal(purgeEmptyRes.json.data.action, 'list');
    assert.equal(purgeEmptyRes.json.data.total, 0);
    assert.deepEqual(purgeEmptyRes.json.data.entries, []);

    // 6. Real host returns UNKNOWN_COMMAND cleanly for unsupported command
    const unknownResp = await sendRawCallerRequest(relay.url, creds, 'nonexistent.command', {});
    assert.equal(unknownResp.ok, false);
    assert.equal(unknownResp.error?.code, 'UNKNOWN_COMMAND');
  } finally {
    await stopChildProcess(hostProc);
  }

  // 7. After real host stops, CLI reports HOST_OFFLINE (exitCode 5)
  const offlineRes = await runCli(['status'], { env: cliEnv });
  assert.equal(offlineRes.exitCode, 5);
  assert.equal(offlineRes.json.ok, false);
  assert.equal(offlineRes.json.error.code, 'HOST_OFFLINE');

  logPass('Real host/index.mjs verified: hostVersion, auth, tasks.list, projects.purge, UNKNOWN_COMMAND, HOST_OFFLINE');
}

async function testManagersWithMockDriver(relay, cliEnv, tmpRoot) {
  logSection('(e) & (f) Real Host Managers + Audit Logger — tasks.list lazy load & projects.purge');

  // Unit check: createTaskManager.listTasks lazily reads tasks.json even without reconcileOnStartup()
  const lazyDir = path.join(tmpRoot, 'lazy-task-dir');
  fs.mkdirSync(lazyDir, { recursive: true });
  const lazyTasks = buildPrepopulatedTasks(path.join(tmpRoot, 'lazy-ws'));
  fs.writeFileSync(
    path.join(lazyDir, 'tasks.json'),
    JSON.stringify({ version: 1, updatedAt: new Date().toISOString(), tasks: lazyTasks }, null, 2),
    'utf-8'
  );
  const mockDriver = createMockDriver();
  const lazyTm = createTaskManager({
    dataDir: lazyDir,
    driver: mockDriver,
    projectManager: null,
    audit: null,
  });
  const lazyRes = lazyTm.listTasks({ project: 'beta-proj', limit: 2 });
  assert.equal(lazyRes.total, 2);
  assert.equal(lazyRes.totalMatched, 10);
  assert.deepEqual(
    lazyRes.tasks.map((t) => t.taskId),
    ['task_seed_24', 'task_seed_23']
  );
  assert.throws(
    () => lazyTm.listTasks({ limit: 0 }),
    (err) => err instanceof AgentError && err.code === 'INVALID_ARGS'
  );

  // Full CLI <-> Mock Relay <-> Real createProjectManager + createAuditLogger + createTaskManager
  const mgrDataDir = path.join(tmpRoot, 'mgr-data');
  const mgrWorkspaceDir = path.join(tmpRoot, 'mgr-workspace');
  fs.mkdirSync(mgrDataDir, { recursive: true });
  fs.mkdirSync(mgrWorkspaceDir, { recursive: true });

  const audit = createAuditLogger(mgrDataDir);
  let tmRef = null;
  const projectManager = createProjectManager({
    dataDir: mgrDataDir,
    getWorkspaceRootDir: () => mgrWorkspaceDir,
    driver: mockDriver,
    audit,
    getActiveTaskForProjectPath: (p) => (tmRef ? tmRef.getActiveTaskForProjectPath(p) : null),
  });
  const taskManager = createTaskManager({
    dataDir: mgrDataDir,
    driver: mockDriver,
    projectManager,
    audit,
  });
  tmRef = taskManager;

  relay.setBridgeHandler(async (payload, reqId) => {
    const caller = { callerId: payload.callerId || 'selftest-mock-caller', ip: '127.0.0.1' };
    let data;
    switch (payload.command) {
      case 'projects.list':
        data = projectManager.listProjects();
        break;
      case 'projects.create':
        data = await projectManager.createProject(payload.params || {}, caller);
        break;
      case 'projects.delete':
        data = await projectManager.deleteProject(payload.params || {}, caller, reqId);
        break;
      case 'projects.purge':
        data = await projectManager.purgeProjects(payload.params || {}, caller, reqId);
        break;
      case 'tasks.list':
        data = taskManager.listTasks(payload.params || {});
        break;
      default:
        throw new AgentError('UNKNOWN_COMMAND', `不支持的指令: ${payload.command}`);
    }
    return { ok: true, command: payload.command, data };
  });

  try {
    // 0. Workspace jail guards: escape create & outside delete must fail with WORKSPACE_PATH_FORBIDDEN (exitCode 7)
    const escapeCreate = await runCli(
      ['projects', 'create', '--name', 'escape-proj', '--path', '..\\escape-outside'],
      { env: cliEnv }
    );
    assert.equal(escapeCreate.exitCode, 7);
    assert.equal(escapeCreate.json.ok, false);
    assert.equal(escapeCreate.json.error.code, 'WORKSPACE_PATH_FORBIDDEN');

    const outsideProjDir = path.join(tmpRoot, 'sample-outside-project');
    fs.mkdirSync(outsideProjDir, { recursive: true });
    await mockDriver.registerProjectInAntigravity('sample-outside-project', outsideProjDir);
    const escapeDelete = await runCli(
      ['projects', 'delete', '--name', 'sample-outside-project', '--permanent'],
      { env: cliEnv }
    );
    assert.equal(escapeDelete.exitCode, 7);
    assert.equal(escapeDelete.json.ok, false);
    assert.equal(escapeDelete.json.error.code, 'WORKSPACE_PATH_FORBIDDEN');
    assert.equal(fs.existsSync(outsideProjDir), true);

    const p1 = 'purge-proj-one';
    const p2 = 'purge-proj-two';

    const c1 = await runCli(['projects', 'create', '--name', p1], { env: cliEnv });
    const c2 = await runCli(['projects', 'create', '--name', p2], { env: cliEnv });
    assert.equal(c1.exitCode, 0);
    assert.equal(c2.exitCode, 0);
    fs.writeFileSync(path.join(c1.json.data.path, 'artifact1.txt'), 'one', 'utf-8');
    fs.writeFileSync(path.join(c2.json.data.path, 'artifact2.txt'), 'two', 'utf-8');

    // Soft delete both projects into recycle-bin
    const d1 = await runCli(['projects', 'delete', '--name', p1], { env: cliEnv });
    await sleep(25);
    const d2 = await runCli(['projects', 'delete', '--name', p2], { env: cliEnv });
    assert.equal(d1.exitCode, 0);
    assert.equal(d2.exitCode, 0);
    const recycle1 = d1.json.data.recyclePath;
    const recycle2 = d2.json.data.recyclePath;
    assert.equal(fs.existsSync(path.join(recycle1, 'project', 'artifact1.txt')), true);
    assert.equal(fs.existsSync(path.join(recycle2, 'project', 'artifact2.txt')), true);

    // 1. projects purge (list mode) — must NOT write deletions.jsonl entries
    const delLinesBeforeList = fs.readFileSync(audit.deletionsLogPath, 'utf-8').trim().split(/\r?\n/).length;
    const listPurge = await runCli(['projects', 'purge'], { env: cliEnv });
    assert.equal(listPurge.exitCode, 0);
    assert.equal(listPurge.json.data.action, 'list');
    assert.equal(listPurge.json.data.total, 2);
    assert.deepEqual(
      listPurge.json.data.entries.map((e) => e.projectName),
      [p2, p1]
    );
    const delLinesAfterList = fs.readFileSync(audit.deletionsLogPath, 'utf-8').trim().split(/\r?\n/).length;
    assert.equal(delLinesAfterList, delLinesBeforeList, 'projects purge list mode must not log deletions');

    // 2. projects purge --name <p1> removes ONLY p1 and logs permanent deletion
    const purgeOne = await runCli(['projects', 'purge', '--name', p1], { env: cliEnv });
    assert.equal(purgeOne.exitCode, 0);
    assert.equal(purgeOne.json.data.action, 'purge_name');
    assert.equal(purgeOne.json.data.purgedCount, 1);
    assert.equal(fs.existsSync(recycle1), false, 'Purged p1 copy must be removed from disk');
    assert.equal(fs.existsSync(recycle2), true, 'Unpurged p2 copy must remain in recycle-bin');

    // 3. projects purge --name nonexistent -> PROJECT_NOT_FOUND (exitCode 7) + logged in deletions.jsonl
    const purgeMissing = await runCli(['projects', 'purge', '--name', 'nonexistent'], { env: cliEnv });
    assert.equal(purgeMissing.exitCode, 7);
    assert.equal(purgeMissing.json.ok, false);
    assert.equal(purgeMissing.json.error.code, 'PROJECT_NOT_FOUND');

    // 4. projects purge --all removes remaining p2 and empties recycle-bin
    const purgeAll = await runCli(['projects', 'purge', '--all'], { env: cliEnv });
    assert.equal(purgeAll.exitCode, 0);
    assert.equal(purgeAll.json.data.action, 'purge_all');
    assert.equal(purgeAll.json.data.purgedCount, 1);
    assert.equal(fs.existsSync(recycle2), false, 'Purge --all must remove remaining p2 copy');
    assert.deepEqual(fs.readdirSync(projectManager.recycleBinDir), []);

    // 5. projects purge when empty -> 0 entries
    const listAfterAll = await runCli(['projects', 'purge'], { env: cliEnv });
    assert.equal(listAfterAll.exitCode, 0);
    assert.equal(listAfterAll.json.data.total, 0);

    // Verify deletions.jsonl audit records
    const delLogs = fs
      .readFileSync(audit.deletionsLogPath, 'utf-8')
      .trim()
      .split(/\r?\n/)
      .map((line) => JSON.parse(line));

    assert.ok(
      delLogs.some((r) => r.projectName === p1 && r.mode === 'permanent' && r.ok === true),
      'deletions.jsonl must record permanent purge of p1'
    );
    assert.ok(
      delLogs.some((r) => r.projectName === p2 && r.mode === 'permanent' && r.ok === true),
      'deletions.jsonl must record permanent purge of p2'
    );
    assert.ok(
      delLogs.some(
        (r) =>
          r.projectName === 'nonexistent' &&
          r.mode === 'permanent' &&
          r.ok === false &&
          r.errorCode === 'PROJECT_NOT_FOUND'
      ),
      'deletions.jsonl must record failed purge of nonexistent project'
    );
  } finally {
    taskManager.stop();
    relay.clearBridgeHandler();
  }

  logPass('Verified lazy taskManager.listTasks + full projects.purge lifecycle and deletions.jsonl audit');
}

async function waitForCondition(fn, { timeoutMs = 5000, intervalMs = 20, label = 'condition' } = {}) {
  const deadline = Date.now() + timeoutMs;
  let lastErr = null;
  while (Date.now() < deadline) {
    try {
      const val = await fn();
      if (val) return val;
    } catch (err) {
      lastErr = err;
    }
    await sleep(intervalMs);
  }
  throw new Error(
    `Timed out waiting for ${label} within ${timeoutMs}ms` +
      (lastErr ? ` (last error: ${lastErr.message})` : '')
  );
}

function createInteractiveMockDriver() {
  const registeredProjects = new Map();
  const conversations = new Map();
  const submittedInteractions = [];
  let nextConvConfigurator = null;

  return {
    conversations,
    submittedInteractions,
    setNextConversationConfigurator(fn) {
      nextConvConfigurator = fn;
    },
    async getStatus() {
      return {
        running: true,
        pid: 88888,
        httpPort: 18888,
        lsVersion: 'mock-2.38.0',
        loggedIn: true,
        planName: 'MockPro',
        exeInstalled: true,
      };
    },
    async ensureReady() {
      return { ok: true };
    },
    readRegisteredProjectsFromDisk() {
      return [...registeredProjects.values()];
    },
    readWorkspaceConversationStats() {
      return new Map();
    },
    async registerProjectInAntigravity(name, absDir) {
      const projectId = crypto.randomUUID();
      registeredProjects.set(projectId, {
        projectId,
        name,
        path: absDir,
        folderUri: `file://${absDir}`,
      });
      return projectId;
    },
    async unregisterProjectInAntigravity(projectId) {
      if (projectId) registeredProjects.delete(projectId);
    },
    parseConversationTranscript(conversationId) {
      const conv = conversations.get(conversationId);
      if (!conv) {
        return { replyText: '', messages: [], toolActions: [], totalSteps: 0, modelStepCount: 0 };
      }
      return {
        replyText: conv.replyText || '',
        messages: conv.messages || [],
        toolActions: conv.toolActions || [],
        totalSteps: conv.stepCount || 1,
        modelStepCount: conv.replyText ? 1 : 0,
      };
    },
    async startCascadeTask({ prompt }) {
      const conversationId = `mock-ask-conv-${crypto.randomBytes(4).toString('hex')}`;
      const convState = {
        conversationId,
        prompt,
        phase: 'running',
        stepCount: 1,
        pendingQuestion: null,
        replyText: '',
        messages: [],
        toolActions: [],
        autoCompleteAfterAnswer: false,
      };
      if (typeof nextConvConfigurator === 'function') {
        const fn = nextConvConfigurator;
        nextConvConfigurator = null;
        fn(convState);
      }
      conversations.set(conversationId, convState);
      return { conversationId };
    },
    async inspectTaskConversation(conversationId) {
      const conv = conversations.get(conversationId);
      if (!conv) {
        return {
          phase: 'completed_candidate',
          stepCount: 1,
          transcript: { replyText: 'done', messages: [], toolActions: [], totalSteps: 1, modelStepCount: 1 },
          rpcRunState: 'RUN_STATE_IDLE',
          dbStatus: 'CASCADE_RUN_STATUS_IDLE',
        };
      }
      const tr = this.parseConversationTranscript(conversationId);
      if (conv.phase === 'waiting_input' && conv.pendingQuestion) {
        return {
          phase: 'waiting_input',
          pendingQuestion: conv.pendingQuestion,
          stepCount: conv.stepCount,
          transcript: tr,
          rpcRunState: 'RUN_STATE_RUNNING',
          dbStatus: 'CASCADE_RUN_STATUS_RUNNING',
        };
      }
      if (conv.phase === 'completed_candidate') {
        return {
          phase: 'completed_candidate',
          pendingQuestion: null,
          stepCount: conv.stepCount,
          transcript: tr,
          rpcRunState: 'RUN_STATE_IDLE',
          dbStatus: 'CASCADE_RUN_STATUS_IDLE',
        };
      }
      return {
        phase: 'running',
        pendingQuestion: null,
        stepCount: conv.stepCount,
        transcript: tr,
        rpcRunState: 'RUN_STATE_RUNNING',
        dbStatus: 'CASCADE_RUN_STATUS_RUNNING',
      };
    },
    async answerCascadeQuestion({ conversationId, pendingQuestion, answers }) {
      const wirePayload = buildAskQuestionInteractionPayload({
        conversationId,
        pendingQuestion,
        answers,
      });
      submittedInteractions.push({
        conversationId,
        questionId: pendingQuestion.questionId,
        answers,
        wirePayload,
      });
      const conv = conversations.get(conversationId);
      if (conv) {
        conv.pendingQuestion = null;
        conv.stepCount += 1;
        const firstResp = wirePayload.interaction.askQuestion.responses.find((r) => !r.skipped);
        const summaryText = firstResp?.writeInResponse
          ? `Received custom text: ${firstResp.writeInResponse}`
          : `Received option IDs: ${(firstResp?.selectedOptionIds || []).join(',')}`;
        conv.replyText = summaryText;
        conv.messages = [{ role: 'assistant', text: summaryText }];
        conv.phase = conv.autoCompleteAfterAnswer ? 'completed_candidate' : 'running';
      }
      return {
        ok: true,
        conversationId,
        questionId: pendingQuestion.questionId,
        trajectoryId: pendingQuestion.trajectoryId,
        stepIndex: pendingQuestion.stepIndex,
        responses: wirePayload.interaction.askQuestion.responses,
        rpcResponse: {},
      };
    },
    async cancelCascadeTask(conversationId) {
      const conv = conversations.get(conversationId);
      if (conv) {
        conv.pendingQuestion = null;
        conv.phase = 'cancelled';
      }
      return { cancelled: true };
    },
  };
}

async function testAskQuestionAndAutoAnswer(relay, cliEnv, tmpRoot) {
  logSection('(g) Interactive ask_question (`waiting_input`), `task answer`, & Timeout Auto-Answer');

  const askDataDir = path.join(tmpRoot, 'ask-mgr-data');
  const askWorkspaceDir = path.join(tmpRoot, 'ask-mgr-workspace');
  fs.mkdirSync(askDataDir, { recursive: true });
  fs.mkdirSync(askWorkspaceDir, { recursive: true });

  const mockDriver = createInteractiveMockDriver();
  const audit = createAuditLogger(askDataDir);
  let tmRef = null;
  const projectManager = createProjectManager({
    dataDir: askDataDir,
    getWorkspaceRootDir: () => askWorkspaceDir,
    driver: mockDriver,
    audit,
    getActiveTaskForProjectPath: (p) => (tmRef ? tmRef.getActiveTaskForProjectPath(p) : null),
  });
  const taskManager = createTaskManager({
    dataDir: askDataDir,
    driver: mockDriver,
    projectManager,
    audit,
    getAutoAnswerRecommendedMinutes: () => 0,
    pollIntervalMs: 25,
  });
  tmRef = taskManager;

  relay.setBridgeHandler(async (payload, reqId) => {
    const caller = { callerId: payload.callerId || 'selftest-mock-caller', ip: '127.0.0.1' };
    let data;
    switch (payload.command) {
      case 'projects.create':
        data = await projectManager.createProject(payload.params || {}, caller);
        break;
      case 'projects.delete':
        data = await projectManager.deleteProject(payload.params || {}, caller, reqId);
        break;
      case 'task.send':
        data = await taskManager.sendTask(payload.params || {}, caller);
        break;
      case 'tasks.list':
        data = taskManager.listTasks(payload.params || {});
        break;
      case 'task.status':
        data = taskManager.getTaskStatus(payload.params || {});
        break;
      case 'task.output':
        data = taskManager.getTaskOutput(payload.params || {});
        break;
      case 'task.answer':
        data = await taskManager.answerTask(payload.params || {}, caller);
        break;
      case 'task.cancel':
        data = await taskManager.cancelTask(payload.params || {}, caller);
        break;
      default:
        throw new AgentError('UNKNOWN_COMMAND', `不支持的指令: ${payload.command}`);
    }
    return { ok: true, command: payload.command, data };
  });

  try {
    const projName = 'ask-demo-proj';
    const createProjRes = await runCli(['projects', 'create', '--name', projName], { env: cliEnv });
    assert.equal(createProjRes.exitCode, 0);

    // (d-1) Answering nonexistent task -> exitCode 7 (TASK_NOT_FOUND)
    const missingRes = await runCli(
      ['task', 'answer', '--id', 'task_nonexistent_id', '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(missingRes.exitCode, 7);
    assert.equal(missingRes.json.ok, false);
    assert.equal(missingRes.json.error.code, 'TASK_NOT_FOUND');

    // Dispatch Task #1 in initial 'running' phase (not waiting for input yet)
    const send1 = await runCli(
      ['task', 'send', '--project', projName, '--prompt', 'Initialize frontend toolchain'],
      { env: cliEnv }
    );
    assert.equal(send1.exitCode, 0);
    assert.equal(send1.json.data.autoAnswerMinutes, 0);
    const task1Id = send1.json.data.taskId;

    const task1Running = await waitForCondition(
      () => {
        const st = taskManager.getTaskStatus({ id: task1Id });
        return st.status === 'running' && st.conversationId ? st : null;
      },
      { label: 'task1 running with conversationId' }
    );
    const conv1 = mockDriver.conversations.get(task1Running.conversationId);
    assert.ok(conv1);

    // (d-2) Answering running non-waiting task -> exitCode 8 (TASK_NOT_WAITING_INPUT)
    const answerWhileRunningRes = await runCli(
      ['task', 'answer', '--id', task1Id, '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(answerWhileRunningRes.exitCode, 8);
    assert.equal(answerWhileRunningRes.json.ok, false);
    assert.equal(answerWhileRunningRes.json.error.code, 'TASK_NOT_WAITING_INPUT');

    // (a) Transition Task #1 into `waiting_input` and verify BOTH `task status` and `task output`
    conv1.stepCount = 3;
    conv1.replyText = 'Before initializing, please pick a toolchain.';
    conv1.pendingQuestion = normalizePendingAskQuestion({
      conversationId: conv1.conversationId,
      trajectoryId: 'traj-opt-001',
      stepIndex: 2,
      toolCallId: 'call_opt_001',
      rawQuestions: [
        {
          question: 'Which frontend toolchain should we initialize?',
          is_multi_select: false,
          options: [
            { id: '1', text: '(Recommended) Vite + React — Fast HMR bundler' },
            { id: '2', text: 'Next.js — Fullstack SSR framework' },
            { id: '3', text: 'Astro — Islands architecture' },
          ],
        },
      ],
    });
    conv1.phase = 'waiting_input';

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: task1Id }).status === 'waiting_input',
      { label: 'task1 waiting_input' }
    );

    const statusWaiting = await runCli(['task', 'status', '--id', task1Id], { env: cliEnv });
    const outputWaiting = await runCli(['task', 'output', '--id', task1Id], { env: cliEnv });
    assert.equal(statusWaiting.exitCode, 0);
    assert.equal(outputWaiting.exitCode, 0);
    assert.equal(statusWaiting.json.data.status, 'waiting_input');
    assert.equal(outputWaiting.json.data.status, 'waiting_input');
    assert.equal(outputWaiting.json.data.isFinal, false);
    assert.ok(statusWaiting.json.data.waitingInputSince);
    assert.ok(outputWaiting.json.data.waitingInputSince);

    for (const pq of [
      statusWaiting.json.data.pendingQuestion,
      outputWaiting.json.data.pendingQuestion,
    ]) {
      assert.ok(pq, 'pendingQuestion must be present in both task status and task output');
      assert.equal(pq.questionId, 'traj_traj-opt-001_step_2');
      assert.equal(pq.stepIndex, 2);
      assert.equal(pq.allowFreeText, true);
      assert.equal(pq.questions.length, 1);
      const q0 = pq.questions[0];
      assert.equal(q0.question, 'Which frontend toolchain should we initialize?');
      assert.equal(q0.isMultiSelect, false);
      assert.equal(q0.allowFreeText, true);
      assert.equal(q0.recommendedOption, 1);
      assert.equal(q0.options.length, 3);
      assert.deepEqual(
        q0.options.map((o) => ({
          index: o.index,
          id: o.id,
          title: o.title,
          description: o.description,
          isRecommended: o.isRecommended,
        })),
        [
          {
            index: 1,
            id: '1',
            title: 'Vite + React',
            description: 'Fast HMR bundler',
            isRecommended: true,
          },
          {
            index: 2,
            id: '2',
            title: 'Next.js',
            description: 'Fullstack SSR framework',
            isRecommended: false,
          },
          {
            index: 3,
            id: '3',
            title: 'Astro',
            description: 'Islands architecture',
            isRecommended: false,
          },
        ]
      );
    }

    // Out-of-bounds option & multi-select on single-select question -> exitCode 2 (INVALID_ARGS)
    const outOfRangeOpt = await runCli(['task', 'answer', '--id', task1Id, '--option', '9'], {
      env: cliEnv,
    });
    assert.equal(outOfRangeOpt.exitCode, 2);
    assert.equal(outOfRangeOpt.json.error.code, 'INVALID_ARGS');

    const multiOnSingleOpt = await runCli(['task', 'answer', '--id', task1Id, '--option', '1,2'], {
      env: cliEnv,
    });
    assert.equal(multiOnSingleOpt.exitCode, 2);
    assert.equal(multiOnSingleOpt.json.error.code, 'INVALID_ARGS');

    // Deleting project while waiting_input must block with PROJECT_BUSY (exitCode 7)
    const deleteBusyRes = await runCli(['projects', 'delete', '--name', projName], { env: cliEnv });
    assert.equal(deleteBusyRes.exitCode, 7);
    assert.equal(deleteBusyRes.json.error.code, 'PROJECT_BUSY');

    // (b) `task answer --option 1` submits answerCascadeQuestion, resumes to `running`, finishes `completed`
    const answerOpt1Res = await runCli(['task', 'answer', '--id', task1Id, '--option', '1'], {
      env: cliEnv,
    });
    assert.equal(answerOpt1Res.exitCode, 0);
    assert.equal(answerOpt1Res.json.ok, true);
    assert.equal(answerOpt1Res.json.data.taskId, task1Id);
    assert.equal(answerOpt1Res.json.data.previousStatus, 'waiting_input');
    assert.equal(answerOpt1Res.json.data.status, 'running');
    assert.equal(answerOpt1Res.json.data.answered, true);
    assert.equal(answerOpt1Res.json.data.answerRecord.mode, 'option');
    assert.deepEqual(answerOpt1Res.json.data.answerRecord.selectedOptionNumbers, [1]);
    assert.equal(answerOpt1Res.json.data.answerRecord.autoAnswered, false);

    assert.equal(mockDriver.submittedInteractions.length, 1);
    const wire1 = mockDriver.submittedInteractions[0].wirePayload;
    assert.equal(wire1.cascadeId, conv1.conversationId);
    assert.equal(wire1.interaction.trajectoryId, 'traj-opt-001');
    assert.equal(wire1.interaction.stepIndex, 2);
    assert.equal(wire1.interaction.askQuestion.cancelled, false);
    assert.deepEqual(wire1.interaction.askQuestion.responses[0].selectedOptionIds, ['1']);
    assert.equal(wire1.interaction.askQuestion.responses[0].writeInResponse, '');
    assert.equal(wire1.interaction.askQuestion.responses[0].skipped, false);

    // Confirm resumed `running` state clears pendingQuestion
    const statusResumed1 = await runCli(['task', 'status', '--id', task1Id], { env: cliEnv });
    assert.equal(statusResumed1.exitCode, 0);
    assert.equal(statusResumed1.json.data.status, 'running');
    assert.equal(statusResumed1.json.data.pendingQuestion, null);

    // Advance mock conversation to completed
    conv1.phase = 'completed_candidate';
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: task1Id }).status === 'completed',
      { label: 'task1 completed' }
    );

    const outputCompleted1 = await runCli(['task', 'output', '--id', task1Id], { env: cliEnv });
    assert.equal(outputCompleted1.exitCode, 0);
    assert.equal(outputCompleted1.json.data.status, 'completed');
    assert.equal(outputCompleted1.json.data.isFinal, true);
    assert.equal(outputCompleted1.json.data.pendingQuestion, null);
    assert.equal(outputCompleted1.json.data.autoAnswered, false);
    assert.equal(outputCompleted1.json.data.autoAnsweredCount, 0);
    assert.equal(outputCompleted1.json.data.answerHistory.length, 1);
    assert.equal(outputCompleted1.json.data.answerHistory[0].mode, 'option');
    assert.deepEqual(outputCompleted1.json.data.answerHistory[0].selectedOptionNumbers, [1]);
    assert.deepEqual(outputCompleted1.json.data.answerHistory[0].selectedOptionTitles, ['Vite + React']);
    assert.equal(outputCompleted1.json.data.answerHistory[0].autoAnswered, false);
    assert.ok(!Number.isNaN(Date.parse(outputCompleted1.json.data.answerHistory[0].answeredAt)));

    // (d-3) Answering already-completed task -> exitCode 8 (TASK_ALREADY_FINISHED)
    const answerFinishedRes = await runCli(
      ['task', 'answer', '--id', task1Id, '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(answerFinishedRes.exitCode, 8);
    assert.equal(answerFinishedRes.json.ok, false);
    assert.equal(answerFinishedRes.json.error.code, 'TASK_ALREADY_FINISHED');

    // (c) `task answer --text "custom toolchain"` submits `writeInResponse`, resumes to `running`, finishes `completed`
    mockDriver.setNextConversationConfigurator((conv) => {
      conv.stepCount = 2;
      conv.pendingQuestion = normalizePendingAskQuestion({
        conversationId: conv.conversationId,
        trajectoryId: 'traj-text-002',
        stepIndex: 2,
        toolCallId: 'call_text_002',
        rawQuestions: [
          {
            question: 'Which build toolchain do you want?',
            is_multi_select: false,
            options: [
              { id: '1', text: '(Recommended) Standard Webpack' },
              { id: '2', text: 'Rollup' },
            ],
          },
        ],
      });
      conv.phase = 'waiting_input';
    });

    const send2 = await runCli(
      ['task', 'send', '--project', projName, '--prompt', 'Custom build pipeline'],
      { env: cliEnv }
    );
    assert.equal(send2.exitCode, 0);
    const task2Id = send2.json.data.taskId;

    const task2Waiting = await waitForCondition(
      () => {
        const st = taskManager.getTaskStatus({ id: task2Id });
        return st.status === 'waiting_input' ? st : null;
      },
      { label: 'task2 waiting_input' }
    );
    const conv2 = mockDriver.conversations.get(task2Waiting.conversationId);

    const answerTextRes = await runCli(
      ['task', 'answer', '--id', task2Id, '--text', 'custom toolchain'],
      { env: cliEnv }
    );
    assert.equal(answerTextRes.exitCode, 0);
    assert.equal(answerTextRes.json.ok, true);
    assert.equal(answerTextRes.json.data.answered, true);
    assert.equal(answerTextRes.json.data.status, 'running');
    assert.equal(answerTextRes.json.data.answerRecord.mode, 'text');
    assert.equal(answerTextRes.json.data.answerRecord.freeText, 'custom toolchain');

    assert.equal(mockDriver.submittedInteractions.length, 2);
    const wire2 = mockDriver.submittedInteractions[1].wirePayload;
    assert.deepEqual(wire2.interaction.askQuestion.responses[0].selectedOptionIds, []);
    assert.equal(wire2.interaction.askQuestion.responses[0].writeInResponse, 'custom toolchain');
    assert.equal(wire2.interaction.askQuestion.responses[0].skipped, false);

    const statusResumed2 = await runCli(['task', 'status', '--id', task2Id], { env: cliEnv });
    assert.equal(statusResumed2.json.data.status, 'running');
    assert.equal(statusResumed2.json.data.pendingQuestion, null);

    conv2.phase = 'completed_candidate';
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: task2Id }).status === 'completed',
      { label: 'task2 completed' }
    );

    const outputCompleted2 = await runCli(['task', 'output', '--id', task2Id], { env: cliEnv });
    assert.equal(outputCompleted2.exitCode, 0);
    assert.equal(outputCompleted2.json.data.status, 'completed');
    assert.equal(outputCompleted2.json.data.autoAnswered, false);
    assert.equal(outputCompleted2.json.data.answerHistory.length, 1);
    assert.equal(outputCompleted2.json.data.answerHistory[0].mode, 'text');
    assert.equal(outputCompleted2.json.data.answerHistory[0].freeText, 'custom toolchain');
    assert.deepEqual(outputCompleted2.json.data.answerHistory[0].selectedOptionNumbers, []);

    // Multi-select `--option 1,3` + `--input-json` `answers[]` support check
    mockDriver.setNextConversationConfigurator((conv) => {
      conv.stepCount = 2;
      conv.pendingQuestion = normalizePendingAskQuestion({
        conversationId: conv.conversationId,
        trajectoryId: 'traj-multi-003',
        stepIndex: 2,
        toolCallId: 'call_multi_003',
        rawQuestions: [
          {
            question: 'Select target platforms',
            is_multi_select: true,
            options: [
              { id: '1', text: 'Web' },
              { id: '2', text: 'Desktop' },
              { id: '3', text: 'Mobile' },
            ],
          },
          {
            question: 'Optional notes?',
            is_multi_select: false,
            options: [{ id: '1', text: 'None' }],
          },
        ],
      });
      conv.phase = 'waiting_input';
    });

    const send3 = await runCli(
      ['task', 'send', '--project', projName, '--prompt', 'Multi-platform targets'],
      { env: cliEnv }
    );
    const task3Id = send3.json.data.taskId;
    const task3Waiting = await waitForCondition(
      () => {
        const st = taskManager.getTaskStatus({ id: task3Id });
        return st.status === 'waiting_input' ? st : null;
      },
      { label: 'task3 waiting_input' }
    );
    const conv3 = mockDriver.conversations.get(task3Waiting.conversationId);

    const multiOptRes = await runCli(
      ['task', 'answer', '--id', task3Id, '--option', '1,3', '--question', '0'],
      { env: cliEnv }
    );
    assert.equal(multiOptRes.exitCode, 0);
    assert.deepEqual(multiOptRes.json.data.answerRecord.selectedOptionNumbers, [1, 3]);
    const wire3a = mockDriver.submittedInteractions[2].wirePayload;
    assert.deepEqual(wire3a.interaction.askQuestion.responses[0].selectedOptionIds, ['1', '3']);
    assert.equal(wire3a.interaction.askQuestion.responses[1].skipped, true);

    // Second multi-question prompt answered via `--input-json` with `answers[]`
    conv3.autoCompleteAfterAnswer = true;
    conv3.pendingQuestion = normalizePendingAskQuestion({
      conversationId: conv3.conversationId,
      trajectoryId: 'traj-multi-003',
      stepIndex: 5,
      toolCallId: 'call_multi_004',
      rawQuestions: [
        {
          question: 'Choose linters',
          is_multi_select: true,
          options: [
            { id: '1', text: 'ESLint' },
            { id: '2', text: 'Prettier' },
          ],
        },
        {
          question: 'Specify CI runner',
          is_multi_select: false,
          options: [{ id: '1', text: 'GitHub Actions' }],
        },
      ],
    });
    conv3.phase = 'waiting_input';

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: task3Id }).status === 'waiting_input',
      { label: 'task3 second waiting_input' }
    );

    const batchJsonRes = await runCli(
      [
        'task',
        'answer',
        '--input-json',
        JSON.stringify({
          id: task3Id,
          answers: [
            { questionIndex: 0, option: [1, 2] },
            { questionIndex: 1, text: 'self-hosted-runner' },
          ],
        }),
      ],
      { env: cliEnv }
    );
    assert.equal(batchJsonRes.exitCode, 0);
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: task3Id }).status === 'completed',
      { label: 'task3 completed' }
    );
    const out3 = await runCli(['task', 'output', '--id', task3Id], { env: cliEnv });
    assert.equal(out3.json.data.answerHistory.length, 2);

    // (e) Timeout Auto-Answer Policy (`autoAnswerMinutes: 0.001` -> ~60ms) selects `(Recommended)` option!
    mockDriver.setNextConversationConfigurator((conv) => {
      conv.stepCount = 2;
      conv.autoCompleteAfterAnswer = true;
      conv.pendingQuestion = normalizePendingAskQuestion({
        conversationId: conv.conversationId,
        trajectoryId: 'traj-auto-004',
        stepIndex: 2,
        toolCallId: 'call_auto_004',
        rawQuestions: [
          {
            question: 'Select deployment rollout strategy',
            is_multi_select: false,
            options: [
              { id: '1', text: 'Immediate Cutover — 100% traffic switch' },
              { id: '2', text: '(Recommended) Canary Rollout — Gradual 10% traffic shift' },
              { id: '3', text: 'Shadow Mirroring — Read-only replay' },
            ],
          },
        ],
      });
      conv.phase = 'waiting_input';
    });

    const sendAuto = await runCli(
      [
        'task',
        'send',
        '--project',
        projName,
        '--prompt',
        'Unattended overnight deploy',
        '--auto-answer-minutes',
        '0.001',
      ],
      { env: cliEnv }
    );
    assert.equal(sendAuto.exitCode, 0);
    assert.equal(sendAuto.json.data.autoAnswerMinutes, 0.001);
    const autoTaskId = sendAuto.json.data.taskId;

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: autoTaskId }).status === 'completed',
      { timeoutMs: 6000, label: 'autoTaskId auto-answered and completed' }
    );

    const autoStatusRes = await runCli(['task', 'status', '--id', autoTaskId], { env: cliEnv });
    assert.equal(autoStatusRes.exitCode, 0);
    assert.equal(autoStatusRes.json.data.autoAnswered, true);
    assert.equal(autoStatusRes.json.data.autoAnsweredCount, 1);

    const autoOutputRes = await runCli(['task', 'output', '--id', autoTaskId], { env: cliEnv });
    assert.equal(autoOutputRes.exitCode, 0);
    assert.equal(autoOutputRes.json.data.status, 'completed');
    assert.equal(autoOutputRes.json.data.isFinal, true);
    assert.equal(autoOutputRes.json.data.autoAnswered, true);
    assert.equal(autoOutputRes.json.data.autoAnsweredCount, 1);
    assert.equal(autoOutputRes.json.data.answerHistory.length, 1);

    const autoRecord = autoOutputRes.json.data.answerHistory[0];
    assert.equal(autoRecord.autoAnswered, true);
    assert.equal(autoRecord.answeredBy, 'host:auto_timeout_policy');
    assert.equal(autoRecord.selectionRule, 'recommended_option');
    assert.deepEqual(autoRecord.selectedOptionNumbers, [2]);
    assert.deepEqual(autoRecord.selectedOptionIds, ['2']);
    assert.deepEqual(autoRecord.selectedOptionTitles, ['Canary Rollout']);
    assert.equal(autoRecord.configuredAutoAnswerMinutes, 0.001);
    assert.ok(typeof autoRecord.answeredAt === 'string' && !Number.isNaN(Date.parse(autoRecord.answeredAt)));
    assert.ok(autoRecord.waitedMs >= 40, `Expected waitedMs >= 40ms, got ${autoRecord.waitedMs}`);

    // Safety check: when NO option is marked `(Recommended)`, auto-answer does NOT guess; sets explicit warning
    mockDriver.setNextConversationConfigurator((conv) => {
      conv.stepCount = 2;
      conv.pendingQuestion = normalizePendingAskQuestion({
        conversationId: conv.conversationId,
        trajectoryId: 'traj-norec-005',
        stepIndex: 2,
        toolCallId: 'call_norec_005',
        rawQuestions: [
          {
            question: 'Pick database engine (no recommended default)',
            is_multi_select: false,
            options: [
              { id: '1', text: 'PostgreSQL' },
              { id: '2', text: 'MySQL' },
            ],
          },
        ],
      });
      conv.phase = 'waiting_input';
    });

    const sendNoRec = await runCli(
      [
        'task',
        'send',
        '--project',
        projName,
        '--prompt',
        'Database setup without recommended option',
        '--auto-answer-minutes',
        '0.001',
      ],
      { env: cliEnv }
    );
    const noRecTaskId = sendNoRec.json.data.taskId;

    await waitForCondition(
      () =>
        taskManager.getTaskStatus({ id: noRecTaskId }).warning ===
        'AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION',
      { timeoutMs: 4000, label: 'noRecTaskId AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION warning' }
    );
    const noRecStatus = await runCli(['task', 'status', '--id', noRecTaskId], { env: cliEnv });
    assert.equal(noRecStatus.json.data.status, 'waiting_input');
    assert.equal(noRecStatus.json.data.autoAnswered, false);

    // Cancel waiting_input task cleanly and verify answering cancelled task returns 8 (TASK_ALREADY_FINISHED)
    const cancelNoRec = await runCli(['task', 'cancel', '--id', noRecTaskId], { env: cliEnv });
    assert.equal(cancelNoRec.exitCode, 0);
    assert.equal(cancelNoRec.json.data.status, 'cancelled');

    const answerCancelledRes = await runCli(
      ['task', 'answer', '--id', noRecTaskId, '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(answerCancelledRes.exitCode, 8);
    assert.equal(answerCancelledRes.json.error.code, 'TASK_ALREADY_FINISHED');
  } finally {
    taskManager.stop();
    relay.clearBridgeHandler();
  }

  logPass(
    'Verified waiting_input in status/output, --option 1, --text, --option 1,3, answers[], error codes (2/7/8), and timeout auto-answer'
  );
}

async function testOldHostCompatibility(relay, cliEnv) {
  logSection('(d), (e), (f) Backward Compatibility Against Mock Old / Malformed Host');

  // 1. Mock OLD host: omits hostVersion from status and rejects tasks.list / projects.purge with UNKNOWN_COMMAND
  relay.setBridgeHandler(async (payload) => {
    if (payload.command === 'status') {
      return {
        ok: true,
        command: 'status',
        data: {
          hostOnline: true,
          hostname: 'legacy-host',
          antigravity: { running: true, loggedIn: true },
        },
      };
    }
    return {
      ok: false,
      command: payload.command,
      error: {
        code: 'UNKNOWN_COMMAND',
        message: `不支持的指令: ${payload.command}`,
      },
    };
  });

  try {
    const oldStatus = await runCli(['status'], { env: cliEnv });
    assert.equal(oldStatus.exitCode, 0);
    assert.equal(oldStatus.json.ok, true);
    assert.equal(oldStatus.json.data.hostOnline, true);
    assert.equal('hostVersion' in oldStatus.json.data, false);

    const oldTasksList = await runCli(['tasks', 'list'], { env: cliEnv });
    assert.equal(oldTasksList.exitCode, 2);
    assert.equal(oldTasksList.json.ok, false);
    assert.equal(oldTasksList.json.error.code, 'UNKNOWN_COMMAND');
    assert.ok(oldTasksList.json.error.message.includes('tasks.list'));

    const oldProjectsPurge = await runCli(['projects', 'purge'], { env: cliEnv });
    assert.equal(oldProjectsPurge.exitCode, 2);
    assert.equal(oldProjectsPurge.json.ok, false);
    assert.equal(oldProjectsPurge.json.error.code, 'UNKNOWN_COMMAND');
    assert.ok(oldProjectsPurge.json.error.message.includes('projects.purge'));

    const oldTaskAnswer = await runCli(['task', 'answer', '--id', 'task_1', '--option', '1'], {
      env: cliEnv,
    });
    assert.equal(oldTaskAnswer.exitCode, 2);
    assert.equal(oldTaskAnswer.json.ok, false);
    assert.equal(oldTaskAnswer.json.error.code, 'UNKNOWN_COMMAND');
    assert.ok(oldTaskAnswer.json.error.message.includes('task.answer'));

    const oldTaskMessage = await runCli(
      ['task', 'message', '--id', 'task_1', '--prompt', 'follow-up'],
      { env: cliEnv }
    );
    assert.equal(oldTaskMessage.exitCode, 2);
    assert.equal(oldTaskMessage.json.ok, false);
    assert.equal(oldTaskMessage.json.error.code, 'UNKNOWN_COMMAND');
    assert.ok(oldTaskMessage.json.error.message.includes('task.message'));

    // 2. Malformed ok:true responses must fail with PROTOCOL_ERROR (exitCode 4), never fake success
    relay.setBridgeHandler(async (payload) => ({
      ok: true,
      command: payload.command,
      data: { malformed: true },
    }));

    const badTasks = await runCli(['tasks', 'list'], { env: cliEnv });
    assert.equal(badTasks.exitCode, 4);
    assert.equal(badTasks.json.ok, false);
    assert.equal(badTasks.json.error.code, 'PROTOCOL_ERROR');

    const badPurge = await runCli(['projects', 'purge'], { env: cliEnv });
    assert.equal(badPurge.exitCode, 4);
    assert.equal(badPurge.json.ok, false);
    assert.equal(badPurge.json.error.code, 'PROTOCOL_ERROR');

    const badAnswer = await runCli(['task', 'answer', '--id', 'task_1', '--option', '1'], {
      env: cliEnv,
    });
    assert.equal(badAnswer.exitCode, 4);
    assert.equal(badAnswer.json.ok, false);
    assert.equal(badAnswer.json.error.code, 'PROTOCOL_ERROR');

    const badMessage = await runCli(
      ['task', 'message', '--id', 'task_1', '--prompt', 'follow-up'],
      { env: cliEnv }
    );
    assert.equal(badMessage.exitCode, 4);
    assert.equal(badMessage.json.ok, false);
    assert.equal(badMessage.json.error.code, 'PROTOCOL_ERROR');
  } finally {
    relay.clearBridgeHandler();
  }

  logPass('Verified old Host fallback errors (never fake success) and PROTOCOL_ERROR guards');
}

// ─── Suite (h): Native Slash Commands, `$` Skills, `@` Mentions, `task message`, & `/swarm` + `/goal` Guards ─

async function createMockAntigravityHub(agDataDir) {
  const daemonDir = path.join(agDataDir, 'daemon');
  const brainDir = path.join(agDataDir, 'brain');
  const builtinSwarmSkillDir = path.join(agDataDir, 'builtin', 'skills', 'native_swarm');
  const globalFrontendSkillDir = path.join(
    path.dirname(agDataDir),
    'config',
    'skills',
    'frontend-design'
  );
  fs.mkdirSync(daemonDir, { recursive: true });
  fs.mkdirSync(brainDir, { recursive: true });
  fs.mkdirSync(builtinSwarmSkillDir, { recursive: true });
  fs.mkdirSync(globalFrontendSkillDir, { recursive: true });

  const swarmSkillPath = path.join(builtinSwarmSkillDir, 'SKILL.md');
  fs.writeFileSync(swarmSkillPath, '---\nname: swarm\ndescription: Native swarm\n---\n# Swarm\n', 'utf-8');
  const frontendSkillPath = path.join(globalFrontendSkillDir, 'SKILL.md');
  fs.writeFileSync(
    frontendSkillPath,
    '---\nname: frontend-design\ndescription: Frontend craft\n---\n# Frontend Design\n',
    'utf-8'
  );

  const dbPath = path.join(agDataDir, 'conversation_summaries.db');
  const withDb = (fn) => {
    const db = new DatabaseSync(dbPath);
    try {
      return fn(db);
    } finally {
      db.close();
    }
  };

  withDb((db) => {
    db.exec(`
      CREATE TABLE IF NOT EXISTS conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        parent_conversation_id TEXT NOT NULL DEFAULT '',
        workspace_uris TEXT NOT NULL DEFAULT '[]',
        status TEXT NOT NULL DEFAULT 'CASCADE_RUN_STATUS_IDLE',
        not_fully_idle INTEGER NOT NULL DEFAULT 0,
        step_count INTEGER NOT NULL DEFAULT 0,
        killed INTEGER NOT NULL DEFAULT 0,
        last_modified_time TEXT NOT NULL DEFAULT ''
      );
    `);
  });

  function upsertSummaryRow({
    conversationId,
    parentConversationId = '',
    workspaceUris = [],
    status = 'CASCADE_RUN_STATUS_IDLE',
    notFullyIdle = 0,
    stepCount = 0,
    killed = 0,
  }) {
    withDb((db) => {
      db.prepare(
        `INSERT INTO conversation_summaries (
           conversation_id, parent_conversation_id, workspace_uris, status, not_fully_idle, step_count, killed, last_modified_time
         ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(conversation_id) DO UPDATE SET
           parent_conversation_id = excluded.parent_conversation_id,
           workspace_uris = excluded.workspace_uris,
           status = excluded.status,
           not_fully_idle = excluded.not_fully_idle,
           step_count = excluded.step_count,
           killed = excluded.killed,
           last_modified_time = excluded.last_modified_time`
      ).run(
        conversationId,
        parentConversationId,
        JSON.stringify(workspaceUris),
        status,
        notFullyIdle ? 1 : 0,
        stepCount,
        killed ? 1 : 0,
        new Date().toISOString()
      );
    });
  }

  function appendTranscriptStep(conversationId, fullStepObj, { truncateContent = false } = {}) {
    const logDir = path.join(brainDir, conversationId, '.system_generated', 'logs');
    fs.mkdirSync(logDir, { recursive: true });
    const trPath = path.join(logDir, 'transcript.jsonl');
    const trFullPath = path.join(logDir, 'transcript_full.jsonl');

    const compactObj = { ...fullStepObj };
    if (truncateContent && typeof fullStepObj.content === 'string') {
      compactObj.content = fullStepObj.content.slice(0, 48) + '...[truncated]';
      compactObj.truncated_fields = ['content'];
    }

    fs.appendFileSync(trPath, JSON.stringify(compactObj) + '\n', 'utf-8');
    fs.appendFileSync(trFullPath, JSON.stringify(fullStepObj) + '\n', 'utf-8');
  }

  function formatTranscriptUserInputFromItems(items) {
    const reqParts = [];
    const metaLines = [];
    for (const entry of Array.isArray(items) ? items : []) {
      if (typeof entry?.text === 'string') {
        reqParts.push(entry.text);
        continue;
      }
      const scInfo = entry?.item?.slashCommand?.info;
      if (scInfo && scInfo.name) {
        reqParts.push(`/${scInfo.name}`);
        metaLines.push(`/${scInfo.name} is a [Slash Command]: ${scInfo.modelFacingText || ''}`);
        continue;
      }
      const recipe = entry?.item?.recipe;
      if (recipe && recipe.title) {
        reqParts.push(`/${recipe.title}`);
        metaLines.push(`/${recipe.title} is a [Workflow]: ${recipe.systemPrompt || ''}`);
        continue;
      }
      const fileItem = entry?.item?.file;
      if (fileItem) {
        const relVals = Object.values(fileItem.workspaceUrisToRelativePaths || {});
        const label = relVals[0] || fileUriToLocalPath(fileItem.absoluteUri);
        reqParts.push(`@[${label}]`);
        metaLines.push(`@[${label}] is a [File]: ${fileUriToLocalPath(fileItem.absoluteUri)}`);
        continue;
      }
      const dirItem = entry?.item?.directory;
      if (dirItem) {
        const relVals = Object.values(dirItem.workspaceUrisToRelativePaths || {});
        const label = relVals[0] || fileUriToLocalPath(dirItem.absoluteUri);
        reqParts.push(`@[${label}]`);
        metaLines.push(`@[${label}] is a [Directory]: ${fileUriToLocalPath(dirItem.absoluteUri)}`);
      }
    }

    const metaSection =
      metaLines.length > 0
        ? `\n<ADDITIONAL_METADATA>\n${metaLines.join('\n')}\n</ADDITIONAL_METADATA>`
        : '';
    return `<USER_REQUEST>\n${reqParts.join('')}\n</USER_REQUEST>${metaSection}`;
  }

  const csrfToken = `mock-csrf-${crypto.randomBytes(8).toString('hex')}`;
  const projects = new Map();
  const conversations = new Map();
  const recordedGetSlashCalls = [];
  const recordedCreateCalls = [];
  const recordedDeleteCalls = [];
  const recordedSendCalls = [];
  const recordedInteractions = [];
  let nextScenarioHook = null;

  const baseSlashCommands = [
    {
      info: {
        name: 'swarm',
        modelFacingText: `<SKILL>The user requested you read and use the "swarm" skill. The path to the skill file is:\n${swarmSkillPath}</SKILL>`,
        type: 'SLASH_COMMAND_TYPE_SKILL',
        icon: 'hub',
        definitionPath: swarmSkillPath,
      },
    },
    {
      info: {
        name: 'goal',
        modelFacingText:
          'The user has marked this task with /goal, indicating that this task is intended to run for a long time without user input, e.g. overnight. Once complete, include <!-- GOAL_COMPLETE --> in your response.',
        type: 'SLASH_COMMAND_TYPE_SYSTEM',
        icon: 'timer',
      },
    },
    {
      info: {
        name: 'learn',
        modelFacingText: '<LEARN>Persist reusable behaviors.</LEARN>',
        type: 'SLASH_COMMAND_TYPE_SYSTEM',
        icon: 'lightbulb_2',
      },
    },
    {
      info: {
        name: 'plan',
        modelFacingText: '<PLAN>Plan carefully before execution.</PLAN>',
        type: 'SLASH_COMMAND_TYPE_SYSTEM',
        icon: 'ballot',
      },
    },
    {
      info: {
        name: 'compact',
        type: 'SLASH_COMMAND_TYPE_SYSTEM',
        icon: 'collapse_all',
      },
    },
    {
      info: {
        name: 'frontend-design',
        modelFacingText: `<SKILL>The user requested you read and use the "frontend-design" skill. The path to the skill file is:\n${frontendSkillPath}</SKILL>`,
        type: 'SLASH_COMMAND_TYPE_SKILL',
        definitionPath: frontendSkillPath,
      },
    },
  ];

  function discoverWorkspaceSkillsForHub(wsUri) {
    if (!wsUri) return [];
    const wsPath = fileUriToLocalPath(wsUri);
    const skillsDir = path.join(wsPath, '.agents', 'skills');
    if (!fs.existsSync(skillsDir)) return [];
    const found = [];
    for (const ent of fs.readdirSync(skillsDir, { withFileTypes: true })) {
      if (!ent.isDirectory()) continue;
      const md = path.join(skillsDir, ent.name, 'SKILL.md');
      if (!fs.existsSync(md)) continue;
      found.push({
        info: {
          name: ent.name,
          modelFacingText: `<SKILL>The user requested you read and use the "${ent.name}" skill. The path to the skill file is:\n${md}</SKILL>`,
          type: 'SLASH_COMMAND_TYPE_SKILL',
          definitionPath: md,
        },
      });
    }
    return found;
  }

  function discoverWorkspaceWorkflowsForHub(wsUri) {
    if (!wsUri) return [];
    const wsPath = fileUriToLocalPath(wsUri);
    const wfDir = path.join(wsPath, '.agents', 'workflows');
    if (!fs.existsSync(wfDir)) return [];
    const found = [];
    for (const ent of fs.readdirSync(wfDir, { withFileTypes: true })) {
      if (!ent.isFile() || !ent.name.endsWith('.md')) continue;
      const full = path.join(wfDir, ent.name);
      const name = path.basename(ent.name, '.md');
      found.push({
        path: full,
        name,
        description: `Workflow ${name}`,
        content: fs.readFileSync(full, 'utf-8').trim(),
        uri: pathToFileURL(full).href,
      });
    }
    return found;
  }

  const server = http.createServer(async (req, res) => {
    const sendJson = (status, obj) => {
      res.writeHead(status, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(obj));
    };

    if (req.headers['x-antigravity-csrf-token'] !== csrfToken) {
      sendJson(403, { code: 'permission_denied', message: 'CSRF mismatch' });
      return;
    }

    const chunks = [];
    for await (const ch of req) chunks.push(ch);
    const rawBody = Buffer.concat(chunks).toString('utf-8');
    const body = rawBody ? JSON.parse(rawBody) : {};
    const endpoint = String(req.url || '').replace(/^\/+/, '');

    if (endpoint === 'product.v1.ConversationService/ListConversations') {
      sendJson(200, { conversations: [] });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetUserStatus') {
      sendJson(200, {
        userStatus: {
          name: 'Mock Tester',
          email: 'tester@example.com',
          planStatus: { planInfo: { planName: 'MockUltra' } },
        },
      });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/CreateProject') {
      const id = crypto.randomUUID();
      const folderUri = body?.project?.projectResources?.resources?.[0]?.folderUri || '';
      projects.set(id, { id, name: body?.project?.name || 'proj', folderUri });
      sendJson(200, { project: { id, name: body?.project?.name || 'proj' } });
      return;
    }

    if (
      endpoint === 'exa.language_server_pb.LanguageServerService/SetWorkspaceTrust' ||
      endpoint === 'exa.language_server_pb.LanguageServerService/DeleteProject' ||
      endpoint === 'exa.language_server_pb.LanguageServerService/CancelCascadeInvocation' ||
      endpoint === 'exa.language_server_pb.LanguageServerService/ForceStopCascadeTree'
    ) {
      sendJson(200, {});
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetCascadeModelConfigData') {
      sendJson(200, {
        clientModelConfigs: [
          {
            label: 'Gemini 3.1 Pro (High)',
            modelOrAlias: { model: 'MODEL_PLACEHOLDER_M37', alias: 'pro' },
          },
          {
            label: 'Gemini 3 Flash',
            modelOrAlias: { model: 'MODEL_PLACEHOLDER_M26', alias: 'flash' },
          },
        ],
        defaultOverrideModelConfig: {
          modelOrAlias: { model: 'MODEL_PLACEHOLDER_M37' },
        },
      });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetSlashCommands') {
      recordedGetSlashCalls.push(body);
      const modelEnum = body?.cascadeConfig?.plannerConfig?.requestedModel?.model;
      // Enforce real Antigravity Hub v2.38.0 requirement (#257 catch #1): missing model -> HTTP 500!
      if (!modelEnum || !/^MODEL_[A-Z0-9_]+$/.test(String(modelEnum))) {
        sendJson(500, {
          code: 'internal',
          message:
            'failed to resolve cascade config: plan model not specified; you must specify a valid model',
        });
        return;
      }
      const wsUri = body?.workspaceUris?.[0] || '';
      const extraSkills = discoverWorkspaceSkillsForHub(wsUri);
      sendJson(200, { commands: [...baseSlashCommands, ...extraSkills] });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetAllWorkflows') {
      const wsUri = body?.workspaceUris?.[0] || '';
      sendJson(200, { workflows: discoverWorkspaceWorkflowsForHub(wsUri) });
      return;
    }

    if (endpoint === 'product.v1.ConversationService/CreateConversation') {
      recordedCreateCalls.push(body);
      if ('prompt' in body && body.prompt !== undefined) {
        sendJson(400, {
          code: 'invalid_argument',
          message: 'CreateConversation must omit prompt so structured SendUserCascadeMessage is used',
        });
        return;
      }
      const cid = crypto.randomUUID();
      const proj = projects.get(body.projectId);
      const wsUris = proj?.folderUri ? [proj.folderUri] : [];
      const conv = {
        conversationId: cid,
        trajectoryId: `traj-${cid.slice(0, 8)}`,
        projectId: body.projectId || '',
        workspaceUris: wsUris,
        runState: 'RUN_STATE_IDLE',
        stepCount: 0,
        waitingSteps: [],
        trajectorySteps: [],
        onMessage: null,
      };
      if (typeof nextScenarioHook === 'function') {
        const hook = nextScenarioHook;
        nextScenarioHook = null;
        hook(conv);
      }
      conversations.set(cid, conv);
      upsertSummaryRow({
        conversationId: cid,
        workspaceUris: wsUris,
        status: 'CASCADE_RUN_STATUS_IDLE',
        notFullyIdle: 0,
        stepCount: 0,
      });
      sendJson(200, { conversation: { id: cid } });
      return;
    }

    if (endpoint === 'product.v1.ConversationService/DeleteConversation') {
      recordedDeleteCalls.push(body);
      conversations.delete(body.conversationId);
      sendJson(200, {});
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/SendUserCascadeMessage') {
      recordedSendCalls.push(body);
      const cid = body.cascadeId;
      const conv = conversations.get(cid);
      if (!conv) {
        sendJson(404, { code: 'not_found', message: `Unknown cascadeId ${cid}` });
        return;
      }

      const userIdx = conv.stepCount;
      conv.stepCount += 1;
      const userContent = formatTranscriptUserInputFromItems(body.items);
      // Intentionally truncate USER_INPUT in compact transcript.jsonl so full-line hydration is tested!
      appendTranscriptStep(
        cid,
        {
          step_index: userIdx,
          source: 'USER_EXPLICIT',
          type: 'USER_INPUT',
          content: userContent,
          created_at: new Date().toISOString(),
        },
        { truncateContent: true }
      );

      if (typeof conv.onMessage === 'function') {
        await conv.onMessage(conv, body);
      } else {
        // Default scenario: immediate clean single-turn reply
        const replyIdx = conv.stepCount;
        conv.stepCount += 1;
        appendTranscriptStep(cid, {
          step_index: replyIdx,
          source: 'MODEL',
          type: 'PLANNER_RESPONSE',
          content: `Completed turn for cascade ${cid.slice(0, 8)}`,
          tool_calls: [],
          created_at: new Date().toISOString(),
        });
        conv.runState = 'RUN_STATE_IDLE';
        upsertSummaryRow({
          conversationId: cid,
          workspaceUris: conv.workspaceUris,
          status: 'CASCADE_RUN_STATUS_IDLE',
          notFullyIdle: 0,
          stepCount: conv.stepCount,
        });
      }

      sendJson(200, { queued: false });
      return;
    }

    if (endpoint === 'product.v1.ConversationService/GetConversation') {
      const conv = conversations.get(body.conversationId);
      if (!conv) {
        sendJson(404, { code: 'not_found', message: 'Conversation not found' });
        return;
      }
      sendJson(200, { id: conv.conversationId, state: { runState: conv.runState } });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories') {
      const summaries = {};
      for (const [cid, conv] of conversations.entries()) {
        summaries[cid] = {
          trajectoryId: conv.trajectoryId,
          waitingSteps: conv.waitingSteps || [],
        };
      }
      sendJson(200, { trajectorySummaries: summaries });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/GetCascadeTrajectory') {
      const conv = conversations.get(body.cascadeId);
      sendJson(200, {
        trajectory: {
          trajectoryId: conv?.trajectoryId || '',
          steps: conv?.trajectorySteps || [],
        },
      });
      return;
    }

    if (endpoint === 'exa.language_server_pb.LanguageServerService/HandleCascadeUserInteraction') {
      recordedInteractions.push(body);
      const conv = conversations.get(body.cascadeId);
      if (conv) {
        conv.waitingSteps = [];
        const toolIdx = conv.stepCount;
        conv.stepCount += 1;
        appendTranscriptStep(cidOrId(body.cascadeId), {
          step_index: toolIdx,
          source: 'TOOL',
          type: 'TOOL_RESPONSE',
          content: JSON.stringify(body.interaction?.askQuestion?.responses || []),
          created_at: new Date().toISOString(),
        });
        const replyIdx = conv.stepCount;
        conv.stepCount += 1;
        appendTranscriptStep(cidOrId(body.cascadeId), {
          step_index: replyIdx,
          source: 'MODEL',
          type: 'PLANNER_RESPONSE',
          content: 'Ask question answered cleanly; task finished.',
          tool_calls: [],
          created_at: new Date().toISOString(),
        });
        conv.runState = 'RUN_STATE_IDLE';
        upsertSummaryRow({
          conversationId: conv.conversationId,
          workspaceUris: conv.workspaceUris,
          status: 'CASCADE_RUN_STATUS_IDLE',
          notFullyIdle: 0,
          stepCount: conv.stepCount,
        });
      }
      sendJson(200, {});
      return;
    }

    sendJson(404, { code: 'unimplemented', message: `Unhandled mock Hub endpoint: ${endpoint}` });
  });

  function cidOrId(v) {
    return String(v || '').trim();
  }

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });

  const httpPort = server.address().port;
  fs.writeFileSync(
    path.join(daemonDir, 'hub_mock.json'),
    JSON.stringify(
      {
        pid: process.pid,
        httpPort,
        httpsPort: 0,
        lsVersion: '2.38.0-mock',
        csrfToken,
      },
      null,
      2
    ),
    'utf-8'
  );

  return {
    httpPort,
    brainDir,
    conversations,
    recordedGetSlashCalls,
    recordedCreateCalls,
    recordedDeleteCalls,
    recordedSendCalls,
    recordedInteractions,
    upsertSummaryRow,
    appendTranscriptStep,
    setNextScenarioHook(fn) {
      nextScenarioHook = fn;
    },
    async close() {
      await new Promise((resolve) => server.close(() => resolve()));
    },
  };
}

async function testSlashProtocolSwarmGoalAndTaskMessage(relay, cliEnv, tmpRoot) {
  logSection(
    '(h) Native Slash Commands (`/swarm`, `/goal`), `$skill`, `@file`, `task message`, & Idle Guards'
  );

  const hubRootDir = path.join(tmpRoot, 'suite-h-gemini', 'antigravity');
  const hostDataDir = path.join(tmpRoot, 'suite-h-host-data');
  const hostWorkspaceDir = path.join(tmpRoot, 'suite-h-workspaces');
  fs.mkdirSync(hubRootDir, { recursive: true });
  fs.mkdirSync(hostDataDir, { recursive: true });
  fs.mkdirSync(hostWorkspaceDir, { recursive: true });

  const mockHub = await createMockAntigravityHub(hubRootDir);
  const audit = createAuditLogger(hostDataDir);
  const realDriver = createAntigravityDriver({
    dataDir: hostDataDir,
    antigravityDataDir: hubRootDir,
    antigravityExePath: process.execPath,
    guardIdleEscapePolls: 20,
    audit,
  });

  let tmRef = null;
  const projectManager = createProjectManager({
    dataDir: hostDataDir,
    getWorkspaceRootDir: () => hostWorkspaceDir,
    driver: realDriver,
    audit,
    getActiveTaskForProjectPath: (p) => (tmRef ? tmRef.getActiveTaskForProjectPath(p) : null),
  });
  const taskManager = createTaskManager({
    dataDir: hostDataDir,
    driver: realDriver,
    projectManager,
    audit,
    getAutoAnswerRecommendedMinutes: () => 0,
    pollIntervalMs: 25,
  });
  tmRef = taskManager;

  relay.setBridgeHandler(async (payload, reqId) => {
    const caller = { callerId: payload.callerId || 'selftest-suite-h', ip: '127.0.0.1' };
    let data;
    switch (payload.command) {
      case 'status': {
        const ag = await realDriver.getStatus();
        data = { hostOnline: true, hostVersion: PKG.version, antigravity: ag, queue: taskManager.getQueueSummary() };
        break;
      }
      case 'projects.create':
        data = await projectManager.createProject(payload.params || {}, caller);
        break;
      case 'task.send':
        data = await taskManager.sendTask(payload.params || {}, caller);
        break;
      case 'task.message':
        data = await taskManager.sendTaskMessage(payload.params || {}, caller);
        break;
      case 'task.status':
        data = taskManager.getTaskStatus(payload.params || {});
        break;
      case 'task.output':
        data = taskManager.getTaskOutput(payload.params || {});
        break;
      case 'task.answer':
        data = await taskManager.answerTask(payload.params || {}, caller);
        break;
      case 'task.cancel':
        data = await taskManager.cancelTask(payload.params || {}, caller);
        break;
      case 'tasks.list':
        data = taskManager.listTasks(payload.params || {});
        break;
      default:
        throw new AgentError('UNKNOWN_COMMAND', `不支持的指令: ${payload.command}`);
    }
    return { ok: true, command: payload.command, data };
  });

  try {
    const projName = 'slash-proto-proj';
    const createProjRes = await runCli(['projects', 'create', '--name', projName], { env: cliEnv });
    assert.equal(createProjRes.exitCode, 0);
    const projDir = createProjRes.json.data.path;
    const projUri = pathToFileURL(path.resolve(projDir)).href;

    // Seed workspace files, directory, local skill, legacy workflow, and an out-of-workspace file
    fs.writeFileSync(path.join(projDir, 'README.md'), '# Slash Test Project\n', 'utf-8');
    fs.mkdirSync(path.join(projDir, 'docs'), { recursive: true });
    fs.writeFileSync(path.join(projDir, 'docs', 'arch.md'), 'Architecture notes\n', 'utf-8');
    fs.mkdirSync(path.join(projDir, '.agents', 'skills', 'demo-local-skill'), { recursive: true });
    fs.writeFileSync(
      path.join(projDir, '.agents', 'skills', 'demo-local-skill', 'SKILL.md'),
      '---\nname: demo-local-skill\ndescription: Workspace local skill\n---\n# Local Skill\n',
      'utf-8'
    );
    fs.mkdirSync(path.join(projDir, '.agents', 'workflows'), { recursive: true });
    fs.writeFileSync(
      path.join(projDir, '.agents', 'workflows', 'hello-wf.md'),
      '---\ndescription: Demo legacy workflow\n---\nRun workflow steps 1-2-3.\n',
      'utf-8'
    );
    const outsideSecretFile = path.join(hostWorkspaceDir, 'outside-secret.txt');
    fs.writeFileSync(outsideSecretFile, 'TOP_SECRET', 'utf-8');

    // ── (h.1) Strict leading-prefix parsing & deduplication via Mock Hub GetSlashCommands + SendUserCascadeMessage
    const sendCombo1 = await runCli(
      ['task', 'send', '--project', projName, '--prompt', '/swarm /goal Build distributed cache'],
      { env: cliEnv }
    );
    assert.equal(sendCombo1.exitCode, 0);
    assert.deepEqual(sendCombo1.json.data.activatedCommands, ['/swarm', '/goal']);
    assert.equal(sendCombo1.json.data.swarmState, null);
    assert.equal(sendCombo1.json.data.goalState?.active, true);
    assert.equal(sendCombo1.json.data.goalState?.state, 'STATE_ACTIVE');
    const combo1TaskId = sendCombo1.json.data.taskId;

    // Complete /goal cleanly once dispatched by appending GOAL_COMPLETE
    await waitForCondition(() => mockHub.recordedSendCalls.length >= 1, {
      label: 'combo1 SendUserCascadeMessage',
    });
    assert.ok(
      mockHub.recordedGetSlashCalls.length >= 1 &&
        mockHub.recordedGetSlashCalls.every(
          (c) => c?.cascadeConfig?.plannerConfig?.requestedModel?.model === 'MODEL_PLACEHOLDER_M37'
        ),
      'GetSlashCommands must always include requestedModel.model = MODEL_PLACEHOLDER_*'
    );
    assert.equal('prompt' in mockHub.recordedCreateCalls[0], false);
    assert.deepEqual(mockHub.recordedCreateCalls[0].tags, ['clawbridge-agent']);

    const wireCombo1 = mockHub.recordedSendCalls[0];
    assert.equal(wireCombo1.deliveryStrategy, 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION');
    assert.equal(wireCombo1.items.length, 4);
    assert.equal(wireCombo1.items[0]?.item?.slashCommand?.info?.name, 'swarm');
    assert.equal(wireCombo1.items[0]?.item?.slashCommand?.info?.type, 'SLASH_COMMAND_TYPE_SKILL');
    assert.deepEqual(wireCombo1.items[1], { text: ' ' });
    assert.equal(wireCombo1.items[2]?.item?.slashCommand?.info?.name, 'goal');
    assert.equal(wireCombo1.items[2]?.item?.slashCommand?.info?.type, 'SLASH_COMMAND_TYPE_SYSTEM');
    assert.deepEqual(wireCombo1.items[3], { text: ' Build distributed cache' });

    // Emit <!-- GOAL_COMPLETE --> so combo1 finishes cleanly before next single-concurrency task
    const combo1Conv = mockHub.conversations.get(wireCombo1.cascadeId);
    mockHub.appendTranscriptStep(wireCombo1.cascadeId, {
      step_index: combo1Conv.stepCount++,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      content: 'Cache built <!-- GOAL_COMPLETE -->',
      tool_calls: [],
      created_at: new Date().toISOString(),
    });
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: combo1TaskId }).status === 'completed',
      { label: 'combo1 completed' }
    );

    // Deduplication in first-seen order: `/goal /swarm /swarm /goal Ship v2`
    mockHub.setNextScenarioHook((conv) => {
      conv.onMessage = async (c) => {
        mockHub.appendTranscriptStep(c.conversationId, {
          step_index: c.stepCount++,
          source: 'MODEL',
          type: 'PLANNER_RESPONSE',
          content: 'Shipped v2 <!-- GOAL_COMPLETE -->',
          tool_calls: [],
          created_at: new Date().toISOString(),
        });
        c.runState = 'RUN_STATE_IDLE';
      };
    });
    const sendDedup = await runCli(
      [
        'task',
        'send',
        '--project',
        projName,
        '--prompt',
        '/goal   /swarm   /swarm   /goal   Ship v2',
      ],
      { env: cliEnv }
    );
    assert.equal(sendDedup.exitCode, 0);
    assert.deepEqual(sendDedup.json.data.activatedCommands, ['/goal', '/swarm']);
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: sendDedup.json.data.taskId }).status === 'completed',
      { label: 'sendDedup completed' }
    );
    const wireDedup = mockHub.recordedSendCalls[1];
    assert.equal(wireDedup.items.length, 4);
    assert.equal(wireDedup.items[0]?.item?.slashCommand?.info?.name, 'goal');
    assert.deepEqual(wireDedup.items[1], { text: ' ' });
    assert.equal(wireDedup.items[2]?.item?.slashCommand?.info?.name, 'swarm');
    assert.deepEqual(wireDedup.items[3], { text: ' Ship v2' });

    // ── (h.2) Mid-sentence `/swarm` and `/goal` (+ headings/quotes/code/unknown paths) -> plain `{ text }` ONLY
    for (const nonLeadingPrompt of [
      'In docs, explain /swarm and /goal',
      '# /swarm heading in markdown',
      '> /goal quoted instruction',
      '`/swarm` inline code discussion',
      '/etc/hosts should be checked for /swarm entries',
    ]) {
      const unitParsed = buildStructuredCascadeItems({
        promptText: nonLeadingPrompt,
        workspacePath: projDir,
        antigravityDataDir: hubRootDir,
      });
      assert.deepEqual(unitParsed.activatedCommands, []);
      assert.deepEqual(unitParsed.items, [{ text: nonLeadingPrompt }]);
    }

    const prevSendCount = mockHub.recordedSendCalls.length;
    const sendMidSentence = await runCli(
      ['task', 'send', '--project', projName, '--prompt', 'In docs, explain /swarm and /goal'],
      { env: cliEnv }
    );
    assert.equal(sendMidSentence.exitCode, 0);
    assert.deepEqual(sendMidSentence.json.data.activatedCommands, []);
    assert.equal(sendMidSentence.json.data.swarmState, null);
    assert.equal(sendMidSentence.json.data.goalState, null);

    await waitForCondition(
      () =>
        taskManager.getTaskStatus({ id: sendMidSentence.json.data.taskId }).status === 'completed',
      { label: 'sendMidSentence completed' }
    );
    const wireMid = mockHub.recordedSendCalls[prevSendCount];
    assert.deepEqual(wireMid.items, [{ text: 'In docs, explain /swarm and /goal' }]);

    const midStatus = await runCli(
      ['task', 'status', '--id', sendMidSentence.json.data.taskId],
      { env: cliEnv }
    );
    const midOutput = await runCli(
      ['task', 'output', '--id', sendMidSentence.json.data.taskId],
      { env: cliEnv }
    );
    assert.deepEqual(midStatus.json.data.activatedCommands, []);
    assert.equal(midStatus.json.data.swarmState, null);
    assert.equal(midStatus.json.data.goalState, null);
    assert.deepEqual(midOutput.json.data.activatedCommands, []);
    assert.equal(midOutput.json.data.swarmState, null);
    assert.equal(midOutput.json.data.goalState, null);

    // ── (h.3) Leading unsupported Desktop-UI / TUI-only commands fail with UNSUPPORTED_SLASH_COMMAND (exit 2)
    const unsupportedCommands = Object.keys(UNSUPPORTED_UI_ONLY_SLASH_COMMANDS);
    assert.deepEqual(
      unsupportedCommands.sort(),
      ['btw', 'feedback', 'help', 'mcp', 'skills', 'usage']
    );
    const createCountBeforeUnsupported = mockHub.recordedCreateCalls.length;

    for (const badCmd of ['usage', 'mcp', 'skills', 'feedback', 'btw', 'help']) {
      assert.throws(
        () => validateLeadingSlashCommands(`/${badCmd} extra`),
        (err) => err instanceof AgentError && err.code === 'UNSUPPORTED_SLASH_COMMAND'
      );

      const badSendRes = await runCli(
        ['task', 'send', '--project', projName, '--prompt', `/${badCmd}`],
        { env: cliEnv }
      );
      assert.equal(badSendRes.exitCode, 2, `Expected exit 2 for /${badCmd}`);
      assert.equal(badSendRes.json.ok, false);
      assert.equal(badSendRes.json.error?.code, 'UNSUPPORTED_SLASH_COMMAND');

      const badMsgRes = await runCli(
        [
          'task',
          'message',
          '--id',
          sendMidSentence.json.data.taskId,
          '--prompt',
          `/swarm /${badCmd}`,
        ],
        { env: cliEnv }
      );
      assert.equal(badMsgRes.exitCode, 2, `Expected exit 2 for /swarm /${badCmd}`);
      assert.equal(badMsgRes.json.ok, false);
      assert.equal(badMsgRes.json.error?.code, 'UNSUPPORTED_SLASH_COMMAND');
    }
    assert.equal(
      mockHub.recordedCreateCalls.length,
      createCountBeforeUnsupported,
      'Unsupported UI-only slash commands must NEVER create orphan conversations on Hub'
    );

    // ── (h.4) `$skill`, workspace local skill, legacy workflow, and `@file` / `@directory` mentions
    const sendSkillAndFileCount = mockHub.recordedSendCalls.length;
    const sendSkillFile = await runCli(
      [
        'task',
        'send',
        '--project',
        projName,
        '--prompt',
        '$frontend-design $demo-local-skill Review @README.md and @docs (keep `@README.md`, dev@example.com, @coordinator, and @../outside-secret.txt as text)',
      ],
      { env: cliEnv }
    );
    assert.equal(sendSkillFile.exitCode, 0);
    assert.deepEqual(sendSkillFile.json.data.activatedCommands, [
      '$frontend-design',
      '$demo-local-skill',
    ]);
    await waitForCondition(
      () =>
        taskManager.getTaskStatus({ id: sendSkillFile.json.data.taskId }).status === 'completed',
      { label: 'sendSkillFile completed' }
    );

    const wireSkillFile = mockHub.recordedSendCalls[sendSkillAndFileCount];
    const slashSkillNames = wireSkillFile.items
      .filter((it) => it?.item?.slashCommand)
      .map((it) => ({
        name: it.item.slashCommand.info.name,
        type: it.item.slashCommand.info.type,
      }));
    assert.deepEqual(slashSkillNames, [
      { name: 'frontend-design', type: 'SLASH_COMMAND_TYPE_SKILL' },
      { name: 'demo-local-skill', type: 'SLASH_COMMAND_TYPE_SKILL' },
    ]);

    const fileScopeItems = wireSkillFile.items.filter((it) => it?.item?.file);
    assert.equal(fileScopeItems.length, 1);
    assert.equal(
      fileScopeItems[0].item.file.absoluteUri,
      pathToFileURL(path.join(projDir, 'README.md')).href
    );
    assert.deepEqual(fileScopeItems[0].item.file.workspaceUrisToRelativePaths, {
      [projUri]: 'README.md',
    });

    const dirScopeItems = wireSkillFile.items.filter((it) => it?.item?.directory);
    assert.equal(dirScopeItems.length, 1);
    assert.equal(
      dirScopeItems[0].item.directory.absoluteUri,
      pathToFileURL(path.join(projDir, 'docs')).href
    );
    assert.deepEqual(dirScopeItems[0].item.directory.workspaceUrisToRelativePaths, {
      [projUri]: 'docs',
    });

    const joinedPlainSegments = wireSkillFile.items
      .filter((it) => typeof it?.text === 'string')
      .map((it) => it.text)
      .join('');
    assert.ok(joinedPlainSegments.includes('`@README.md`'));
    assert.ok(joinedPlainSegments.includes('dev@example.com'));
    assert.ok(joinedPlainSegments.includes('@coordinator'));
    assert.ok(joinedPlainSegments.includes('@../outside-secret.txt'));

    // Also verify legacy `.agents/workflows/hello-wf.md` emits `item.recipe`
    const wfSendIdx = mockHub.recordedSendCalls.length;
    const sendWf = await runCli(
      ['task', 'send', '--project', projName, '--prompt', '/hello-wf Execute legacy workflow'],
      { env: cliEnv }
    );
    assert.equal(sendWf.exitCode, 0);
    assert.deepEqual(sendWf.json.data.activatedCommands, ['/hello-wf']);
    await waitForCondition(
      () => taskManager.getTaskStatus({ id: sendWf.json.data.taskId }).status === 'completed',
      { label: 'sendWf completed' }
    );
    const wireWf = mockHub.recordedSendCalls[wfSendIdx];
    assert.equal(wireWf.items[0]?.item?.recipe?.title, 'hello-wf');
    assert.ok(wireWf.items[0]?.item?.recipe?.systemPrompt.includes('Run workflow steps 1-2-3.'));

    // ── (h.5a) `/swarm` Turn-1 premature-idle guard + `monitor` daemon exclusion
    let swarmConvRef = null;
    const worker1Cid = crypto.randomUUID();
    const monitorCid = crypto.randomUUID();

    mockHub.setNextScenarioHook((conv) => {
      swarmConvRef = conv;
      conv.onMessage = async (c) => {
        // Coordinator emits Turn-1 text with NO tool_calls and parks RUN_STATE_IDLE while worker-1 starts
        mockHub.appendTranscriptStep(c.conversationId, {
          step_index: c.stepCount++,
          source: 'MODEL',
          type: 'PLANNER_RESPONSE',
          content: 'Spawned worker-1 and monitor; waiting on swarm board.',
          tool_calls: [],
          created_at: new Date().toISOString(),
        });
        c.runState = 'RUN_STATE_IDLE';
        mockHub.upsertSummaryRow({
          conversationId: c.conversationId,
          workspaceUris: c.workspaceUris,
          status: 'CASCADE_RUN_STATUS_IDLE',
          notFullyIdle: 0,
          stepCount: c.stepCount,
        });

        // Create native `.system_generated/swarm/` artifacts with active `worker-1` (0 steps) + daemon `monitor`
        const swarmDir = path.join(
          mockHub.brainDir,
          c.conversationId,
          '.system_generated',
          'swarm'
        );
        fs.mkdirSync(swarmDir, { recursive: true });
        fs.writeFileSync(
          path.join(swarmDir, 'swarm.json'),
          JSON.stringify({
            version: 1,
            backend: 'local',
            swarm_id: c.conversationId,
            created_at: new Date().toISOString(),
          }),
          'utf-8'
        );
        fs.writeFileSync(
          path.join(swarmDir, 'members.json'),
          JSON.stringify({
            title: 'Mock Feature Swarm',
            members: {
              coordinator: {
                conversation_id: c.conversationId,
                role: 'coordinator',
                phase: 'WAITING',
                last_read_seq: 2,
                last_nudged_seq: 2,
              },
              'worker-1': {
                conversation_id: worker1Cid,
                role: 'worker',
                phase: 'RUNNING',
                last_read_seq: 0,
                last_nudged_seq: 1,
              },
              monitor: {
                conversation_id: monitorCid,
                role: 'worker (monitor)',
                phase: 'RUNNING',
                last_read_seq: 2,
                last_nudged_seq: 2,
              },
            },
          }),
          'utf-8'
        );
        fs.writeFileSync(
          path.join(swarmDir, 'board.jsonl'),
          [
            JSON.stringify({ seq: 1, agent: 'coordinator', text: '@worker-1 Implement module A' }),
            JSON.stringify({ seq: 2, agent: 'coordinator', text: '@monitor Watch swarm health' }),
          ].join('\n') + '\n',
          'utf-8'
        );

        // Both worker-1 and monitor exist in SQLite; monitor stays RUNNING even later!
        mockHub.upsertSummaryRow({
          conversationId: worker1Cid,
          parentConversationId: c.conversationId,
          status: 'CASCADE_RUN_STATUS_IDLE',
          notFullyIdle: 0,
          stepCount: 0,
          killed: 0,
        });
        mockHub.upsertSummaryRow({
          conversationId: monitorCid,
          parentConversationId: c.conversationId,
          status: 'CASCADE_RUN_STATUS_RUNNING',
          notFullyIdle: 1,
          stepCount: 3,
          killed: 0,
        });
      };
    });

    const sendSwarm = await runCli(
      ['task', 'send', '--project', projName, '--prompt', '/swarm Build module A with workers'],
      { env: cliEnv }
    );
    assert.equal(sendSwarm.exitCode, 0);
    const swarmTaskId = sendSwarm.json.data.taskId;

    await waitForCondition(() => Boolean(swarmConvRef && swarmConvRef.stepCount >= 2), {
      label: 'swarm Turn-1 parked',
    });
    // Wait > 5 poll ticks (5 * 25ms = 125ms+); without Turn-1 swarm guard, 2 ticks (50ms) would prematurely complete!
    await sleep(140);

    const swarmMidStatus = await runCli(['task', 'status', '--id', swarmTaskId], { env: cliEnv });
    assert.equal(
      swarmMidStatus.json.data.status,
      'running',
      'Turn-1 parked /swarm coordinator must stay running while worker-1 is active'
    );
    assert.equal(swarmMidStatus.json.data.swarmState?.active, true);
    assert.equal(swarmMidStatus.json.data.swarmState?.isBusy, true);
    assert.equal(swarmMidStatus.json.data.swarmState?.activeWorkerCount, 1);

    // Now finish `worker-1` (`phase: "KILLED"`, `killed: 1`) + post `[done]`, while `monitor` STAYS ALIVE & RUNNING!
    const swarmDir = path.join(
      mockHub.brainDir,
      swarmConvRef.conversationId,
      '.system_generated',
      'swarm'
    );
    fs.writeFileSync(
      path.join(swarmDir, 'members.json'),
      JSON.stringify({
        title: 'Mock Feature Swarm',
        members: {
          coordinator: {
            conversation_id: swarmConvRef.conversationId,
            role: 'coordinator',
            phase: 'WAITING',
            last_read_seq: 4,
            last_nudged_seq: 4,
          },
          'worker-1': {
            conversation_id: worker1Cid,
            role: 'worker',
            phase: 'KILLED',
            killed: true,
            last_read_seq: 3,
            last_nudged_seq: 1,
          },
          monitor: {
            conversation_id: monitorCid,
            role: 'worker (monitor)',
            phase: 'RUNNING',
            last_read_seq: 4,
            last_nudged_seq: 4,
          },
        },
      }),
      'utf-8'
    );
    fs.appendFileSync(
      path.join(swarmDir, 'board.jsonl'),
      [
        JSON.stringify({ seq: 3, agent: 'worker-1', text: '@coordinator [done] Module A ready' }),
        JSON.stringify({ seq: 4, agent: 'coordinator', text: '@all [done] Integrated Module A' }),
      ].join('\n') + '\n',
      'utf-8'
    );
    mockHub.upsertSummaryRow({
      conversationId: worker1Cid,
      parentConversationId: swarmConvRef.conversationId,
      status: 'CASCADE_RUN_STATUS_IDLE',
      notFullyIdle: 0,
      stepCount: 8,
      killed: 1,
    });
    mockHub.appendTranscriptStep(swarmConvRef.conversationId, {
      step_index: swarmConvRef.stepCount++,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      content: 'Swarm finished integrating Module A.',
      tool_calls: [],
      created_at: new Date().toISOString(),
    });

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: swarmTaskId }).status === 'completed',
      { timeoutMs: 4000, label: 'swarm completed despite alive monitor daemon' }
    );
    const swarmFinalOut = await runCli(['task', 'output', '--id', swarmTaskId], { env: cliEnv });
    assert.equal(swarmFinalOut.exitCode, 0);
    assert.equal(swarmFinalOut.json.data.status, 'completed');
    assert.deepEqual(swarmFinalOut.json.data.activatedCommands, ['/swarm']);
    assert.equal(swarmFinalOut.json.data.swarmState?.hasDonePost, true);
    assert.equal(swarmFinalOut.json.data.swarmState?.activeWorkerCount, 0);
    assert.equal(
      inspectSwarmArtifacts(swarmConvRef.conversationId, { antigravityDataDir: hubRootDir })?.isBusy,
      false
    );

    // ── (h.5b) `/goal` `goal_stop` hook continuation guard
    let goalConvRef = null;
    mockHub.setNextScenarioHook((conv) => {
      goalConvRef = conv;
      conv.onMessage = async (c) => {
        // Turn 1 emits partial response omitting <!-- GOAL_COMPLETE --> + Stop hook SYSTEM_MESSAGE while root goes IDLE
        mockHub.appendTranscriptStep(c.conversationId, {
          step_index: c.stepCount++,
          source: 'MODEL',
          type: 'PLANNER_RESPONSE',
          content: 'PHASE_1_PARTIAL_PROGRESS',
          tool_calls: [],
          created_at: new Date().toISOString(),
        });
        mockHub.appendTranscriptStep(c.conversationId, {
          step_index: c.stepCount++,
          source: 'SYSTEM',
          type: 'SYSTEM_MESSAGE',
          content:
            "Stop hook blocked termination: You are still working toward the user's goal. Do not stop until the task is fully complete.\n\nTime spent so far: 4s\nContinuation: #1",
          created_at: new Date().toISOString(),
        });
        c.runState = 'RUN_STATE_IDLE';
        mockHub.upsertSummaryRow({
          conversationId: c.conversationId,
          workspaceUris: c.workspaceUris,
          status: 'CASCADE_RUN_STATUS_IDLE',
          notFullyIdle: 0,
          stepCount: c.stepCount,
        });
      };
    });

    const sendGoal = await runCli(
      ['task', 'send', '--project', projName, '--prompt', '/goal Complete two-phase audit'],
      { env: cliEnv }
    );
    assert.equal(sendGoal.exitCode, 0);
    const goalTaskId = sendGoal.json.data.taskId;

    await waitForCondition(() => Boolean(goalConvRef && goalConvRef.stepCount >= 3), {
      label: 'goal Turn-1 stop hook injected',
    });
    await sleep(140);

    const goalMidStatus = await runCli(['task', 'status', '--id', goalTaskId], { env: cliEnv });
    assert.equal(
      goalMidStatus.json.data.status,
      'running',
      '/goal must NOT prematurely complete before <!-- GOAL_COMPLETE -->'
    );
    assert.equal(goalMidStatus.json.data.goalState?.active, true);
    assert.equal(goalMidStatus.json.data.goalState?.state, 'STATE_ACTIVE');
    assert.equal(goalMidStatus.json.data.goalState?.continuationCount, 1);

    // Emit Turn-2 final response with <!-- GOAL_COMPLETE -->
    mockHub.appendTranscriptStep(goalConvRef.conversationId, {
      step_index: goalConvRef.stepCount++,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      content: 'PHASE_2_AUDIT_DONE <!-- GOAL_COMPLETE -->',
      tool_calls: [],
      created_at: new Date().toISOString(),
    });

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: goalTaskId }).status === 'completed',
      { timeoutMs: 4000, label: 'goal completed after GOAL_COMPLETE' }
    );
    const goalFinalOut = await runCli(['task', 'output', '--id', goalTaskId], { env: cliEnv });
    assert.equal(goalFinalOut.exitCode, 0);
    assert.equal(goalFinalOut.json.data.status, 'completed');
    assert.deepEqual(goalFinalOut.json.data.activatedCommands, ['/goal']);
    assert.equal(goalFinalOut.json.data.goalState?.active, false);
    assert.equal(goalFinalOut.json.data.goalState?.completed, true);
    assert.equal(goalFinalOut.json.data.goalState?.state, 'STATE_COMPLETED');
    assert.equal(goalFinalOut.json.data.goalState?.marker, 'GOAL_COMPLETE');
    assert.equal(goalFinalOut.json.data.goalState?.continuationCount, 1);

    // ── (h.5c) `task message` follow-up (re-activating `completed`, mid-run `running`, `PROJECT_BUSY`, and `TASK_WAITING_INPUT` exit 8 + `task answer` zero-regression)
    goalConvRef.onMessage = async (c) => {
      fs.writeFileSync(path.join(projDir, 'followup-note.txt'), 'created on turn 2\n', 'utf-8');
      mockHub.appendTranscriptStep(c.conversationId, {
        step_index: c.stepCount++,
        source: 'MODEL',
        type: 'PLANNER_RESPONSE',
        content: 'Follow-up /learn lesson recorded from README.md!',
        tool_calls: [],
        created_at: new Date().toISOString(),
      });
      c.runState = 'RUN_STATE_IDLE';
      mockHub.upsertSummaryRow({
        conversationId: c.conversationId,
        workspaceUris: c.workspaceUris,
        status: 'CASCADE_RUN_STATUS_IDLE',
        notFullyIdle: 0,
        stepCount: c.stepCount,
      });
    };

    const followUpIdx = mockHub.recordedSendCalls.length;
    const msgReactivateRes = await runCli(
      [
        'task',
        'message',
        '--id',
        goalTaskId,
        '--prompt',
        '/learn Record key lessons from @README.md',
        '--model',
        'flash',
      ],
      { env: cliEnv }
    );
    assert.equal(msgReactivateRes.exitCode, 0);
    assert.equal(msgReactivateRes.json.ok, true);
    assert.equal(msgReactivateRes.json.data.taskId, goalTaskId);
    assert.equal(msgReactivateRes.json.data.conversationId, goalConvRef.conversationId);
    assert.equal(msgReactivateRes.json.data.previousStatus, 'completed');
    assert.equal(msgReactivateRes.json.data.status, 'running');
    assert.equal(msgReactivateRes.json.data.delivered, true);
    assert.deepEqual(msgReactivateRes.json.data.activatedCommands, ['/goal', '/learn']);
    assert.deepEqual(msgReactivateRes.json.data.attachedPaths, ['README.md']);

    const wireFollowUp = mockHub.recordedSendCalls[followUpIdx];
    assert.equal(wireFollowUp.cascadeId, goalConvRef.conversationId);
    assert.equal(wireFollowUp.deliveryStrategy, 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION');
    assert.equal(wireFollowUp.items[0]?.item?.slashCommand?.info?.name, 'learn');
    assert.equal(
      wireFollowUp.cascadeConfig?.plannerConfig?.requestedModel?.model,
      'MODEL_PLACEHOLDER_M26'
    );

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: goalTaskId }).status === 'completed',
      { timeoutMs: 4000, label: 'goalTaskId re-completed after task message follow-up' }
    );
    const reactivatedOut = await runCli(['task', 'output', '--id', goalTaskId], { env: cliEnv });
    assert.equal(reactivatedOut.exitCode, 0);
    assert.equal(reactivatedOut.json.data.status, 'completed');
    assert.deepEqual(reactivatedOut.json.data.activatedCommands, ['/goal', '/learn']);
    assert.ok(reactivatedOut.json.data.replyText.includes('Follow-up /learn lesson recorded'));
    assert.ok(
      reactivatedOut.json.data.filesChanged.some((f) => f.path === 'followup-note.txt'),
      'Re-activated task output must track newly changed workspace files'
    );

    // Mid-run `task message` + `PROJECT_BUSY` on another task + `TASK_WAITING_INPUT` (exit 8) + `ask_question` zero-regression
    let interactiveConvRef = null;
    mockHub.setNextScenarioHook((conv) => {
      interactiveConvRef = conv;
      conv.onMessage = async (c) => {
        // Stay actively running until explicitly transitioned
        c.runState = 'RUN_STATE_RUNNING';
        mockHub.upsertSummaryRow({
          conversationId: c.conversationId,
          workspaceUris: c.workspaceUris,
          status: 'CASCADE_RUN_STATUS_RUNNING',
          notFullyIdle: 1,
          stepCount: c.stepCount,
        });
      };
    });

    const sendRunning = await runCli(
      ['task', 'send', '--project', projName, '--prompt', '/plan Interactive architecture check'],
      { env: cliEnv }
    );
    assert.equal(sendRunning.exitCode, 0);
    const interactiveTaskId = sendRunning.json.data.taskId;

    await waitForCondition(
      () => {
        const st = taskManager.getTaskStatus({ id: interactiveTaskId });
        return st.status === 'running' && st.conversationId ? st : null;
      },
      { label: 'interactiveTaskId running' }
    );

    // Sending `task message` to a DIFFERENT completed task while `interactiveTaskId` owns single-concurrency slot -> PROJECT_BUSY (exit 7)
    const busyMsgRes = await runCli(
      ['task', 'message', '--id', goalTaskId, '--prompt', 'Should fail with PROJECT_BUSY'],
      { env: cliEnv }
    );
    assert.equal(busyMsgRes.exitCode, 7);
    assert.equal(busyMsgRes.json.ok, false);
    assert.equal(busyMsgRes.json.error?.code, 'PROJECT_BUSY');

    // Sending `task message` to the CURRENTLY running `interactiveTaskId` -> succeeds via NEXT_INVOCATION!
    const midRunMsgRes = await runCli(
      ['task', 'message', '--id', interactiveTaskId, '--prompt', 'Also include caching diagram'],
      { env: cliEnv }
    );
    assert.equal(midRunMsgRes.exitCode, 0);
    assert.equal(midRunMsgRes.json.data.previousStatus, 'running');
    assert.equal(midRunMsgRes.json.data.status, 'running');
    assert.deepEqual(midRunMsgRes.json.data.activatedCommands, ['/plan']);

    // Transition `interactiveTaskId` into `waiting_input` (`ask_question`)
    const askStepIdx = interactiveConvRef.stepCount++;
    mockHub.appendTranscriptStep(interactiveConvRef.conversationId, {
      step_index: askStepIdx,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      content: 'Which cache eviction policy should we adopt?',
      tool_calls: [
        {
          id: 'call_suite_h_ask',
          name: 'ask_question',
          args: {
            questions: [
              {
                question: 'Pick cache eviction policy',
                is_multi_select: false,
                options: [
                  { id: '1', text: '(Recommended) W-TinyLFU — High hit ratio' },
                  { id: '2', text: 'Simple LRU' },
                ],
              },
            ],
          },
        },
      ],
      created_at: new Date().toISOString(),
    });
    interactiveConvRef.waitingSteps = [
      {
        stepIndex: askStepIdx + 1,
        step: {
          status: 'CORTEX_STEP_STATUS_WAITING',
          metadata: { toolCall: { id: 'call_suite_h_ask', name: 'ask_question' } },
          requestedInteraction: {
            askQuestion: {
              questions: [
                {
                  question: 'Pick cache eviction policy',
                  isMultiSelect: false,
                  options: [
                    { id: '1', text: '(Recommended) W-TinyLFU — High hit ratio' },
                    { id: '2', text: 'Simple LRU' },
                  ],
                },
              ],
            },
          },
        },
      },
    ];

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: interactiveTaskId }).status === 'waiting_input',
      { label: 'interactiveTaskId waiting_input' }
    );

    // Calling `task message` while `waiting_input` MUST fail with TASK_WAITING_INPUT (exit 8) directing caller to `task answer`!
    const msgWhileWaitingRes = await runCli(
      ['task', 'message', '--id', interactiveTaskId, '--prompt', 'Use W-TinyLFU please'],
      { env: cliEnv }
    );
    assert.equal(msgWhileWaitingRes.exitCode, 8);
    assert.equal(msgWhileWaitingRes.json.ok, false);
    assert.equal(msgWhileWaitingRes.json.error?.code, 'TASK_WAITING_INPUT');
    assert.ok(msgWhileWaitingRes.json.error?.message.includes('task answer'));

    // `task answer --option 1` resolves `waiting_input` cleanly with zero regression!
    const answerInteractiveRes = await runCli(
      ['task', 'answer', '--id', interactiveTaskId, '--option', '1'],
      { env: cliEnv }
    );
    assert.equal(answerInteractiveRes.exitCode, 0);
    assert.equal(answerInteractiveRes.json.data.answered, true);
    assert.equal(mockHub.recordedInteractions.length, 1);

    await waitForCondition(
      () => taskManager.getTaskStatus({ id: interactiveTaskId }).status === 'completed',
      { timeoutMs: 4000, label: 'interactiveTaskId completed after task answer' }
    );
    const finalInteractiveOut = await runCli(
      ['task', 'output', '--id', interactiveTaskId],
      { env: cliEnv }
    );
    assert.equal(finalInteractiveOut.exitCode, 0);
    assert.equal(finalInteractiveOut.json.data.status, 'completed');
    assert.deepEqual(finalInteractiveOut.json.data.activatedCommands, ['/plan']);
    assert.equal(finalInteractiveOut.json.data.answerHistory.length, 1);
  } finally {
    taskManager.stop();
    relay.clearBridgeHandler();
    await mockHub.close().catch(() => {});
  }

  logPass(
    'Verified strict leading-prefix /swarm & /goal, mid-text literal safety, UI-only rejection (exit 2), $skill/@file/workflow items, task message follow-up, /swarm Turn-1 + monitor guard, /goal continuation guard, and ask_question parity'
  );
}

// ─── Main Runner ─────────────────────────────────────────────────────────────

async function main() {
  assert.equal(PKG.version, '1.0.0', 'package.json version must stay 1.0.0');

  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-selftest-mock-'));
  const fakeHome = path.join(tmpRoot, 'fake-home');
  const fakeAppData = path.join(tmpRoot, 'fake-appdata');
  fs.mkdirSync(fakeHome, { recursive: true });
  fs.mkdirSync(fakeAppData, { recursive: true });

  const creds = createTestCredentials();
  const relay = await createMockRelay(creds);

  const cliEnv = {
    CLAWBRIDGE_AGENT_RELAY_URL: relay.url,
    CLAWBRIDGE_AGENT_TOKEN: creds.callerToken,
    CLAWBRIDGE_CALLER_ID: 'selftest-mock-caller',
    CLAWBRIDGE_AGENT_TIMEOUT_MS: '8000',
    CLAWBRIDGE_CALLER_CONFIG: path.join(tmpRoot, 'nonexistent-caller.json'),
    USERPROFILE: fakeHome,
    HOME: fakeHome,
    APPDATA: fakeAppData,
  };

  console.log(`ClawBridge Agent Mock Self-Test starting on ${relay.url}`);

  try {
    testTokenCodec(creds);
    await testCliValidation(cliEnv, tmpRoot);
    await testPromptResolutionRegression(relay, cliEnv, tmpRoot);
    await testRealHostIntegration(relay, creds, cliEnv, tmpRoot, fakeHome);
    await testManagersWithMockDriver(relay, cliEnv, tmpRoot);
    await testAskQuestionAndAutoAnswer(relay, cliEnv, tmpRoot);
    await testOldHostCompatibility(relay, cliEnv);
    await testSlashProtocolSwarmGoalAndTaskMessage(relay, cliEnv, tmpRoot);

    console.log('\nMOCK_SELFTEST_PASSED');
  } finally {
    await relay.close().catch(() => {});
    try {
      fs.rmSync(tmpRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    } catch {
      /* best-effort temp cleanup */
    }
  }
}

await main();
