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
import { fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';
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

  const invalidArgCases = [
    { args: [], expectedCode: 'INVALID_ARGS' },
    { args: ['nonexistent', 'cmd'], expectedCode: 'UNKNOWN_COMMAND' },
    { args: ['projects', 'create'], expectedCode: 'INVALID_ARGS' },
    { args: ['projects', 'delete'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'send', '--prompt', 'hello'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'send', '--project', 'demo'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'status'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'output'], expectedCode: 'INVALID_ARGS' },
    { args: ['task', 'cancel'], expectedCode: 'INVALID_ARGS' },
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
    assert.equal(statusRes.json.data.antigravity.running, false);
    assert.equal(statusRes.json.data.antigravity.loggedIn, false);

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
  } finally {
    relay.clearBridgeHandler();
  }

  logPass('Verified old Host fallback errors (never fake success) and PROTOCOL_ERROR guards');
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
    await testOldHostCompatibility(relay, cliEnv);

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
