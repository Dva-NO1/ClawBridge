/**
 * Dual-Token Credential Codec for Zero-VPS-Change ClawBridge Agent Edition
 *
 * Distinct Role Tokens:
 *   1. Host Token (`cbhost1_<base64url>`):
 *      Contains `{ v: 1, r: 'host', d: hostDeviceId, t: hostRelayDeviceToken, c: callerSecretSha256 }`
 *      Used ONLY by the Windows resident Agent Host (`role: 'bridge'` on Relay).
 *   2. Caller Token (`cbag1_<base64url>`):
 *      Contains `{ v: 1, r: 'caller', d: callerDeviceId, t: callerRelayDeviceToken, s: appSecret }`
 *      Used ONLY by external AI agent CLI callers (`role: 'phone'` on Relay).
 *
 * Security invariants:
 *   - VPS Relay authenticates `hostRelayDeviceToken` and `callerRelayDeviceToken` separately via SHA-256.
 *   - Local Host additionally verifies `SHA-256(appSecret) === callerSecretSha256` via `crypto.timingSafeEqual`.
 *   - Swapping Host Token and Caller Token is rejected immediately (`AUTH_FAILED`).
 */

import crypto from 'node:crypto';
import { AgentError } from './errors.mjs';

export function sha256Hex(input) {
  return crypto.createHash('sha256').update(String(input), 'utf-8').digest('hex');
}

export function safeVerifySecretAgainstSha256(candidateSecret, expectedHashHex) {
  if (
    typeof candidateSecret !== 'string' ||
    !candidateSecret ||
    typeof expectedHashHex !== 'string' ||
    !/^[a-f0-9]{64}$/i.test(expectedHashHex)
  ) {
    return false;
  }
  const actualHash = sha256Hex(candidateSecret);
  try {
    return crypto.timingSafeEqual(
      Buffer.from(actualHash, 'hex'),
      Buffer.from(expectedHashHex.toLowerCase(), 'hex')
    );
  } catch {
    return false;
  }
}

export function encodeCallerToken({ callerDeviceId, callerDeviceToken, appSecret }) {
  const payload = {
    v: 1,
    r: 'caller',
    d: String(callerDeviceId),
    t: String(callerDeviceToken),
    s: String(appSecret),
  };
  return 'cbag1_' + Buffer.from(JSON.stringify(payload), 'utf-8').toString('base64url');
}

export function decodeCallerToken(rawToken) {
  const tok = String(rawToken || '').trim();
  if (!tok) {
    throw new AgentError('AUTH_FAILED', 'Caller token is empty');
  }
  if (tok.startsWith('cbhost1_')) {
    throw new AgentError(
      'AUTH_FAILED',
      'Token role mismatch: Host token cannot be used by external caller'
    );
  }
  if (!tok.startsWith('cbag1_')) {
    throw new AgentError('AUTH_FAILED', 'Invalid caller token format (expected cbag1_...)');
  }
  let parsed;
  try {
    parsed = JSON.parse(Buffer.from(tok.slice(6), 'base64url').toString('utf-8'));
  } catch {
    throw new AgentError('AUTH_FAILED', 'Malformed caller token encoding');
  }
  if (
    parsed?.v !== 1 ||
    parsed?.r !== 'caller' ||
    typeof parsed.d !== 'string' ||
    !/^[a-f0-9]{64}$/i.test(String(parsed.t || '')) ||
    typeof parsed.s !== 'string' ||
    parsed.s.length < 32
  ) {
    throw new AgentError('AUTH_FAILED', 'Invalid caller token payload fields');
  }
  return {
    callerDeviceId: parsed.d,
    callerDeviceToken: parsed.t,
    appSecret: parsed.s,
  };
}

export function encodeHostToken({ hostDeviceId, hostDeviceToken, callerSecretSha256 }) {
  const payload = {
    v: 1,
    r: 'host',
    d: String(hostDeviceId),
    t: String(hostDeviceToken),
    c: String(callerSecretSha256).toLowerCase(),
  };
  return 'cbhost1_' + Buffer.from(JSON.stringify(payload), 'utf-8').toString('base64url');
}

export function decodeHostToken(rawToken) {
  const tok = String(rawToken || '').trim();
  if (!tok.startsWith('cbhost1_')) {
    throw new AgentError('AUTH_FAILED', 'Invalid host token format (expected cbhost1_...)');
  }
  let parsed;
  try {
    parsed = JSON.parse(Buffer.from(tok.slice(8), 'base64url').toString('utf-8'));
  } catch {
    throw new AgentError('AUTH_FAILED', 'Malformed host token encoding');
  }
  if (
    parsed?.v !== 1 ||
    parsed?.r !== 'host' ||
    typeof parsed.d !== 'string' ||
    !/^[a-f0-9]{64}$/i.test(String(parsed.t || '')) ||
    !/^[a-f0-9]{64}$/i.test(String(parsed.c || ''))
  ) {
    throw new AgentError('AUTH_FAILED', 'Invalid host token payload fields');
  }
  return {
    hostDeviceId: parsed.d,
    hostDeviceToken: parsed.t,
    callerSecretSha256: parsed.c.toLowerCase(),
  };
}
