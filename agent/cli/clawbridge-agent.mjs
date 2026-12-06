#!/usr/bin/env node
/**
 * ClawBridge Agent Edition — External Caller CLI (`clawbridge-agent`)
 *
 * Connects over WSS to an unmodified ClawBridge Relay (via `--relay`, `CLAWBRIDGE_AGENT_RELAY_URL`, or config)
 * using the Caller's dedicated `cbag1_...` token (Relay SHA-256 auth + Host E2E secret verification).
 *
 * Commands:
 *   clawbridge-agent status
 *   clawbridge-agent projects list
 *   clawbridge-agent projects create --name <name> [--path <path>]
 *   clawbridge-agent projects delete --name <name> [--permanent]
 *   clawbridge-agent projects purge [--name <name>] [--all]
 *   clawbridge-agent task send --project <name> --prompt <text-or-@file> [--prompt-file <file>] [--title <title>] [--model <model>]
 *   clawbridge-agent task status --id <task_id>
 *   clawbridge-agent task output --id <task_id>
 *   clawbridge-agent task cancel --id <task_id>
 *   clawbridge-agent tasks list [--project <name>] [--limit <n>]
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import WebSocket from 'ws';
import {
  EXIT_CODES,
  AgentError,
  mapErrorCodeToExitCode,
} from '../shared/errors.mjs';
import { resilientLookup } from '../shared/dns-resolver.mjs';
import { decodeCallerToken } from '../shared/token-codec.mjs';

const PROTOCOL_VERSION = 1;

function normalizeRelayUrl(raw) {
  let u = String(raw || '').trim().replace(/\/+$/, '');
  if (!u) return '';
  u = u.replace(/\/agent(?:\/v1)?$/i, '');
  if (/^https:\/\//i.test(u)) return 'wss://' + u.slice(8);
  if (/^http:\/\//i.test(u)) return 'ws://' + u.slice(7);
  if (/^wss?:\/\//i.test(u)) return u;
  return 'wss://' + u;
}

function loadCallerFileConfig() {
  const candidates = [
    (process.env.CLAWBRIDGE_CALLER_CONFIG || '').trim(),
    path.join(os.homedir(), '.clawbridge-agent', 'caller.json'),
    path.join(
      process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming'),
      'clawbridge-agent',
      'caller-credentials.json'
    ),
  ].filter(Boolean);

  for (const p of candidates) {
    if (fs.existsSync(p)) {
      try {
        return JSON.parse(fs.readFileSync(p, 'utf-8')) || {};
      } catch { /* ignore */ }
    }
  }
  return {};
}

const BOOLEAN_FLAGS = new Set([
  'permanent',
  'all',
  'help',
  'insecure',
  'trust-self-signed',
  'pretty',
]);

function parseArgv(argv) {
  const positionals = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith('--')) {
      const eqIdx = arg.indexOf('=');
      if (eqIdx >= 0) {
        const key = arg.slice(2, eqIdx);
        flags[key] = arg.slice(eqIdx + 1);
      } else {
        const key = arg.slice(2);
        const next = argv[i + 1];
        if (BOOLEAN_FLAGS.has(key)) {
          flags[key] = true;
        } else if (next !== undefined && !next.startsWith('--')) {
          flags[key] = next;
          i += 1;
        } else {
          flags[key] = true;
        }
      }
    } else if (arg === '-h') {
      flags.help = true;
    } else {
      positionals.push(arg);
    }
  }
  return { positionals, flags };
}

function emitJsonAndExit(obj, exitCode, pretty = false) {
  const payload = {
    ...obj,
    exitCode,
  };
  const json = pretty ? JSON.stringify(payload, null, 2) : JSON.stringify(payload);
  process.stdout.write(json + '\n');
  process.exitCode = exitCode;
}

function buildUsageObject() {
  return {
    cli: 'clawbridge-agent',
    version: '1.0.0',
    env: {
      CLAWBRIDGE_AGENT_RELAY_URL: 'wss://relay.example.com',
      CLAWBRIDGE_AGENT_TOKEN: 'cbag1_<encoded-caller-token>',
      CLAWBRIDGE_CALLER_ID: 'agent-cli-01',
    },
    commands: [
      'status',
      'projects list',
      'projects create --name <name> [--path <subpath>]',
      'projects delete --name <name> [--permanent]',
      'projects purge [--name <name>] [--all]',
      'task send --project <name> --prompt <text-or-@file> [--prompt-file <file>] [--title <title>] [--model <model>]',
      'task status --id <task_id>',
      'task output --id <task_id>',
      'task cancel --id <task_id>',
      'tasks list [--project <name>] [--limit <n>]',
    ],
    exitCodes: EXIT_CODES,
  };
}

function readStringArg(flags, jsonInput, key, { rejectEmptyFlag = false } = {}) {
  const flagVal = flags[key];
  if (flagVal === true) {
    throw new AgentError('INVALID_ARGS', `--${key} 缺少参数值`);
  }
  if (typeof flagVal === 'string') {
    const trimmed = flagVal.trim();
    if (rejectEmptyFlag && !trimmed) {
      throw new AgentError('INVALID_ARGS', `--${key} 不能为空`);
    }
    return trimmed;
  }
  const jsonVal = jsonInput?.[key];
  if (jsonVal === undefined || jsonVal === null) {
    return '';
  }
  if (typeof jsonVal !== 'string') {
    throw new AgentError('INVALID_ARGS', `--input-json 中的 ${key} 必须是字符串`);
  }
  return jsonVal.trim();
}

function readBooleanArg(flags, jsonInput, key) {
  const flagVal = flags[key];
  if (flagVal !== undefined) {
    if (flagVal === true || flagVal === 'true') return true;
    if (flagVal === false || flagVal === 'false') return false;
    throw new AgentError('INVALID_ARGS', `--${key} 只接受布尔值`);
  }
  const jsonVal = jsonInput?.[key];
  if (jsonVal === undefined || jsonVal === null) return false;
  if (typeof jsonVal === 'boolean') return jsonVal;
  throw new AgentError('INVALID_ARGS', `--input-json 中的 ${key} 必须是布尔值`);
}

function parsePositiveIntLimit(rawLimit) {
  if (rawLimit === undefined || rawLimit === null) {
    return 20;
  }
  if (typeof rawLimit === 'boolean') {
    throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
  }
  if (typeof rawLimit === 'number') {
    if (!Number.isSafeInteger(rawLimit) || rawLimit < 1) {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    return rawLimit;
  }
  if (typeof rawLimit === 'string') {
    const trimmed = rawLimit.trim();
    if (!/^\d+$/.test(trimmed)) {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    const parsed = Number(trimmed);
    if (!Number.isSafeInteger(parsed) || parsed < 1) {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    return parsed;
  }
  throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
}

function resolvePromptValue(flags, jsonInput) {
  if (typeof jsonInput?.prompt === 'string' && jsonInput.prompt.trim()) {
    return jsonInput.prompt;
  }

  if (flags['prompt-file'] === true) {
    throw new AgentError('INVALID_ARGS', '--prompt-file 需要提供文件路径');
  }
  if (typeof flags['prompt-file'] === 'string') {
    const fp = path.resolve(flags['prompt-file']);
    if (!fs.existsSync(fp) || !fs.statSync(fp).isFile()) {
      throw new AgentError('PROMPT_FILE_NOT_FOUND', `未找到提示词文件: ${fp}`);
    }
    return fs.readFileSync(fp, 'utf-8');
  }

  if (flags['prompt-text'] === true) {
    throw new AgentError('INVALID_ARGS', '--prompt-text 需要提供提示词文本');
  }
  if (typeof flags['prompt-text'] === 'string') {
    return flags['prompt-text'];
  }

  if (flags.prompt === true) {
    throw new AgentError('INVALID_ARGS', '--prompt 需要提供提示词文本或 @文件路径');
  }
  if (typeof flags.prompt === 'string') {
    const raw = flags.prompt;
    if (raw.startsWith('@')) {
      const fileSpec = raw.slice(1).trim();
      if (!fileSpec) {
        throw new AgentError('INVALID_ARGS', '--prompt @<file> 缺少文件路径');
      }
      const fp = path.resolve(raw.slice(1));
      if (!fs.existsSync(fp) || !fs.statSync(fp).isFile()) {
        throw new AgentError('PROMPT_FILE_NOT_FOUND', `未找到提示词文件: ${fp}`);
      }
      return fs.readFileSync(fp, 'utf-8');
    }
    return raw;
  }

  return '';
}

function resolveRpcTarget(positionals, flags) {
  let jsonInput = {};
  if (flags['input-json'] === true) {
    throw new AgentError('INVALID_ARGS', '--input-json 需要提供 JSON 字符串或 "-"');
  }
  if (typeof flags['input-json'] === 'string') {
    const rawJson =
      flags['input-json'] === '-'
        ? fs.readFileSync(0, 'utf-8')
        : String(flags['input-json']);
    try {
      const parsed = JSON.parse(rawJson);
      if (parsed !== null && (typeof parsed !== 'object' || Array.isArray(parsed))) {
        throw new AgentError('INVALID_ARGS', '--input-json 必须是 JSON 对象');
      }
      jsonInput = parsed || {};
    } catch (err) {
      if (err instanceof AgentError) throw err;
      throw new AgentError('INVALID_ARGS', `--input-json 不是合法 JSON: ${err.message}`);
    }
  }

  const [group, sub] = positionals;

  if (group === 'status' && !sub) {
    return { command: 'status', params: { ...jsonInput } };
  }

  if (group === 'projects') {
    if (sub === 'list') {
      return { command: 'projects.list', params: { ...jsonInput } };
    }
    if (sub === 'create') {
      const name = readStringArg(flags, jsonInput, 'name');
      const customPath = readStringArg(flags, jsonInput, 'path');
      if (!name) {
        throw new AgentError('INVALID_ARGS', 'projects create 需要提供 --name <项目名>');
      }
      const params = { name };
      if (customPath) params.path = customPath;
      return { command: 'projects.create', params };
    }
    if (sub === 'delete') {
      const name = readStringArg(flags, jsonInput, 'name');
      const permanent = readBooleanArg(flags, jsonInput, 'permanent');
      if (!name) {
        throw new AgentError('INVALID_ARGS', 'projects delete 需要提供 --name <项目名>');
      }
      return { command: 'projects.delete', params: { name, permanent } };
    }
    if (sub === 'purge') {
      const name = readStringArg(flags, jsonInput, 'name', { rejectEmptyFlag: true });
      const all = readBooleanArg(flags, jsonInput, 'all');
      if (name && all) {
        throw new AgentError('INVALID_ARGS', 'projects purge 不能同时使用 --name 和 --all');
      }
      const params = {};
      if (name) params.name = name;
      if (all) params.all = true;
      return { command: 'projects.purge', params };
    }
  }

  if (group === 'tasks' && sub === 'list') {
    const project = readStringArg(flags, jsonInput, 'project', { rejectEmptyFlag: true });
    const rawLimit = flags.limit !== undefined ? flags.limit : jsonInput.limit;
    const limit = parsePositiveIntLimit(rawLimit);
    const params = { limit };
    if (project) params.project = project;
    return { command: 'tasks.list', params };
  }

  if (group === 'task') {
    if (sub === 'send') {
      const project = readStringArg(flags, jsonInput, 'project');
      const prompt = resolvePromptValue(flags, jsonInput);
      const title = readStringArg(flags, jsonInput, 'title');
      const model = readStringArg(flags, jsonInput, 'model');
      if (!project) {
        throw new AgentError('INVALID_ARGS', 'task send 需要提供 --project <项目名>');
      }
      if (!String(prompt || '').trim()) {
        throw new AgentError(
          'INVALID_ARGS',
          'task send 需要提供 --prompt <文本或@文件路径>（或 --prompt-file <文件路径>）'
        );
      }
      const params = { project, prompt };
      if (title) params.title = title;
      if (model) params.model = model;
      return { command: 'task.send', params };
    }
    if (sub === 'status') {
      const id = readStringArg(flags, jsonInput, 'id');
      if (!id) {
        throw new AgentError('INVALID_ARGS', 'task status 需要提供 --id <task_id>');
      }
      return { command: 'task.status', params: { id } };
    }
    if (sub === 'output') {
      const id = readStringArg(flags, jsonInput, 'id');
      if (!id) {
        throw new AgentError('INVALID_ARGS', 'task output 需要提供 --id <task_id>');
      }
      return { command: 'task.output', params: { id } };
    }
    if (sub === 'cancel') {
      const id = readStringArg(flags, jsonInput, 'id');
      if (!id) {
        throw new AgentError('INVALID_ARGS', 'task cancel 需要提供 --id <task_id>');
      }
      return { command: 'task.cancel', params: { id } };
    }
  }

  throw new AgentError(
    'UNKNOWN_COMMAND',
    `未知或缺少子命令: "${positionals.join(' ')}"`,
    buildUsageObject()
  );
}

async function callRelayPairAttempt({
  relayUrl,
  decodedCaller,
  callerId,
  trustSelfSigned,
  timeoutMs,
  command,
  params,
  reqId,
}) {
  return new Promise((resolve, reject) => {
    let settled = false;
    let opened = false;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { ws.close(1000, 'done'); } catch { /* ignore */ }
      if (err) reject(err);
      else resolve(val);
    };

    const wsOpts = {
      handshakeTimeout: Math.min(timeoutMs, 8000),
      lookup: resilientLookup,
    };
    if (trustSelfSigned) {
      wsOpts.rejectUnauthorized = false;
    }

    let ws;
    try {
      ws = new WebSocket(relayUrl, wsOpts);
    } catch (err) {
      reject(new AgentError('RELAY_CONNECT_FAILED', `无法创建中继连接 (${relayUrl}): ${err.message}`));
      return;
    }

    const timer = setTimeout(() => {
      finish(
        new AgentError(
          'REQUEST_TIMEOUT',
          `等待中继/本机响应超时 (${timeoutMs}ms)`,
          { relayUrl, command }
        )
      );
    }, timeoutMs);
    timer.unref?.();

    ws.on('open', () => {
      opened = true;
      ws.send(
        JSON.stringify({
          v: PROTOCOL_VERSION,
          type: 'hello',
          reqId: crypto.randomUUID(),
          ts: Date.now(),
          payload: {
            role: 'phone',
            deviceId: decodedCaller.callerDeviceId,
            deviceToken: decodedCaller.callerDeviceToken,
            deviceName: callerId,
          },
        })
      );
    });

    ws.on('message', (rawBuf) => {
      let msg;
      try {
        msg = JSON.parse(rawBuf.toString('utf-8'));
      } catch {
        finish(new AgentError('PROTOCOL_ERROR', '收到非 JSON 响应帧'));
        return;
      }

      if (msg.type === 'hello.error') {
        finish(
          new AgentError(
            'AUTH_FAILED',
            `中继拒绝调用端令牌 (${msg.payload?.code || 'unauthorized'}): ${msg.payload?.message || ''}`
          )
        );
        return;
      }

      if (msg.type === 'pair.result' && msg.payload?.success === false) {
        finish(
          new AgentError(
            'AUTH_FAILED',
            `调用端凭证未绑定有效配对 (${msg.payload?.code || 'not_paired'})`
          )
        );
        return;
      }

      if (msg.type === 'protocol.error') {
        const code = msg.payload?.code === 'not_paired' ? 'AUTH_FAILED' : 'PROTOCOL_ERROR';
        finish(new AgentError(code, msg.payload?.message || 'Relay protocol error'));
        return;
      }

      if (msg.type === 'desktop_offline') {
        finish(
          new AgentError(
            'HOST_OFFLINE',
            '本机 Agent 服务当前未连接至中继（离线）'
          )
        );
        return;
      }

      if (msg.type === 'hello.ack') {
        if (!msg.payload?.paired) {
          finish(new AgentError('AUTH_FAILED', '该调用端令牌尚未与本机 Agent 服务配对或已失效'));
          return;
        }
        ws.send(
          JSON.stringify({
            v: PROTOCOL_VERSION,
            type: 'agent.request',
            reqId,
            ts: Date.now(),
            payload: {
              command,
              params,
              callerId,
              authSecret: decodedCaller.appSecret,
            },
          })
        );
        return;
      }

      if (msg.type === 'agent.response' && msg.reqId === reqId) {
        finish(null, msg.payload);
      }
    });

    ws.on('error', (err) => {
      const e = new AgentError(
        'RELAY_CONNECT_FAILED',
        `连接中继失败 (${relayUrl}): ${err.message}`
      );
      e._preOpenFailure = !opened;
      finish(e);
    });

    ws.on('close', (code, reasonBuf) => {
      if (!settled) {
        const reason = reasonBuf ? reasonBuf.toString('utf-8') : '';
        const e = new AgentError(
          code === 4003 || code === 4001 || code === 4002 ? 'AUTH_FAILED' : 'RELAY_CONNECT_FAILED',
          `中继连接在响应前关闭 (code=${code}, reason=${reason || 'none'})`
        );
        e._preOpenFailure = !opened;
        finish(e);
      }
    });
  });
}

async function callRelayPairOnce(opts) {
  let lastErr = null;
  const maxAttempts = 6;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      return await callRelayPairAttempt(opts);
    } catch (err) {
      lastErr = err;
      if (err?.code === 'RELAY_CONNECT_FAILED' && err?._preOpenFailure && attempt < maxAttempts) {
        await new Promise((r) => setTimeout(r, attempt * 600));
        continue;
      }
      throw err;
    }
  }
  throw lastErr;
}

function validateAgentResponse(command, data) {
  if (command === 'tasks.list') {
    if (!data || typeof data !== 'object' || !Array.isArray(data.tasks)) {
      throw new AgentError(
        'PROTOCOL_ERROR',
        'Host 返回的 tasks.list 响应格式无效（缺少 tasks 数组）'
      );
    }
  } else if (command === 'projects.purge') {
    if (
      !data ||
      typeof data !== 'object' ||
      (!Array.isArray(data.entries) && !Array.isArray(data.purged))
    ) {
      throw new AgentError(
        'PROTOCOL_ERROR',
        'Host 返回的 projects.purge 响应格式无效（缺少 entries 或 purged 数组）'
      );
    }
  }
}

// ─── Main Entrypoint ─────────────────────────────────────────────────────────

async function main() {
  const { positionals, flags } = parseArgv(process.argv.slice(2));
  const pretty = Boolean(flags.pretty);
  const reqId = crypto.randomUUID();

  if (flags.help) {
    emitJsonAndExit(
      {
        ok: true,
        command: 'help',
        reqId,
        ts: new Date().toISOString(),
        data: buildUsageObject(),
      },
      EXIT_CODES.OK,
      true
    );
    return;
  }

  if (positionals.length === 0) {
    emitJsonAndExit(
      {
        ok: false,
        command: 'help',
        reqId,
        ts: new Date().toISOString(),
        data: buildUsageObject(),
        error: {
          code: 'INVALID_ARGS',
          message: '请指定要执行的子命令（使用 --help 查看完整帮助）',
        },
      },
      EXIT_CODES.INVALID_ARGS,
      pretty
    );
    return;
  }

  let target;
  try {
    target = resolveRpcTarget(positionals, flags);
  } catch (err) {
    const agentErr =
      err instanceof AgentError ? err : new AgentError('INVALID_ARGS', err.message);
    emitJsonAndExit(
      {
        ok: false,
        command: positionals.join('.') || 'unknown',
        reqId,
        ts: new Date().toISOString(),
        error: agentErr.toJSON(),
      },
      mapErrorCodeToExitCode(agentErr.code),
      pretty
    );
    return;
  }

  const fileCfg = loadCallerFileConfig();
  const relayUrl = normalizeRelayUrl(
    flags.relay ||
      process.env.CLAWBRIDGE_AGENT_RELAY_URL ||
      fileCfg.relayUrl ||
      ''
  );
  const rawCallerToken = String(
    flags.token ||
      process.env.CLAWBRIDGE_AGENT_TOKEN ||
      fileCfg.token ||
      fileCfg.callerToken ||
      ''
  ).trim();
  const callerId = String(
    flags['caller-id'] ||
      process.env.CLAWBRIDGE_CALLER_ID ||
      fileCfg.callerId ||
      `cli-${os.hostname().toLowerCase().replace(/[^a-z0-9_-]/g, '') || 'caller'}`
  ).trim();
  const trustSelfSigned = Boolean(
    flags.insecure ||
      flags['trust-self-signed'] ||
      process.env.CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED === '1' ||
      fileCfg.trustSelfSigned
  );
  const timeoutMs = Math.max(
    3000,
    Number(flags.timeout || process.env.CLAWBRIDGE_AGENT_TIMEOUT_MS || fileCfg.timeoutMs || 65_000)
  );

  if (!relayUrl || !rawCallerToken) {
    const missing = [];
    if (!relayUrl) missing.push('--relay / CLAWBRIDGE_AGENT_RELAY_URL');
    if (!rawCallerToken) missing.push('--token / CLAWBRIDGE_AGENT_TOKEN');
    emitJsonAndExit(
      {
        ok: false,
        command: target.command,
        reqId,
        ts: new Date().toISOString(),
        error: {
          code: 'MISSING_CONFIG',
          message: `缺少外部调用端必要配置: ${missing.join(', ')}`,
        },
      },
      EXIT_CODES.INVALID_ARGS,
      pretty
    );
    return;
  }

  let decodedCaller;
  try {
    decodedCaller = decodeCallerToken(rawCallerToken);
  } catch (err) {
    const agentErr =
      err instanceof AgentError ? err : new AgentError('AUTH_FAILED', err.message);
    emitJsonAndExit(
      {
        ok: false,
        command: target.command,
        reqId,
        ts: new Date().toISOString(),
        error: agentErr.toJSON(),
      },
      mapErrorCodeToExitCode(agentErr.code),
      pretty
    );
    return;
  }

  try {
    const response = await callRelayPairOnce({
      relayUrl,
      decodedCaller,
      callerId,
      trustSelfSigned,
      timeoutMs,
      command: target.command,
      params: target.params,
      reqId,
    });

    if (!response?.ok) {
      const rawErr =
        response?.error && typeof response.error === 'object'
          ? response.error
          : {
              code: 'INTERNAL_ERROR',
              message: 'Unknown error returned from host',
            };
      const errObj = { ...rawErr };
      if (errObj.code === 'UNKNOWN_COMMAND') {
        const originalMsg = String(errObj.message || '').trim();
        errObj.message =
          `Host does not support command "${target.command}" (Host 不支持该指令，可能是旧版 Host 需要升级)` +
          (originalMsg ? `: ${originalMsg}` : '');
      }
      const exitCode = mapErrorCodeToExitCode(errObj.code);
      emitJsonAndExit(
        {
          ok: false,
          command: target.command,
          reqId,
          ts: new Date().toISOString(),
          error: errObj,
        },
        exitCode,
        pretty
      );
      return;
    }

    const data = response.data;
    validateAgentResponse(target.command, data);

    if (
      target.command === 'task.output' &&
      (data?.status === 'failed' || data?.status === 'cancelled')
    ) {
      const errObj = data.error || {
        code: data.status === 'cancelled' ? 'TASK_CANCELLED' : 'TASK_FAILED',
        message: `任务状态为 ${data.status}`,
      };
      emitJsonAndExit(
        {
          ok: false,
          command: target.command,
          reqId,
          ts: new Date().toISOString(),
          error: errObj,
          data,
        },
        mapErrorCodeToExitCode(errObj.code),
        pretty
      );
      return;
    }

    emitJsonAndExit(
      {
        ok: true,
        command: target.command,
        reqId,
        ts: new Date().toISOString(),
        data,
      },
      EXIT_CODES.OK,
      pretty
    );
  } catch (err) {
    const agentErr =
      err instanceof AgentError
        ? err
        : new AgentError('INTERNAL_ERROR', err?.message || 'Unexpected CLI error');
    emitJsonAndExit(
      {
        ok: false,
        command: target.command,
        reqId,
        ts: new Date().toISOString(),
        error: agentErr.toJSON(),
      },
      mapErrorCodeToExitCode(agentErr.code),
      pretty
    );
  }
}

await main();
