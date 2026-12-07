/**
 * ClawBridge Agent Host Configuration (`%APPDATA%\clawbridge-agent\config.json`)
 *
 * Uses Zero-VPS-Change Protocol v1 Pair Transport over unmodified ClawBridge Relay
 * (configured via `CLAWBRIDGE_AGENT_RELAY_URL` or `config.json`, e.g. `wss://relay.example.com`),
 * completely isolated from mobile `%APPDATA%\clawbridge\config.json`.
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { decodeHostToken } from '../shared/token-codec.mjs';

export function getAgentDataDir() {
  const envDir = (process.env.CLAWBRIDGE_AGENT_DATA_DIR || '').trim();
  if (envDir) return path.resolve(envDir);
  const appData = process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming');
  return path.join(appData, 'clawbridge-agent');
}

export function getDefaultWorkspaceRoot() {
  const envRoot = (process.env.CLAWBRIDGE_AGENT_WORKSPACE_ROOT || '').trim();
  if (envRoot) return path.resolve(envRoot);
  const home = process.env.USERPROFILE || os.homedir();
  return path.join(home, 'Desktop', 'AntigravityProjects');
}

export function detectAntigravityExePath() {
  const home = process.env.USERPROFILE || os.homedir();
  const localAppData = process.env.LOCALAPPDATA || path.join(home, 'AppData', 'Local');
  const candidates = [
    ...new Set(
      [
        (process.env.CLAWBRIDGE_ANTIGRAVITY_EXE || '').trim(),
        path.join(localAppData, 'Programs', 'antigravity', 'Antigravity.exe'),
        path.join(home, 'AppData', 'Local', 'Programs', 'antigravity', 'Antigravity.exe'),
      ].filter(Boolean)
    ),
  ];

  for (const p of candidates) {
    if (fs.existsSync(p)) return p;
  }
  return candidates[0] || 'Antigravity.exe';
}

export function normalizeRelayUrl(raw) {
  let u = String(raw || '').trim().replace(/\/+$/, '');
  if (!u) return '';
  // Strip legacy /agent suffix if present so unmodified Protocol v1 Relay works directly
  u = u.replace(/\/agent(?:\/v1)?$/i, '');
  if (/^https:\/\//i.test(u)) return 'wss://' + u.slice(8);
  if (/^http:\/\//i.test(u)) return 'ws://' + u.slice(7);
  if (/^wss?:\/\//i.test(u)) return u;
  return 'wss://' + u;
}

export function getHostConfigPath(dataDir = getAgentDataDir()) {
  return path.join(dataDir, 'config.json');
}

export function resolveAutoAnswerRecommendedMinutes(onDiskValue, envValue = process.env.CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES) {
  if (envValue !== undefined && String(envValue).trim() !== '') {
    const parsedEnv = Number(String(envValue).trim());
    if (Number.isFinite(parsedEnv) && parsedEnv >= 0) {
      return parsedEnv;
    }
    console.warn(
      `[ClawBridge-Agent] Invalid CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES="${envValue}" (expected finite number >= 0); falling back to 0.`
    );
    return 0;
  }

  if (
    onDiskValue !== undefined &&
    onDiskValue !== null &&
    typeof onDiskValue !== 'boolean' &&
    String(onDiskValue).trim() !== ''
  ) {
    const parsedDisk = Number(onDiskValue);
    if (Number.isFinite(parsedDisk) && parsedDisk >= 0) {
      return parsedDisk;
    }
  }

  return 0;
}

export function loadHostConfig(dataDir = getAgentDataDir()) {
  fs.mkdirSync(dataDir, { recursive: true });
  const cfgPath = getHostConfigPath(dataDir);
  let onDisk = {};
  if (fs.existsSync(cfgPath)) {
    try {
      onDisk = JSON.parse(fs.readFileSync(cfgPath, 'utf-8')) || {};
    } catch {
      onDisk = {};
    }
  }

  let hostTokenStr = String(
    process.env.CLAWBRIDGE_AGENT_HOST_TOKEN || onDisk.hostToken || ''
  ).trim();
  let decodedHost = null;
  if (hostTokenStr.startsWith('cbhost1_')) {
    try {
      decodedHost = decodeHostToken(hostTokenStr);
    } catch {
      decodedHost = null;
    }
  }

  const merged = {
    relayUrl: normalizeRelayUrl(
      process.env.CLAWBRIDGE_AGENT_RELAY_URL || onDisk.relayUrl || ''
    ),
    hostToken: hostTokenStr,
    hostDeviceId: decodedHost?.hostDeviceId || String(onDisk.hostDeviceId || '').trim(),
    hostDeviceToken: decodedHost?.hostDeviceToken || String(onDisk.hostDeviceToken || '').trim(),
    callerDeviceId: String(onDisk.callerDeviceId || '').trim(),
    callerSecretSha256:
      decodedHost?.callerSecretSha256 || String(onDisk.callerSecretSha256 || '').trim().toLowerCase(),
    trustSelfSigned:
      process.env.CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED === '1'
        ? true
        : Boolean(onDisk.trustSelfSigned),
    workspaceRootDir: path.resolve(
      process.env.CLAWBRIDGE_AGENT_WORKSPACE_ROOT ||
        onDisk.workspaceRootDir ||
        getDefaultWorkspaceRoot()
    ),
    antigravityExePath:
      (process.env.CLAWBRIDGE_ANTIGRAVITY_EXE || '').trim() ||
      onDisk.antigravityExePath ||
      detectAntigravityExePath(),
    launchTimeoutMs: Number(onDisk.launchTimeoutMs || 45_000),
    maxTaskRuntimeMs: Number(onDisk.maxTaskRuntimeMs || 2 * 60 * 60 * 1000),
    autoAnswerRecommendedMinutes: resolveAutoAnswerRecommendedMinutes(
      onDisk.autoAnswerRecommendedMinutes
    ),
  };

  if (!fs.existsSync(cfgPath)) {
    saveHostConfig(merged, dataDir);
  }
  return merged;
}

export function saveHostConfig(cfg, dataDir = getAgentDataDir()) {
  fs.mkdirSync(dataDir, { recursive: true });
  const cfgPath = getHostConfigPath(dataDir);
  const tmp = `${cfgPath}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(cfg, null, 2), 'utf-8');
  fs.renameSync(tmp, cfgPath);
}
