/**
 * Local Structured Audit Logger for ClawBridge Agent Edition
 *
 * Writes:
 *   - `<dataDir>/logs/commands.jsonl`  — every incoming command (timestamp, caller, command, params, result)
 *   - `<dataDir>/logs/deletions.jsonl` — every project deletion attempt (target, mode, recyclePath, caller, timestamp)
 *   - `<dataDir>/logs/service.log`     — resident daemon lifecycle & connection diagnostics
 */

import fs from 'node:fs';
import path from 'node:path';

function sanitizeObject(value) {
  if (value === null || value === undefined) return value;
  if (typeof value === 'string') {
    return value
      .replace(/cb(?:ag|host)1_[A-Za-z0-9_-]{12,}/g, 'cb_token_[REDACTED]')
      .replace(/cbag_(host|call)_[a-f0-9]{16,}/gi, 'cbag_$1_[REDACTED]')
      .replace(/\b[a-f0-9]{64}\b/gi, '[REDACTED_HEX64]')
      .slice(0, 4000);
  }
  if (Array.isArray(value)) {
    return value.slice(0, 50).map(sanitizeObject);
  }
  if (typeof value === 'object') {
    const out = {};
    for (const [k, v] of Object.entries(value)) {
      if (/token|secret|password|authorization|csrf/i.test(k)) {
        out[k] = '[REDACTED]';
      } else {
        out[k] = sanitizeObject(v);
      }
    }
    return out;
  }
  return value;
}

export function createAuditLogger(dataDir) {
  const logsDir = path.join(dataDir, 'logs');
  fs.mkdirSync(logsDir, { recursive: true });

  const commandsLogPath = path.join(logsDir, 'commands.jsonl');
  const deletionsLogPath = path.join(logsDir, 'deletions.jsonl');
  const serviceLogPath = path.join(logsDir, 'service.log');

  function appendJsonl(filePath, obj) {
    try {
      fs.mkdirSync(path.dirname(filePath), { recursive: true });
      fs.appendFileSync(filePath, JSON.stringify(obj) + '\n', 'utf-8');
    } catch {
      // ignore disk log errors to avoid crashing daemon
    }
  }

  function serviceLog(level, message, meta = null) {
    const isoTime = new Date().toISOString();
    const extra = meta ? ' ' + JSON.stringify(sanitizeObject(meta)) : '';
    const line = `[${isoTime}] [${level}] ${message}${extra}`;
    process.stdout.write(line + '\n');
    try {
      fs.appendFileSync(serviceLogPath, line + '\n', 'utf-8');
    } catch { /* ignore */ }
  }

  function recordCommand({
    reqId,
    callerId = 'unknown',
    callerIp = 'unknown',
    command,
    params = {},
    ok,
    errorCode = null,
    errorMessage = null,
    resultSummary = null,
    durationMs = 0,
  }) {
    const now = Date.now();
    appendJsonl(commandsLogPath, {
      ts: now,
      isoTime: new Date(now).toISOString(),
      reqId: reqId || null,
      callerId,
      callerIp,
      command,
      params: sanitizeObject(params),
      ok: Boolean(ok),
      errorCode: errorCode || null,
      errorMessage: errorMessage || null,
      resultSummary: sanitizeObject(resultSummary),
      durationMs,
    });
  }

  function recordDeletion({
    reqId = null,
    callerId = 'unknown',
    callerIp = 'unknown',
    projectName,
    targetPath,
    mode, // 'recycle_bin' | 'permanent'
    recyclePath = null,
    ok,
    errorCode = null,
    message = null,
  }) {
    const now = Date.now();
    appendJsonl(deletionsLogPath, {
      ts: now,
      isoTime: new Date(now).toISOString(),
      reqId,
      callerId,
      callerIp,
      projectName,
      targetPath,
      mode,
      recyclePath,
      ok: Boolean(ok),
      errorCode,
      message,
    });
  }

  return {
    logsDir,
    commandsLogPath,
    deletionsLogPath,
    serviceLogPath,
    info: (msg, meta) => serviceLog('INFO', msg, meta),
    warn: (msg, meta) => serviceLog('WARN', msg, meta),
    error: (msg, meta) => serviceLog('ERROR', msg, meta),
    recordCommand,
    recordDeletion,
  };
}
