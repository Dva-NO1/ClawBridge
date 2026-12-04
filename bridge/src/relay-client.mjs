/**
 * ClawBridge WSS Relay Client
 *
 * Features:
 *   - Protocol v=1 strict envelope validation (explicit error on version mismatch)
 *   - TLS connection to configurable relayUrl
 *   - Exponential backoff reconnect (1s -> 60s cap)
 *   - Instant reconnect on hibernation wake-up (PowerMonitor) + 20s ping / 8s pong health probe
 *   - Automatic 6-digit pairing code request & rotation when unpaired
 */

import { EventEmitter } from 'node:events';
import crypto from 'node:crypto';
import os from 'node:os';
import WebSocket from 'ws';
import fs from 'node:fs';
import { logger } from './logger.mjs';
import { resilientLookup } from './dns-resolver.mjs';
import {
  getPairingFilePath,
  isIpv4RelayUrl,
  isPlaceholderRelayUrl,
  normalizeRelayUrlInput,
  saveConfig,
  writePairingCodeInfo,
  writeRuntimeStatus,
} from './claw-config.mjs';
import { PROTOCOL_VERSION, parseAndValidateEnvelope, serializeEnvelope } from './transport-router.mjs';

export { PROTOCOL_VERSION };

const PING_INTERVAL_MS = 20_000;
const PONG_TIMEOUT_MS = 8_000;
const BACKOFF_INITIAL_MS = 1_000;
const BACKOFF_MAX_MS = 60_000;

export class RelayClient extends EventEmitter {
  constructor(config, powerMonitor) {
    super();
    this.config = config;
    this.powerMonitor = powerMonitor;

    this.ws = null;
    this.running = false;
    this.manualPaused = false;
    this.lanPaused = false;
    this.connected = false;
    this.authenticated = false;
    this.paired = false;
    this.peerOnline = false;
    this.pairedDeviceName = this._loadSavedPairedName();
    // Multi-phone peer table (key = phoneId):
    // phoneId -> { phoneId, pairId, deviceName, online, pairedAt, lastSeenAt }
    this.peers = new Map();
    this.lastRttMs = null;
    this.currentPairingCode = null;
    this.pairingExpiresAt = 0;

    this.backoffMs = BACKOFF_INITIAL_MS;
    this.reconnectTimer = null;
    this.pingTimer = null;
    this.pongDeadlineTimer = null;
    this.pairRenewTimer = null;

    if (this.powerMonitor) {
      this.powerMonitor.on('resume', ({ source }) => {
        if (!this.manualPaused && !this.lanPaused) {
          this.forceReconnectNow(`wake:${source}`);
        }
      });
    }
  }

  _recomputePeerState() {
    this.paired = this.peers.size > 0;
    let anyOnline = false;
    const names = [];
    for (const p of this.peers.values()) {
      if (p.online) anyOnline = true;
      names.push(p.deviceName || p.phoneId);
    }
    this.peerOnline = anyOnline;
    if (names.length > 0) {
      this.pairedDeviceName = names.join(', ');
    } else if (!this.paired) {
      this.pairedDeviceName = '';
    }
  }

  _markAllPeersOffline() {
    for (const p of this.peers.values()) {
      p.online = false;
    }
    this._recomputePeerState();
  }

  getPeersSnapshot() {
    return [...this.peers.values()].map((p) => ({ ...p }));
  }

  isPhoneOnline(phoneId) {
    const pid = String(phoneId || '').trim();
    return Boolean(pid && this.peers.get(pid)?.online);
  }

  hasPairedPhone(phoneId) {
    const pid = String(phoneId || '').trim();
    return Boolean(pid && this.peers.has(pid));
  }

  getPairIdForPhone(phoneId) {
    const pid = String(phoneId || '').trim();
    return (pid && this.peers.get(pid)?.pairId) || '';
  }

  _getSinglePeerIdFallback() {
    if (this.peers.size === 1) {
      return this.peers.keys().next().value || '';
    }
    return '';
  }

  _loadSavedPairedName() {
    try {
      const p = getPairingFilePath();
      if (fs.existsSync(p)) {
        const d = JSON.parse(fs.readFileSync(p, 'utf-8'));
        if (Array.isArray(d?.peers) && d.peers.length > 0) {
          return d.peers.map((x) => x.deviceName || x.phoneId).filter(Boolean).join(', ');
        }
        if (d?.paired && d?.deviceName) return String(d.deviceName);
      }
    } catch { /* ignore */ }
    return '';
  }

  start() {
    this.lanPaused = false;
    this.manualPaused = false;
    if (this.running) {
      if (!this.ws && !this.reconnectTimer) this._connect();
      return;
    }
    this.running = true;
    this.backoffMs = BACKOFF_INITIAL_MS;
    this._connect();
  }

  pauseForLanMode() {
    this.lanPaused = true;
    this.running = false;
    this._clearTimers();
    if (this.ws) {
      const old = this.ws;
      this.ws = null;
      try {
        old.close(1000, 'switched_to_lan');
      } catch { /* ignore */ }
    }
    this.connected = false;
    this.authenticated = false;
    this._markAllPeersOffline();
  }

  resumeFromLanMode() {
    this.lanPaused = false;
    if (!this.manualPaused) {
      this.start();
    } else {
      this._syncStatus();
    }
  }

  connectManually() {
    logger.info('RelayClient', 'Manual CONNECT triggered from Desktop UI');
    this.manualPaused = false;
    this.running = true;
    this.backoffMs = BACKOFF_INITIAL_MS;
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    if (!this.ws) {
      this._connect();
    }
    this._syncStatus();
  }

  disconnectManually() {
    logger.info('RelayClient', 'Manual DISCONNECT triggered from Desktop UI');
    this.manualPaused = true;
    this.running = false;
    this._clearTimers();
    if (this.ws) {
      const old = this.ws;
      this.ws = null;
      try {
        old.close(1000, 'manual_disconnect');
      } catch { /* ignore */ }
    }
    this.connected = false;
    this.authenticated = false;
    this._markAllPeersOffline();
    this._syncStatus();
    this.emit('disconnected', { code: 1000, reason: 'manual_disconnect' });
  }

  updateRelayConfigLive(newRelayUrl, trustSelfSigned) {
    const normalized = normalizeRelayUrlInput(newRelayUrl);
    if (!normalized) return;
    const urlChanged = normalized !== this.config.relayUrl;
    this.config.relayUrl = normalized;
    if (typeof trustSelfSigned === 'boolean') {
      this.config.trustSelfSigned = trustSelfSigned;
    } else if (isIpv4RelayUrl(normalized)) {
      // Auto-enable self-signed TLS compatibility when user configures a bare VPS IPv4 address
      this.config.trustSelfSigned = true;
    }
    if (urlChanged) {
      logger.info('RelayClient', `Relay URL updated via Desktop UI -> ${normalized}; resetting token for re-pairing`);
      this.config.deviceId = crypto.randomUUID();
      this.config.deviceToken = '';
      this.config.lastBoundRelayUrl = normalized;
      this.peers.clear();
      this.paired = false;
      this.peerOnline = false;
      this.pairedDeviceName = '';
      this.currentPairingCode = null;
    }
    if (!this.config._ephemeral) {
      saveConfig(this.config);
    }
    if (!this.lanPaused) {
      this.manualPaused = false;
      this.running = true;
      this.forceReconnectNow('relay_config_changed');
    }
  }

  unpairAndRequestNewCode(targetPhoneId = null) {
    if (this.ws && this.ws.readyState === WebSocket.OPEN && this.authenticated) {
      const pid = typeof targetPhoneId === 'string' ? targetPhoneId.trim() : '';
      if (pid) {
        this.sendEnvelope('pair.unpair', { phoneDeviceId: pid });
        this.peers.delete(pid);
        this._recomputePeerState();
        this.emit('unpaired', { phoneId: pid, reason: 'bridge_unpaired' });
      } else {
        this.sendEnvelope('pair.unpair', {});
        this.peers.clear();
        this._recomputePeerState();
        this.emit('unpaired', { phoneId: null, reason: 'bridge_unpaired' });
      }
      setTimeout(() => {
        if (this.authenticated && !this.paired) {
          this.requestNewPairingCode();
        }
      }, 300);
      this._syncStatus();
      return true;
    }
    return false;
  }

  stop() {
    this.running = false;
    this._clearTimers();
    if (this.ws) {
      try {
        this.ws.close(1000, 'bridge_shutdown');
      } catch { /* ignore */ }
      this.ws = null;
    }
    this.connected = false;
    this.authenticated = false;
    this._syncStatus();
  }

  /**
   * Immediately tear down any stale socket, reset backoff to 1s, and reconnect.
   * Invoked on hibernation wake-up so Bridge recovers well within 1 minute.
   */
  forceReconnectNow(reason = 'manual') {
    if (!this.running) return;
    logger.info('RelayClient', `Forcing immediate reconnect (${reason})`);
    this.backoffMs = BACKOFF_INITIAL_MS;
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    this._clearSocketTimers();
    if (this.ws) {
      const old = this.ws;
      this.ws = null;
      try {
        old.terminate();
      } catch { /* ignore */ }
    }
    this.connected = false;
    this.authenticated = false;
    this._syncStatus();
    // Small 300ms settle delay on wake so OS network stack can rebind routes, then 1s->2s->4s retry
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this._connect();
    }, 300);
    this.reconnectTimer.unref?.();
  }

  requestNewPairingCode() {
    if (!this.authenticated || !this.ws || this.ws.readyState !== WebSocket.OPEN) {
      logger.warn('RelayClient', 'Cannot request pairing code while disconnected');
      return false;
    }
    this.sendEnvelope('pair.code.create', {});
    return true;
  }

  sendEnvelope(type, payload = {}, reqId = crypto.randomUUID(), route = null) {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) {
      return false;
    }
    let normalizedRoute = null;
    if (typeof route === 'string' && route.trim()) {
      const pid = route.trim();
      const pairId = this.peers.get(pid)?.pairId || '';
      normalizedRoute = { phoneId: pid, ...(pairId ? { pairId } : {}) };
    } else if (route && typeof route === 'object') {
      const pid = typeof route.phoneId === 'string' ? route.phoneId.trim() : '';
      const pairId =
        (typeof route.pairId === 'string' ? route.pairId.trim() : '') || (pid ? this.peers.get(pid)?.pairId || '' : '');
      if (pid || pairId) {
        normalizedRoute = {
          ...(pid ? { phoneId: pid } : {}),
          ...(pairId ? { pairId } : {}),
        };
      }
    }
    this.ws.send(serializeEnvelope(type, payload, reqId, normalizedRoute));
    return true;
  }

  _connect() {
    if (!this.running || this.ws) return;

    const url = normalizeRelayUrlInput(this.config.relayUrl);
    if (isPlaceholderRelayUrl(url)) {
      this.connected = false;
      this.authenticated = false;
      this.peerOnline = false;
      this._syncStatus();
      return;
    }
    if (!url || (!url.startsWith('wss://') && !url.startsWith('ws://'))) {
      logger.error('RelayClient', `Invalid relayUrl "${url}" (must start with wss://)`);
      this._scheduleReconnect();
      return;
    }

    if (url.startsWith('ws://') && !url.includes('127.0.0.1') && !url.includes('localhost')) {
      logger.error('RelayClient', 'Security policy blocks plaintext ws:// to non-loopback hosts; use wss://');
      this._scheduleReconnect();
      return;
    }

    logger.info('RelayClient', `Connecting to ${url} ...`);
    let ws;
    try {
      ws = new WebSocket(url, {
        handshakeTimeout: 10_000,
        rejectUnauthorized: !this.config.trustSelfSigned,
        lookup: resilientLookup,
      });
    } catch (err) {
      logger.error('RelayClient', `WebSocket init failed: ${err.message}`);
      this._scheduleReconnect();
      return;
    }

    this.ws = ws;

    ws.on('open', () => {
      if (this.ws !== ws) return;
      this.connected = true;
      this.backoffMs = BACKOFF_INITIAL_MS;
      logger.info('RelayClient', 'WSS socket open; sending hello');

      this.sendEnvelope('hello', {
        role: 'bridge',
        deviceId: this.config.deviceId,
        deviceToken: this.config.deviceToken || '',
        deviceName: os.hostname() || 'RenderLaptop',
        appVersion: '1.0.0',
      });

      this._startPingLoop();
      this._syncStatus();
    });

    ws.on('pong', () => {
      if (this.ws !== ws) return;
      this._clearPongDeadline();
    });

    ws.on('message', (data, isBinary) => {
      if (this.ws !== ws || isBinary) return;
      this._handleFrame(data.toString('utf-8'));
    });

    ws.on('close', (code, reasonBuf) => {
      if (this.ws !== ws) return;
      const reason = reasonBuf ? reasonBuf.toString('utf-8') : '';
      logger.warn('RelayClient', `Disconnected from relay (code=${code}, reason=${reason || 'none'})`);
      this.ws = null;
      this.connected = false;
      this.authenticated = false;
      this._markAllPeersOffline();
      this._clearSocketTimers();
      this._syncStatus();
      this.emit('disconnected', { code, reason });
      this._scheduleReconnect();
    });

    ws.on('error', (err) => {
      if (this.ws !== ws) return;
      logger.warn('RelayClient', `Socket error: ${err.message}`);
    });
  }

  _handleFrame(rawText) {
    const parsed = parseAndValidateEnvelope(rawText);
    if (!parsed.ok) {
      if (parsed.reason === 'version_mismatch') {
        logger.error('RelayClient', parsed.errorFrame.payload.message);
        this.sendEnvelope(
          parsed.errorFrame.type,
          parsed.errorFrame.payload,
          parsed.errorFrame.reqId
        );
        this.emit('protocol.error', {
          expectedVersion: PROTOCOL_VERSION,
          receivedVersion: parsed.receivedVersion,
        });
      } else {
        logger.warn('RelayClient', `Ignored invalid frame (${parsed.reason})`);
      }
      return;
    }

    const { type, reqId, ts, payload, route } = parsed.envelope;

    if (type === 'pong') {
      this._clearPongDeadline();
      if (typeof payload.clientTs === 'number') {
        this.lastRttMs = Math.max(0, Date.now() - payload.clientTs);
      }
      if (Array.isArray(payload.onlinePhoneIds)) {
        const onlineSet = new Set(payload.onlinePhoneIds);
        for (const [pid, p] of this.peers.entries()) {
          p.online = onlineSet.has(pid);
        }
        this._recomputePeerState();
      } else if (typeof payload.peerOnline === 'boolean') {
        if (this.peers.size === 1) {
          for (const p of this.peers.values()) p.online = payload.peerOnline;
          this._recomputePeerState();
        } else {
          this.peerOnline = payload.peerOnline;
        }
      }
      this._syncStatus();
      return;
    }

    if (type === 'hello.ack') {
      this.authenticated = true;

      if (Array.isArray(payload.peers)) {
        const nextPeers = new Map();
        for (const p of payload.peers) {
          const pid = String(p?.phoneDeviceId || p?.phoneId || '').trim();
          if (!pid) continue;
          const prev = this.peers.get(pid);
          nextPeers.set(pid, {
            phoneId: pid,
            pairId: String(p?.pairId || prev?.pairId || ''),
            deviceName: String(p?.deviceName || prev?.deviceName || pid),
            online: Boolean(p?.online),
            pairedAt: Number(p?.pairedAt || prev?.pairedAt || Date.now()),
            lastSeenAt: p?.online ? Date.now() : prev?.lastSeenAt || 0,
          });
        }
        this.peers = nextPeers;
        this._recomputePeerState();
      } else if (payload.paired && payload.peerDeviceId) {
        // Backward compatibility with legacy single-pair relay
        const pid = String(payload.peerDeviceId).trim();
        const prev = this.peers.get(pid);
        this.peers = new Map([
          [
            pid,
            {
              phoneId: pid,
              pairId: String(payload.pairId || prev?.pairId || ''),
              deviceName: prev?.deviceName || this.pairedDeviceName || pid,
              online: Boolean(payload.peerOnline),
              pairedAt: prev?.pairedAt || Date.now(),
              lastSeenAt: payload.peerOnline ? Date.now() : prev?.lastSeenAt || 0,
            },
          ],
        ]);
        this._recomputePeerState();
      } else {
        this.peers.clear();
        this.paired = Boolean(payload.paired);
        this.peerOnline = Boolean(payload.peerOnline);
      }

      if (typeof payload.issuedToken === 'string' && payload.issuedToken) {
        this.config.deviceToken = payload.issuedToken;
        this.config.lastBoundRelayUrl = this.config.relayUrl;
        if (!this.config._ephemeral) {
          saveConfig(this.config);
        }
        logger.info('RelayClient', 'Saved newly issued deviceToken to local config (redacted)');
      }

      logger.info('RelayClient', 'Authenticated with relay', {
        paired: this.paired,
        pairedCount: this.peers.size,
        peerOnline: this.peerOnline,
      });

      if (!this.paired) {
        this.requestNewPairingCode();
      } else {
        this.currentPairingCode = null;
        this.pairingExpiresAt = 0;
      }

      this._syncStatus();
      this.emit('authenticated', {
        paired: this.paired,
        peerOnline: this.peerOnline,
        peers: this.getPeersSnapshot(),
      });
      return;
    }

    if (type === 'hello.error') {
      logger.error('RelayClient', `Hello rejected: ${payload.code} - ${payload.message}`);
      // If relay wiped state or user pointed to a fresh relay where deviceId had another token, rotate deviceId & re-enroll
      if (payload.code === 'invalid_token') {
        logger.warn('RelayClient', 'Token rejected by relay; rotating deviceId for clean re-pairing');
        this.config.deviceId = crypto.randomUUID();
        this.config.deviceToken = '';
        if (!this.config._ephemeral) {
          saveConfig(this.config);
        }
      }
      return;
    }

    if (type === 'pair.code.created') {
      this.currentPairingCode = payload.code;
      this.pairingExpiresAt = payload.expiresAt;
      if (!this.config._ephemeral) {
        writePairingCodeInfo({
          code: payload.code,
          expiresAt: payload.expiresAt,
          expiresAtIso: new Date(payload.expiresAt).toISOString(),
          relayUrl: this.config.relayUrl,
          paired: this.paired,
          deviceName: this.pairedDeviceName || null,
          peers: this.getPeersSnapshot(),
        });
      }
      logger.info(
        'Pairing',
        `=== 6位配对码: ${payload.code} (10分钟内有效，至 ${new Date(payload.expiresAt).toLocaleTimeString()}) ===`
      );
      this._schedulePairCodeRenewal(payload.expiresAt);
      this._syncStatus();
      this.emit('pair.code', { code: payload.code, expiresAt: payload.expiresAt });
      return;
    }

    if (type === 'pair.result') {
      if (payload.success) {
        const phoneId = String(payload.phoneDeviceId || payload.phoneId || '').trim();
        const deviceName = payload.deviceName || phoneId || '已绑定手机';
        if (phoneId) {
          this.peers.set(phoneId, {
            phoneId,
            pairId: String(payload.pairId || ''),
            deviceName,
            online: payload.phoneOnline !== false,
            pairedAt: Date.now(),
            lastSeenAt: Date.now(),
          });
        }
        this._recomputePeerState();
        this.paired = true;
        this.currentPairingCode = null;
        this.pairingExpiresAt = 0;
        if (this.pairRenewTimer) {
          clearTimeout(this.pairRenewTimer);
          this.pairRenewTimer = null;
        }
        if (!this.config._ephemeral) {
          writePairingCodeInfo({
            code: null,
            paired: true,
            pairId: payload.pairId,
            phoneDeviceId: phoneId,
            deviceName,
            pairedAt: new Date().toISOString(),
            relayUrl: this.config.relayUrl,
            peers: this.getPeersSnapshot(),
          });
        }
        logger.info('Pairing', `Successfully paired with phone "${deviceName}" (total WAN peers: ${this.peers.size})!`);
        this._syncStatus();
        this.emit('paired', { ...payload, phoneId, deviceName });
      }
      return;
    }

    if (type === 'pair.unpaired') {
      const targetPhoneId = String(payload.phoneDeviceId || payload.phoneId || '').trim();
      const targetPairId = String(payload.pairId || '').trim();
      if (targetPhoneId) {
        this.peers.delete(targetPhoneId);
      } else if (targetPairId) {
        for (const [pid, p] of this.peers.entries()) {
          if (p.pairId === targetPairId) this.peers.delete(pid);
        }
      } else if (Array.isArray(payload.removedPhoneIds)) {
        for (const pid of payload.removedPhoneIds) this.peers.delete(pid);
      } else if (!payload.ok) {
        this.peers.clear();
      }
      this._recomputePeerState();
      logger.warn(
        'Pairing',
        `Pair unbound (${payload.reason || 'unpaired'}, phoneId=${targetPhoneId || 'all'}, remaining=${this.peers.size})`
      );
      if (this.peers.size === 0) {
        this.requestNewPairingCode();
      }
      this._syncStatus();
      this.emit('unpaired', {
        phoneId: targetPhoneId || null,
        pairId: targetPairId || null,
        reason: payload.reason || 'unpaired',
      });
      return;
    }

    if (type === 'presence') {
      const phoneId = String(payload.peerDeviceId || payload.phoneId || '').trim();
      const isOnline = Boolean(payload.online);
      let deviceName = String(payload.deviceName || '').trim();
      let pairId = String(payload.pairId || '').trim();

      if (phoneId) {
        const prev = this.peers.get(phoneId);
        deviceName = deviceName || prev?.deviceName || phoneId;
        pairId = pairId || prev?.pairId || '';
        this.peers.set(phoneId, {
          phoneId,
          pairId,
          deviceName,
          online: isOnline,
          pairedAt: prev?.pairedAt || Date.now(),
          lastSeenAt: Date.now(),
        });
        this._recomputePeerState();
      } else {
        this.peerOnline = isOnline;
      }

      logger.info('Presence', `Phone "${deviceName || phoneId || 'unknown'}" is now ${isOnline ? 'ONLINE' : 'OFFLINE'} (online WAN peers: ${[...this.peers.values()].filter((p) => p.online).length})`);
      this._syncStatus();
      this.emit('presence', {
        ...payload,
        phoneId,
        pairId,
        deviceName,
        online: isOnline,
        anyPeerOnline: this.peerOnline,
      });
      return;
    }

    if (type === 'protocol.error') {
      logger.error('RelayClient', `Relay reported protocol.error: ${payload.code} - ${payload.message}`);
      this.emit('protocol.error', payload);
      return;
    }

    // Dispatch business messages with source phoneId / pairId context from Relay `_route`
    const phoneId = route?.phoneId || this._getSinglePeerIdFallback();
    const pairId = route?.pairId || (phoneId ? this.peers.get(phoneId)?.pairId || '' : '');
    if (phoneId) {
      const prev = this.peers.get(phoneId);
      if (prev) {
        prev.online = true;
        prev.lastSeenAt = Date.now();
        if (pairId && !prev.pairId) prev.pairId = pairId;
      } else {
        this.peers.set(phoneId, {
          phoneId,
          pairId,
          deviceName: phoneId,
          online: true,
          pairedAt: Date.now(),
          lastSeenAt: Date.now(),
        });
      }
      this._recomputePeerState();
    }
    this.emit('message', {
      type,
      reqId,
      ts,
      payload,
      phoneId,
      pairId,
      ...(route ? { route } : {}),
    });
  }

  _startPingLoop() {
    this._clearSocketTimers();
    this.pingTimer = setInterval(() => {
      if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return;
      this._clearPongDeadline();
      this.pongDeadlineTimer = setTimeout(() => {
        logger.warn('RelayClient', `Heartbeat pong timeout (${PONG_TIMEOUT_MS}ms); terminating dead socket to recover`);
        if (this.ws) {
          try {
            this.ws.terminate();
          } catch { /* ignore */ }
        }
      }, PONG_TIMEOUT_MS);
      this.pongDeadlineTimer.unref?.();

      try {
        this.ws.ping();
      } catch { /* ignore */ }
      this.sendEnvelope('ping', {});
    }, PING_INTERVAL_MS);
    this.pingTimer.unref?.();
  }

  _schedulePairCodeRenewal(expiresAt) {
    if (this.pairRenewTimer) clearTimeout(this.pairRenewTimer);
    const waitMs = Math.max(5_000, expiresAt - Date.now() - 5_000);
    this.pairRenewTimer = setTimeout(() => {
      this.pairRenewTimer = null;
      if (this.running && this.authenticated && !this.paired) {
        logger.info('Pairing', 'Previous pairing code expired while still unpaired; generating a fresh 6-digit code');
        this.requestNewPairingCode();
      } else if (this.currentPairingCode && Date.now() >= this.pairingExpiresAt - 6_000) {
        // Clear expired add-device code once TTL elapses when already paired
        this.currentPairingCode = null;
        this.pairingExpiresAt = 0;
        this._syncStatus();
      }
    }, waitMs);
    this.pairRenewTimer.unref?.();
  }

  _clearPongDeadline() {
    if (this.pongDeadlineTimer) {
      clearTimeout(this.pongDeadlineTimer);
      this.pongDeadlineTimer = null;
    }
  }

  _clearSocketTimers() {
    if (this.pingTimer) {
      clearInterval(this.pingTimer);
      this.pingTimer = null;
    }
    this._clearPongDeadline();
    if (this.pairRenewTimer) {
      clearTimeout(this.pairRenewTimer);
      this.pairRenewTimer = null;
    }
  }

  _clearTimers() {
    this._clearSocketTimers();
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
  }

  _scheduleReconnect() {
    if (!this.running || this.reconnectTimer) return;
    const jitter = 0.85 + Math.random() * 0.3;
    const delayMs = Math.round(Math.min(BACKOFF_MAX_MS, this.backoffMs) * jitter);
    this.backoffMs = Math.min(BACKOFF_MAX_MS, this.backoffMs * 2);
    logger.info('RelayClient', `Reconnecting in ${delayMs}ms...`);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this._connect();
    }, delayMs);
    this.reconnectTimer.unref?.();
  }

  _syncStatus() {
    if (this.config._ephemeral || this.lanPaused) return;
    writeRuntimeStatus({
      pid: process.pid,
      connectionMode: 'wan',
      lanEnabled: false,
      relayUrl: this.config.relayUrl,
      deviceId: this.config.deviceId,
      manualPaused: this.manualPaused,
      connected: this.connected,
      authenticated: this.authenticated,
      paired: this.paired,
      pairedDeviceName: this.pairedDeviceName,
      peerOnline: this.peerOnline,
      lastRttMs: this.lastRttMs,
      pairingCode: this.currentPairingCode,
      pairingExpiresAt: this.pairingExpiresAt || null,
    });
  }
}
