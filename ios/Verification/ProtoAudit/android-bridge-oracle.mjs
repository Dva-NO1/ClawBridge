/**
 * Android v2.3.2 + Desktop Bridge v2.3.2 + Relay v1 Reference Oracle (`verifier-proto`)
 *
 * Strictly read-only against repository & isolated from `%APPDATA%\clawbridge` (must only be imported
 * after `process.env.APPDATA` has been redirected to a temporary directory by `run-proto-audit.mjs`).
 */

import crypto from 'node:crypto';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import {
  EXPECTED_55_MESSAGE_TYPES,
  OUTBOUND_ALLOWED_KEYS,
} from './torture-vectors.mjs';

export const DEFAULT_ANDROID_RELAY_URL = 'wss://relay.example.com';
export const DEFAULT_LAN_PORT = 18791;
export const MAX_FRAME_BYTES = 16 * 1024 * 1024;

/**
 * 1:1 exact port of `SettingsStore.normalizeRelayUrl` (`SettingsStore.kt:342-352`)
 */
export function androidNormalizeRelayUrl(raw) {
  const t = String(raw ?? '').trim().replace(/\/$/, '');
  if (!t) return DEFAULT_ANDROID_RELAY_URL;
  if (/^wss:\/\//i.test(t)) return 'wss://' + t.slice(6);
  if (/^https:\/\//i.test(t)) return 'wss://' + t.slice(8);
  if (/^ws:\/\//i.test(t)) return 'ws://' + t.slice(5);
  if (/^http:\/\//i.test(t)) return 'ws://' + t.slice(7);
  return `wss://${t}`;
}

/**
 * 1:1 exact port of `SettingsStore.isIpv4RelayHost` (`SettingsStore.kt:358-368`)
 */
export function androidIsIpv4RelayHost(raw) {
  const normalized = androidNormalizeRelayUrl(raw);
  const withoutScheme = normalized.replace(/^wss:\/\//, '').replace(/^ws:\/\//, '');
  const hostPart = withoutScheme.split('/')[0].split(':')[0].trim();
  if (!/^\d{1,3}(\.\d{1,3}){3}$/.test(hostPart)) return false;
  return hostPart !== '127.0.0.1';
}

/**
 * 1:1 exact port of `RelayTransport.openSessionOnce` WAN security check (`RelayTransport.kt:298-307`)
 */
export function androidValidateWanSecurity(raw) {
  const normalized = androidNormalizeRelayUrl(raw);
  const lower = normalized.toLowerCase();
  if (lower.startsWith('ws://') && !lower.includes('127.0.0.1') && !lower.includes('localhost')) {
    return { ok: false, normalized, code: 'plaintext_ws_forbidden_on_wan' };
  }
  return { ok: true, normalized };
}

/**
 * 1:1 exact port of `LanCredentialStore.parseHostAndPort` (`LanCredentialStore.kt:178-200`)
 */
export function androidParseLanHostAndPort(raw, defaultPort = DEFAULT_LAN_PORT) {
  let cleaned = String(raw ?? '').trim();
  for (const prefix of ['ws://', 'wss://', 'http://', 'https://']) {
    if (cleaned.startsWith(prefix)) {
      cleaned = cleaned.slice(prefix.length);
      break;
    }
  }
  cleaned = cleaned.split('/')[0].trim();
  if (!cleaned) return null;

  let host;
  let port;
  const colonIdx = cleaned.indexOf(':');
  if (colonIdx >= 0) {
    host = cleaned.slice(0, colonIdx).trim();
    const portStr = cleaned.slice(colonIdx + 1).trim();
    if (!/^\d+$/.test(portStr)) return null;
    port = Number(portStr);
  } else {
    host = cleaned;
    port = defaultPort;
  }
  if (!host || !Number.isInteger(port) || port < 1 || port > 65535) return null;
  if (/\s/.test(host)) return null;
  return { host, port };
}

/**
 * 1:1 exact port of `SettingsStore.hashPin` (`SettingsStore.kt:370-374`)
 */
export function androidHashPin(pin, saltHex) {
  return crypto
    .createHash('sha256')
    .update(`${saltHex}:${pin}`, 'utf-8')
    .digest('hex');
}

/**
 * 1:1 exact port of `RelaySocketClient.decideAutoNetworkAction` (`RelaySocketClient.kt:42-80`)
 */
export function androidDecideAutoNetworkAction({
  kind,
  networkKey,
  currentMode,
  autoEnabled,
  wanConfiguredOrPaired,
  manualOverrideKey,
  probeFailedKey,
}) {
  if (!autoEnabled) return 'KeepCurrent';
  if (manualOverrideKey != null && manualOverrideKey === networkKey) {
    return 'KeepCurrent';
  }
  const isLanCapable = kind === 'WIFI' || kind === 'ETHERNET';
  if (isLanCapable) {
    if (probeFailedKey != null && probeFailedKey === networkKey) {
      return 'KeepCurrent';
    }
    if (currentMode !== 'lan') {
      return 'SwitchToLanAutoProbe';
    }
    return 'KeepCurrent';
  }
  if (kind === 'CELLULAR') {
    if (currentMode !== 'wan' && wanConfiguredOrPaired) {
      return 'SwitchToWan';
    }
    return 'KeepCurrent';
  }
  return 'KeepCurrent';
}

/**
 * Fail-closed risk evaluator matching `notification-engine.mjs` & `MonitorRepository.kt:810`
 */
export function evaluateRiskFailClosed(rawRisk, commandPreview) {
  const cmd = String(commandPreview ?? '').trim();
  if (!cmd) return 'high';
  return rawRisk === 'low' ? 'low' : 'high';
}

/**
 * Dynamically loads real Desktop Bridge functions (must be called after APPDATA isolation!)
 */
export async function loadBridgeModules(repoRoot) {
  const bridgeSrc = path.join(repoRoot, 'bridge', 'src');
  const toUrl = (file) => pathToFileURL(path.join(bridgeSrc, file)).href;

  const [transportRouter, clawConfig, notificationEngine, bridgeIndex, bridgeLogger, symbolManifest] =
    await Promise.all([
      import(toUrl('transport-router.mjs')),
      import(toUrl('claw-config.mjs')),
      import(toUrl('notification-engine.mjs')),
      import(toUrl('index.mjs')),
      import(toUrl('logger.mjs')),
      import(toUrl('symbol-manifest.mjs')),
    ]);

  return {
    parseAndValidateEnvelope: transportRouter.parseAndValidateEnvelope,
    serializeEnvelope: transportRouter.serializeEnvelope,
    PROTOCOL_VERSION: transportRouter.PROTOCOL_VERSION,
    normalizeRelayUrlInput: clawConfig.normalizeRelayUrlInput,
    isIpv4RelayUrl: clawConfig.isIpv4RelayUrl,
    isPlaceholderRelayUrl: clawConfig.isPlaceholderRelayUrl,
    classifyApprovalRisk: notificationEngine.classifyApprovalRisk,
    sanitizeProjectName: bridgeIndex.sanitizeProjectName,
    sanitizeLogText: bridgeLogger.sanitizeLogText,
    buildSymbolManifest: symbolManifest.buildSymbolManifest,
  };
}

function isPlainObject(v) {
  return Boolean(v) && typeof v === 'object' && !Array.isArray(v);
}

/**
 * Validates any Protocol v1 Envelope against BOTH Bridge `parseAndValidateEnvelope` AND
 * Android v2.3.2 strict wire field/type rules (including zero-extra-outbound-field enforcement).
 */
export function validateEnvelopeAgainstOracle(rawOrObj, { direction = 'auto', bridge }) {
  const rawText = typeof rawOrObj === 'string' ? rawOrObj : JSON.stringify(rawOrObj);
  const byteLen = Buffer.byteLength(rawText, 'utf-8');
  if (byteLen > MAX_FRAME_BYTES) {
    return { ok: false, errorCode: 'frame_too_large', message: `Frame ${byteLen} > ${MAX_FRAME_BYTES}` };
  }

  const bridgeParsed = bridge.parseAndValidateEnvelope(rawText);
  if (!bridgeParsed.ok) {
    return {
      ok: false,
      errorCode: bridgeParsed.errorFrame?.payload?.code || bridgeParsed.reason,
      message: bridgeParsed.errorFrame?.payload?.message || bridgeParsed.reason,
      bridgeErrorFrame: bridgeParsed.errorFrame,
    };
  }

  // Raw JSON check to ensure `payload` is an object and `ts`/`reqId` are strictly typed on wire
  const rawJson = JSON.parse(rawText);
  if (typeof rawJson.reqId !== 'string' || !rawJson.reqId.trim()) {
    return { ok: false, errorCode: 'missing_reqId', message: 'Envelope reqId must be non-empty string' };
  }
  if (typeof rawJson.ts !== 'number' || !Number.isFinite(rawJson.ts)) {
    return { ok: false, errorCode: 'invalid_ts', message: 'Envelope ts must be finite number' };
  }
  if (!isPlainObject(rawJson.payload)) {
    return { ok: false, errorCode: 'invalid_payload', message: 'Envelope payload must be JSON object' };
  }

  const { type } = bridgeParsed.envelope;
  const payload = rawJson.payload;

  if (!EXPECTED_55_MESSAGE_TYPES.includes(type)) {
    return {
      ok: false,
      errorCode: 'unknown_message_type',
      message: `Message type "${type}" is NOT in the approved 55 Protocol v1 types`,
    };
  }

  // Infer or enforce outbound zero-extra-field check
  const isOutboundType =
    direction === 'outbound' ||
    (direction === 'auto' &&
      Object.prototype.hasOwnProperty.call(OUTBOUND_ALLOWED_KEYS, type) &&
      type !== 'protocol.error');

  if (isOutboundType && OUTBOUND_ALLOWED_KEYS[type]) {
    const spec = OUTBOUND_ALLOWED_KEYS[type];
    const allowed = new Set([...spec.required, ...spec.optional]);
    for (const reqKey of spec.required) {
      if (!(reqKey in payload) || payload[reqKey] === undefined || payload[reqKey] === null) {
        return {
          ok: false,
          errorCode: 'missing_required_outbound_field',
          message: `Outbound "${type}" missing required field "${reqKey}"`,
        };
      }
    }
    for (const key of Object.keys(payload)) {
      if (!allowed.has(key)) {
        return {
          ok: false,
          errorCode: 'zero_extra_wire_field_violation',
          message: `REDLINE VIOLATION: Outbound "${type}" contains unapproved field "${key}"`,
        };
      }
    }
  }

  // Specific payload wire-type assertions (v1.1 Section 3.4 clarifications)
  const payloadErr = validatePayloadSpecifics(type, payload, isOutboundType);
  if (payloadErr) {
    return { ok: false, errorCode: 'payload_schema_mismatch', message: payloadErr };
  }

  return { ok: true, type, envelope: rawJson };
}

function validatePayloadSpecifics(type, p, isOutbound) {
  switch (type) {
    case 'hello':
      if (p.role !== 'phone' && p.role !== 'bridge') return `hello.role invalid: ${p.role}`;
      if (typeof p.deviceId !== 'string' || typeof p.deviceToken !== 'string') return 'hello string fields invalid';
      return null;

    case 'hello.ack':
      if (typeof p.paired !== 'boolean' || typeof p.peerOnline !== 'boolean') {
        return 'hello.ack requires boolean paired & peerOnline';
      }
      return null;

    case 'auth':
      if (p.mode !== 'lan') return `auth.mode must be "lan", got "${p.mode}"`;
      if (typeof p.lanToken !== 'string' || !p.lanToken) return 'auth.lanToken must be non-empty string';
      return null;

    case 'auth.ack':
      if (typeof p.ok !== 'boolean' || typeof p.bridgeDeviceId !== 'string') {
        return 'auth.ack requires boolean ok & string bridgeDeviceId';
      }
      return null;

    case 'auth.error':
      if (typeof p.code !== 'string' || typeof p.message !== 'string') {
        return 'auth.error requires code & message';
      }
      return null;

    case 'pair.request':
      if (!/^\d{6}$/.test(String(p.code || ''))) return `pair.request.code must be 6 digits: "${p.code}"`;
      if (typeof p.deviceName !== 'string') return 'pair.request.deviceName must be string';
      return null;

    case 'pair.result':
      if (typeof p.success !== 'boolean') return 'pair.result.success must be boolean';
      if (p.success && !p.deviceToken && !p.lanToken && !p.phoneDeviceId) {
        return 'pair.result(success=true) requires deviceToken (WAN) or lanToken (LAN)';
      }
      if (!p.success && typeof p.message !== 'string') return 'pair.result(success=false) requires message';
      return null;

    case 'client.mode':
      if (p.mode !== 'lan' && p.mode !== 'wan') return `client.mode invalid: ${p.mode}`;
      return null;

    case 'pong':
      if (typeof p.clientTs !== 'number') return 'pong.clientTs must be number';
      return null;

    case 'session.list':
      if (!Array.isArray(p.sessions) || typeof p.cdpAvailable !== 'boolean') {
        return 'session.list requires sessions[] & boolean cdpAvailable';
      }
      return null;

    case 'session.stream':
      if (p.ok === false && typeof p.error === 'string') return null; // sparse error allowed
      if (p.mode !== 'snapshot' && p.mode !== 'live_tail') {
        return `session.stream.mode must be snapshot|live_tail, got ${p.mode}`;
      }
      if (p.mode === 'live_tail' && (!isPlainObject(p.liveMessage) || typeof p.sessionId !== 'string')) {
        return 'session.stream(live_tail) requires sessionId & liveMessage';
      }
      if (p.mode === 'snapshot' && !isPlainObject(p.session)) {
        return 'session.stream(snapshot) requires session object';
      }
      if (p.pendingQuestion !== undefined && p.pendingQuestion !== null) {
        if (!isPlainObject(p.pendingQuestion)) {
          return 'session.stream.pendingQuestion must be object|null when present';
        }
        if (typeof p.pendingQuestion.questionId !== 'string' || !Array.isArray(p.pendingQuestion.questions)) {
          return 'session.stream.pendingQuestion requires string questionId & questions[]';
        }
      }
      return null;

    case 'session.question.answer':
      if (
        typeof p.sessionId !== 'string' ||
        typeof p.source !== 'string' ||
        typeof p.questionId !== 'string'
      ) {
        return 'session.question.answer requires string sessionId, source, questionId';
      }
      if (p.questionIndex !== undefined && typeof p.questionIndex !== 'number') {
        return 'session.question.answer.questionIndex must be number when present';
      }
      if (p.optionIndex !== undefined && typeof p.optionIndex !== 'number') {
        return 'session.question.answer.optionIndex must be number when present';
      }
      if (p.optionIndices !== undefined && !Array.isArray(p.optionIndices)) {
        return 'session.question.answer.optionIndices must be array when present';
      }
      if (p.selectedOptionIds !== undefined && !Array.isArray(p.selectedOptionIds)) {
        return 'session.question.answer.selectedOptionIds must be array when present';
      }
      if (p.text !== undefined && typeof p.text !== 'string') {
        return 'session.question.answer.text must be string when present';
      }
      if (p.answers !== undefined && !Array.isArray(p.answers)) {
        return 'session.question.answer.answers must be array when present';
      }
      return null;

    case 'session.question.ack':
      if (typeof p.ok !== 'boolean' || typeof p.sessionId !== 'string') {
        return 'session.question.ack requires boolean ok & string sessionId';
      }
      if (!p.ok && typeof p.error !== 'string') {
        return 'session.question.ack(ok=false) requires string error';
      }
      return null;

    case 'symbol.manifest.get':
      if (typeof p.sessionId !== 'string' || typeof p.source !== 'string') {
        return 'symbol.manifest.get requires string sessionId & source';
      }
      if (p.workspacePath !== undefined && p.workspacePath !== null && typeof p.workspacePath !== 'string') {
        return 'symbol.manifest.get.workspacePath must be string when present';
      }
      return null;

    case 'symbol.manifest.data':
      if (p.ok !== undefined && typeof p.ok !== 'boolean') {
        return 'symbol.manifest.data.ok must be boolean when present';
      }
      if (p.sessionId !== undefined && typeof p.sessionId !== 'string') {
        return 'symbol.manifest.data.sessionId must be string when present';
      }
      if (p.source !== undefined && typeof p.source !== 'string') {
        return 'symbol.manifest.data.source must be string when present';
      }
      if (p.workspacePath !== undefined && typeof p.workspacePath !== 'string') {
        return 'symbol.manifest.data.workspacePath must be string when present';
      }
      if (p.fetchedAt !== undefined && p.fetchedAt !== null && typeof p.fetchedAt !== 'number') {
        return 'symbol.manifest.data.fetchedAt must be number|null when present';
      }
      for (const listKey of ['commands', 'skills']) {
        if (p[listKey] !== undefined) {
          if (!Array.isArray(p[listKey])) {
            return `symbol.manifest.data.${listKey} must be array when present`;
          }
          for (const entry of p[listKey]) {
            if (!isPlainObject(entry) || typeof entry.name !== 'string') {
              return `symbol.manifest.data.${listKey} items must be objects with string name`;
            }
            if (entry.description !== undefined && entry.description !== null && typeof entry.description !== 'string') {
              return `symbol.manifest.data.${listKey} item description must be string|null when present`;
            }
          }
        }
      }
      if (p.files !== undefined) {
        if (!Array.isArray(p.files)) {
          return 'symbol.manifest.data.files must be array when present';
        }
        for (const f of p.files) {
          if (typeof f !== 'string') {
            return 'symbol.manifest.data.files entries must be strings';
          }
        }
      }
      return null;

    case 'quick.command':
      if (!['continue', 'start_plan', 'report_progress'].includes(p.commandKey)) {
        return `quick.command invalid commandKey: ${p.commandKey}`;
      }
      return null;

    case 'quota.data':
      if (typeof p.available !== 'boolean') return 'quota.data.available must be boolean';
      if (isPlainObject(p.dshQuota)) {
        for (const balKey of ['cnyBalance', 'usdBalance', 'bonusBalance']) {
          const val = p.dshQuota[balKey];
          if (val !== undefined && val !== null && typeof val !== 'string') {
            return `quota.data.dshQuota.${balKey} MUST be string|null (got ${typeof val})`;
          }
        }
      }
      return null;

    case 'metrics.data':
      if (typeof p.enabled !== 'boolean') return 'metrics.data.enabled must be boolean';
      return null;

    case 'artifact.data':
      if (typeof p.ok !== 'boolean' || typeof p.artifactId !== 'string') {
        return 'artifact.data requires boolean ok & string artifactId';
      }
      if (
        p.canDownloadFile !== undefined &&
        typeof p.canDownloadFile !== 'boolean'
      ) {
        return 'artifact.data.canDownloadFile must be boolean when present';
      }
      return null;

    case 'artifact.chunk':
      if (
        typeof p.transferId !== 'string' ||
        typeof p.chunkIndex !== 'number' ||
        typeof p.totalChunks !== 'number' ||
        typeof p.base64Chunk !== 'string'
      ) {
        return 'artifact.chunk missing required chunk fields';
      }
      return null;

    case 'upload.chunk':
      if (
        typeof p.uploadId !== 'string' ||
        typeof p.chunkIndex !== 'number' ||
        typeof p.totalChunks !== 'number' ||
        typeof p.base64Chunk !== 'string'
      ) {
        return 'upload.chunk missing required chunk fields';
      }
      return null;

    case 'event.notify':
      if (typeof p.notifyId !== 'string' || typeof p.category !== 'string' || typeof p.title !== 'string') {
        return 'event.notify requires notifyId, category, title';
      }
      return null;

    case 'approval.pending':
      if (typeof p.approvalId !== 'string' || typeof p.ts !== 'number') {
        return 'approval.pending requires approvalId & numeric ts';
      }
      return null;

    case 'approval.list':
      if (!Array.isArray(p.approvals)) return 'approval.list.approvals must be array';
      for (const item of p.approvals) {
        if (!item || typeof item.approvalId !== 'string') {
          return 'approval.list item missing approvalId';
        }
        if (typeof item.ts !== 'number' && typeof item.createdAt !== 'number') {
          return `approval.list item "${item.approvalId}" requires either ts or createdAt`;
        }
      }
      return null;

    case 'approval.respond':
      if (!['approve', 'reject'].includes(p.decision) || typeof p.pinVerified !== 'boolean') {
        return 'approval.respond requires decision(approve|reject) & boolean pinVerified';
      }
      return null;

    case 'approval.ack':
      if (typeof p.ok !== 'boolean' || typeof p.approvalId !== 'string') {
        return 'approval.ack requires boolean ok & string approvalId';
      }
      return null;

    default:
      if (isOutbound && !isPlainObject(p)) return 'Outbound payload must be object';
      return null;
  }
}
