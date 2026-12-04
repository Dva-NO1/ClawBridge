/**
 * Transport-Agnostic Protocol v1 Envelope Validator & Dual-Standby Smart Router
 *
 * Desktop Bridge keeps BOTH channels open simultaneously by default:
 *   1. `LanServer` listening on `ws://0.0.0.0:18791` + UDP `18792` discovery
 *   2. `RelayClient` connected outbound to WAN `relayUrl` (if configured)
 *
 * The mobile phone freely decides whether to connect via LAN Direct or WAN Relay without
 * requiring any manual mode toggle on the PC!
 */

import { EventEmitter } from 'node:events';
import crypto from 'node:crypto';
import { logger } from './logger.mjs';
import { saveConfig, writeRuntimeStatus } from './claw-config.mjs';

export const PROTOCOL_VERSION = 1;

export function serializeEnvelope(type, payload = {}, reqId = crypto.randomUUID(), route = null) {
  const env = {
    v: PROTOCOL_VERSION,
    type,
    reqId,
    ts: Date.now(),
    payload,
  };
  if (route && typeof route === 'object') {
    const phoneId = typeof route.phoneId === 'string' ? route.phoneId.trim() : '';
    const pairId = typeof route.pairId === 'string' ? route.pairId.trim() : '';
    if (phoneId || pairId) {
      env._route = {
        ...(phoneId ? { phoneId } : {}),
        ...(pairId ? { pairId } : {}),
      };
    }
  }
  return JSON.stringify(env);
}

export function parseAndValidateEnvelope(rawText) {
  let msg;
  try {
    msg = JSON.parse(rawText);
  } catch {
    return {
      ok: false,
      reason: 'invalid_json',
      errorFrame: {
        type: 'protocol.error',
        reqId: crypto.randomUUID(),
        payload: {
          code: 'invalid_json',
          message: 'Malformed JSON frame',
        },
      },
    };
  }

  if (!msg || typeof msg !== 'object') {
    return {
      ok: false,
      reason: 'invalid_envelope',
      errorFrame: {
        type: 'protocol.error',
        reqId: crypto.randomUUID(),
        payload: {
          code: 'invalid_envelope',
          message: 'Envelope must be a JSON object',
        },
      },
    };
  }

  const reqId = typeof msg.reqId === 'string' && msg.reqId ? msg.reqId : crypto.randomUUID();

  if (msg.v !== PROTOCOL_VERSION) {
    const errMsg = `Protocol version mismatch: bridge expects v=${PROTOCOL_VERSION}, received v=${String(msg.v)}`;
    return {
      ok: false,
      reason: 'version_mismatch',
      receivedVersion: msg.v ?? null,
      errorFrame: {
        type: 'protocol.error',
        reqId,
        payload: {
          code: 'version_mismatch',
          message: errMsg,
          expectedVersion: PROTOCOL_VERSION,
          receivedVersion: msg.v ?? null,
        },
      },
    };
  }

  const type = typeof msg.type === 'string' ? msg.type.trim() : '';
  if (!type) {
    return {
      ok: false,
      reason: 'missing_type',
      errorFrame: {
        type: 'protocol.error',
        reqId,
        payload: {
          code: 'missing_type',
          message: 'Envelope missing message type',
        },
      },
    };
  }

  const payload = msg.payload && typeof msg.payload === 'object' ? msg.payload : {};
  const ts = typeof msg.ts === 'number' ? msg.ts : Date.now();
  let route = null;
  if (msg._route && typeof msg._route === 'object') {
    const phoneId = typeof msg._route.phoneId === 'string' ? msg._route.phoneId.trim() : '';
    const pairId = typeof msg._route.pairId === 'string' ? msg._route.pairId.trim() : '';
    if (phoneId || pairId) {
      route = { phoneId, pairId };
    }
  }

  return {
    ok: true,
    envelope: {
      v: PROTOCOL_VERSION,
      type,
      reqId,
      ts,
      payload,
      ...(route ? { route } : {}),
    },
  };
}

/**
 * Dual-Standby Multi-Phone Router between `LanServer` (LAN Direct) and `RelayClient` (WAN Relay).
 * Both listeners stay open on the PC and track every paired/connected phone independently by `phoneId`.
 * One phone may use LAN Direct while another simultaneously uses WAN Relay without interfering.
 */
export class BridgeTransportRouter extends EventEmitter {
  constructor({ config, relayClient, lanServer }) {
    super();
    this.config = config;
    this.relayClient = relayClient;
    this.lanServer = lanServer;
    this.peerConnectionMode = '';
    // Legacy single-phone fallback preference (used only when no phoneId table entry exists)
    this.preferredOutbound = 'lan';

    // Multi-phone session table: phoneId -> PhoneSessionState
    this.phoneSessions = new Map();

    this._seedKnownPeersFromTransports();
    this._bindTransportEvents();
  }

  _seedKnownPeersFromTransports() {
    if (typeof this.lanServer?.getPeersSnapshot === 'function') {
      for (const peer of this.lanServer.getPeersSnapshot()) {
        if (!peer?.phoneId) continue;
        this._upsertPhoneSession(peer.phoneId, {
          deviceName: peer.deviceName || '',
          lanPaired: true,
          lanOnline: Boolean(peer.online),
          lanIp: peer.ip || '',
        });
      }
    }
    if (typeof this.relayClient?.getPeersSnapshot === 'function') {
      for (const peer of this.relayClient.getPeersSnapshot()) {
        if (!peer?.phoneId) continue;
        this._upsertPhoneSession(peer.phoneId, {
          deviceName: peer.deviceName || '',
          wanPaired: true,
          wanPairId: peer.pairId || '',
          wanOnline: Boolean(peer.online),
        });
      }
    }
    this._recomputePeerMode();
  }

  _upsertPhoneSession(rawPhoneId, patch = {}) {
    const phoneId = String(rawPhoneId || '').trim();
    if (!phoneId) return null;
    const prev = this.phoneSessions.get(phoneId) || {
      phoneId,
      deviceName: '',
      wanPaired: false,
      wanPairId: '',
      wanOnline: false,
      lanPaired: false,
      lanOnline: false,
      lanIp: '',
      preferredChannel: 'lan',
      activeChannel: '',
      lastSeenAt: 0,
    };

    const next = {
      ...prev,
      ...patch,
      phoneId,
      deviceName: patch.deviceName ? String(patch.deviceName) : prev.deviceName,
      wanPairId: patch.wanPairId !== undefined ? String(patch.wanPairId || '') : prev.wanPairId,
      lanIp: patch.lanIp !== undefined ? String(patch.lanIp || '') : prev.lanIp,
    };

    if (next.lanOnline && !next.wanOnline) {
      next.activeChannel = 'lan';
    } else if (next.wanOnline && !next.lanOnline) {
      next.activeChannel = 'wan';
    } else if (next.lanOnline && next.wanOnline) {
      next.activeChannel = next.preferredChannel === 'wan' ? 'wan' : 'lan';
    } else {
      next.activeChannel = '';
    }

    this.phoneSessions.set(phoneId, next);
    return next;
  }

  get mode() {
    const lanOn = Boolean(this.lanServer?.running);
    const wanOn = Boolean(this.relayClient && !this.relayClient.manualPaused && !this.relayClient.lanPaused);
    if (lanOn && wanOn) return 'dual';
    if (lanOn) return 'lan';
    return 'wan';
  }

  get peerOnline() {
    for (const s of this.phoneSessions.values()) {
      if (s.lanOnline || s.wanOnline) return true;
    }
    return Boolean(this.lanServer?.peerOnline || this.relayClient?.peerOnline);
  }

  isPhoneOnline(phoneId) {
    const pid = String(phoneId || '').trim();
    if (!pid) return false;
    const s = this.phoneSessions.get(pid);
    if (s && (s.lanOnline || s.wanOnline)) return true;
    return Boolean(this.lanServer?.isPhoneOnline?.(pid) || this.relayClient?.isPhoneOnline?.(pid));
  }

  getPhoneSession(phoneId) {
    const pid = String(phoneId || '').trim();
    if (!pid) return null;
    const s = this.phoneSessions.get(pid);
    if (!s) return null;
    return {
      ...s,
      online: Boolean(s.lanOnline || s.wanOnline),
    };
  }

  getOnlinePhoneIds() {
    const ids = [];
    for (const [pid, s] of this.phoneSessions.entries()) {
      if (s.lanOnline || s.wanOnline) ids.push(pid);
    }
    return ids;
  }

  getPairedPhoneIds() {
    const ids = [];
    for (const [pid, s] of this.phoneSessions.entries()) {
      if (s.lanPaired || s.wanPaired || s.lanOnline || s.wanOnline) ids.push(pid);
    }
    return ids;
  }

  getPhoneSessionsSnapshot() {
    return [...this.phoneSessions.values()].map((s) => ({
      phoneId: s.phoneId,
      deviceName: s.deviceName || s.phoneId,
      online: Boolean(s.lanOnline || s.wanOnline),
      activeChannel: s.activeChannel || null,
      preferredChannel: s.preferredChannel,
      wanPaired: Boolean(s.wanPaired),
      wanOnline: Boolean(s.wanOnline),
      lanPaired: Boolean(s.lanPaired),
      lanOnline: Boolean(s.lanOnline),
      lanIp: s.lanIp || '',
      lastSeenAt: s.lastSeenAt || 0,
    }));
  }

  /**
   * Unicast an envelope strictly to a single phone (`phoneId`) over whichever channel
   * THAT phone is currently connected on (LAN Direct or WAN Relay).
   * If that phone is offline and `type === 'event.notify'`, buffers into THAT phone's offline queue.
   */
  sendToPhone(phoneId, type, payload = {}, reqId = crypto.randomUUID()) {
    const pid = String(phoneId || '').trim();
    if (!pid) {
      return this.broadcastEnvelope(type, payload, reqId);
    }

    const session = this.phoneSessions.get(pid);
    const lanOnline = Boolean(this.lanServer?.isPhoneOnline?.(pid) || session?.lanOnline);
    const wanOnline = Boolean(this.relayClient?.isPhoneOnline?.(pid) || session?.wanOnline);
    const wanPairId = session?.wanPairId || this.relayClient?.getPairIdForPhone?.(pid) || '';
    const route = { phoneId: pid, ...(wanPairId ? { pairId: wanPairId } : {}) };

    if (lanOnline && !wanOnline) {
      return this.lanServer.sendEnvelope(type, payload, reqId, pid);
    }
    if (wanOnline && !lanOnline) {
      return this.relayClient.sendEnvelope(type, payload, reqId, route);
    }
    if (lanOnline && wanOnline) {
      if ((session?.preferredChannel || 'lan') === 'wan') {
        return this.relayClient.sendEnvelope(type, payload, reqId, route);
      }
      return this.lanServer.sendEnvelope(type, payload, reqId, pid);
    }

    // Target phone is currently offline -> buffer `event.notify` into THAT phone's own offline queue
    if (type === 'event.notify') {
      const wanPaired = Boolean(session?.wanPaired || this.relayClient?.hasPairedPhone?.(pid));
      const lanPaired = Boolean(session?.lanPaired || this.lanServer?.hasPairedPhone?.(pid));
      if (wanPaired && this.relayClient?.connected) {
        return this.relayClient.sendEnvelope(type, payload, reqId, route);
      }
      if (lanPaired && this.lanServer?.running) {
        return this.lanServer.sendEnvelope(type, payload, reqId, pid);
      }
    }
    return false;
  }

  /**
   * Fan-out an envelope to multiple phones (default: all online phones; for `event.notify`,
   * ALL paired phones including offline ones so each pair's offline queue receives it).
   */
  broadcastEnvelope(
    type,
    payload = {},
    reqId = crypto.randomUUID(),
    { includeOfflineNotify = type === 'event.notify', filterPhoneIds = null } = {}
  ) {
    let targets;
    if (Array.isArray(filterPhoneIds)) {
      targets = [...new Set(filterPhoneIds.map((x) => String(x || '').trim()).filter(Boolean))];
    } else if (includeOfflineNotify) {
      targets = this.getPairedPhoneIds();
    } else {
      targets = this.getOnlinePhoneIds();
    }

    if (targets.length > 0) {
      let deliveredAny = false;
      for (const pid of targets) {
        const ok = this.sendToPhone(pid, type, payload, reqId);
        if (ok) deliveredAny = true;
      }
      return deliveredAny;
    }

    // Fallback for legacy single-phone callers before any phoneId has been registered
    const lanOnline = Boolean(this.lanServer?.peerOnline);
    const wanOnline = Boolean(this.relayClient?.peerOnline);

    if (lanOnline && !wanOnline) {
      return this.lanServer.sendEnvelope(type, payload, reqId);
    }
    if (wanOnline && !lanOnline) {
      return this.relayClient.sendEnvelope(type, payload, reqId);
    }
    if (lanOnline && wanOnline) {
      if (this.preferredOutbound === 'wan') {
        return this.relayClient.sendEnvelope(type, payload, reqId);
      }
      return this.lanServer.sendEnvelope(type, payload, reqId);
    }

    let buffered = false;
    if (this.lanServer?.running) {
      buffered = this.lanServer.sendEnvelope(type, payload, reqId) || buffered;
    }
    if (this.relayClient && this.relayClient.connected) {
      buffered = this.relayClient.sendEnvelope(type, payload, reqId) || buffered;
    }
    return buffered;
  }

  /**
   * Backwards-compatible outbound API:
   *   - When `target` is a `phoneId` string or `{ phoneId }`, strictly unicasts to that phone.
   *   - When `target` is omitted, fans out across all applicable phones (`broadcastEnvelope`).
   */
  sendEnvelope(type, payload = {}, reqId = crypto.randomUUID(), target = null) {
    const targetPhoneId =
      typeof target === 'string'
        ? target.trim()
        : target && typeof target === 'object' && typeof target.phoneId === 'string'
          ? target.phoneId.trim()
          : '';
    if (targetPhoneId) {
      return this.sendToPhone(targetPhoneId, type, payload, reqId);
    }
    return this.broadcastEnvelope(type, payload, reqId);
  }

  _recomputePeerMode() {
    let hasLan = false;
    let hasWan = false;
    for (const s of this.phoneSessions.values()) {
      if (s.activeChannel === 'lan') hasLan = true;
      else if (s.activeChannel === 'wan') hasWan = true;
    }

    if (hasLan && hasWan) {
      this.peerConnectionMode = 'dual';
      return;
    }
    if (hasLan) {
      this.peerConnectionMode = 'lan';
      this.preferredOutbound = 'lan';
      return;
    }
    if (hasWan) {
      this.peerConnectionMode = 'wan';
      this.preferredOutbound = 'wan';
      return;
    }

    if (this.lanServer?.peerOnline && !this.relayClient?.peerOnline) {
      this.peerConnectionMode = 'lan';
      this.preferredOutbound = 'lan';
    } else if (this.relayClient?.peerOnline && !this.lanServer?.peerOnline) {
      this.peerConnectionMode = 'wan';
      this.preferredOutbound = 'wan';
    } else {
      this.peerConnectionMode = '';
    }
  }

  _bindTransportEvents() {
    // ── WAN Relay Events (Multi-Phone Aware) ──
    if (this.relayClient) {
      this.relayClient.on('paired', (payload) => {
        const phoneId = String(payload?.phoneId || payload?.phoneDeviceId || '').trim();
        if (phoneId) {
          this._upsertPhoneSession(phoneId, {
            deviceName: payload?.deviceName || '',
            wanPaired: true,
            wanPairId: payload?.pairId || '',
            wanOnline: payload?.phoneOnline !== false,
            preferredChannel: 'wan',
            lastSeenAt: Date.now(),
          });
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('paired', { ...payload, phoneId, transport: 'wan' });
      });

      this.relayClient.on('authenticated', (info) => {
        const wanPeers = Array.isArray(info?.peers)
          ? info.peers
          : typeof this.relayClient.getPeersSnapshot === 'function'
            ? this.relayClient.getPeersSnapshot()
            : [];
        const activeWanIds = new Set();
        for (const p of wanPeers) {
          if (!p?.phoneId) continue;
          activeWanIds.add(p.phoneId);
          this._upsertPhoneSession(p.phoneId, {
            deviceName: p.deviceName || '',
            wanPaired: true,
            wanPairId: p.pairId || '',
            wanOnline: Boolean(p.online),
            preferredChannel: p.online ? 'wan' : undefined,
            lastSeenAt: p.online ? Date.now() : undefined,
          });
        }
        for (const [pid, s] of this.phoneSessions.entries()) {
          if (s.wanPaired && !activeWanIds.has(pid)) {
            this._upsertPhoneSession(pid, { wanPaired: false, wanOnline: false, wanPairId: '' });
            const updated = this.phoneSessions.get(pid);
            if (updated && !updated.lanPaired && !updated.wanPaired) {
              this.phoneSessions.delete(pid);
            }
          }
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('authenticated', {
          ...info,
          transport: 'wan',
          onlinePhoneIds: wanPeers.filter((p) => p.online).map((p) => p.phoneId),
        });
      });

      this.relayClient.on('presence', (payload) => {
        const phoneId = String(payload?.phoneId || payload?.peerDeviceId || '').trim();
        const channelOnline = Boolean(payload?.online);
        let overallOnline = this.peerOnline;
        let deviceName = payload?.deviceName || '';

        if (phoneId) {
          const prevSession = this.phoneSessions.get(phoneId);
          const next = this._upsertPhoneSession(phoneId, {
            deviceName: payload?.deviceName || prevSession?.deviceName || '',
            wanPaired: true,
            wanPairId: payload?.pairId || prevSession?.wanPairId || '',
            wanOnline: channelOnline,
            preferredChannel: channelOnline ? 'wan' : prevSession?.preferredChannel || 'lan',
            lastSeenAt: Date.now(),
          });
          overallOnline = Boolean(next && (next.lanOnline || next.wanOnline));
          deviceName = next?.deviceName || deviceName;
        }

        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('presence', {
          phoneId,
          deviceName,
          online: phoneId ? overallOnline : this.peerOnline,
          channelOnline,
          anyPeerOnline: this.peerOnline,
          transport: 'wan',
        });
      });

      this.relayClient.on('unpaired', (info) => {
        const removedIds = [];
        const targetId = String(info?.phoneId || '').trim();
        if (targetId) {
          const prev = this.phoneSessions.get(targetId);
          const wasOnline = Boolean(prev && (prev.lanOnline || prev.wanOnline));
          this._upsertPhoneSession(targetId, { wanPaired: false, wanOnline: false, wanPairId: '' });
          const next = this.phoneSessions.get(targetId);
          const nowOnline = Boolean(next && (next.lanOnline || next.wanOnline));
          if (next && !next.lanPaired && !next.wanPaired) {
            this.phoneSessions.delete(targetId);
          }
          if (wasOnline && !nowOnline) removedIds.push(targetId);
        } else {
          for (const [pid, s] of this.phoneSessions.entries()) {
            const wasOnline = Boolean(s.lanOnline || s.wanOnline);
            this._upsertPhoneSession(pid, { wanPaired: false, wanOnline: false, wanPairId: '' });
            const next = this.phoneSessions.get(pid);
            const nowOnline = Boolean(next && (next.lanOnline || next.wanOnline));
            if (next && !next.lanPaired && !next.wanPaired) {
              this.phoneSessions.delete(pid);
            }
            if (wasOnline && !nowOnline) removedIds.push(pid);
          }
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        for (const pid of removedIds) {
          this.emit('presence', {
            phoneId: pid,
            online: false,
            channelOnline: false,
            anyPeerOnline: this.peerOnline,
            transport: 'wan',
          });
        }
      });

      this.relayClient.on('disconnected', () => {
        const wentOffline = [];
        for (const [pid, s] of this.phoneSessions.entries()) {
          if (s.wanOnline) {
            const next = this._upsertPhoneSession(pid, { wanOnline: false });
            if (next && !next.lanOnline) {
              wentOffline.push({ phoneId: pid, deviceName: next.deviceName });
            }
          }
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        for (const off of wentOffline) {
          this.emit('presence', {
            phoneId: off.phoneId,
            deviceName: off.deviceName,
            online: false,
            channelOnline: false,
            anyPeerOnline: this.peerOnline,
            transport: 'wan',
          });
        }
      });

      this.relayClient.on('message', (envelope) => {
        const phoneId = String(envelope?.phoneId || envelope?.route?.phoneId || '').trim();
        const pairId = String(envelope?.pairId || envelope?.route?.pairId || '').trim();
        if (phoneId) {
          this._upsertPhoneSession(phoneId, {
            wanPaired: true,
            wanPairId: pairId || undefined,
            wanOnline: true,
            preferredChannel: 'wan',
            lastSeenAt: Date.now(),
          });
          this._recomputePeerMode();
        }
        if (envelope.type === 'client.mode') {
          const reportedMode = String(envelope.payload?.mode || 'wan').toLowerCase();
          if (phoneId) {
            this._upsertPhoneSession(phoneId, {
              preferredChannel: reportedMode === 'lan' ? 'lan' : 'wan',
            });
            this._recomputePeerMode();
          } else {
            this.peerConnectionMode = reportedMode;
          }
          const route = phoneId ? { phoneId, ...(pairId ? { pairId } : {}) } : null;
          this.relayClient.sendEnvelope('ack', { ok: true, mode: reportedMode }, envelope.reqId, route);
          this._syncCombinedRuntimeStatus();
          return;
        }
        this.emit('message', { ...envelope, phoneId, pairId, transport: 'wan' });
      });
    }

    // ── LAN Direct Events (Multi-Phone Aware) ──
    if (this.lanServer) {
      this.lanServer.on('paired', (payload) => {
        const phoneId = String(payload?.phoneId || payload?.phoneDeviceId || '').trim();
        if (phoneId) {
          this._upsertPhoneSession(phoneId, {
            deviceName: payload?.deviceName || '',
            lanPaired: true,
            lanOnline: true,
            lanIp: payload?.ip || '',
            preferredChannel: 'lan',
            lastSeenAt: Date.now(),
          });
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('paired', { ...payload, phoneId, transport: 'lan' });
      });

      this.lanServer.on('authenticated', (info) => {
        const phoneId = String(info?.phoneId || info?.phoneDeviceId || '').trim();
        if (phoneId) {
          this._upsertPhoneSession(phoneId, {
            deviceName: info?.deviceName || '',
            lanPaired: true,
            lanOnline: true,
            lanIp: info?.ip || '',
            preferredChannel: 'lan',
            lastSeenAt: Date.now(),
          });
        }
        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('authenticated', { ...info, phoneId, transport: 'lan' });
      });

      this.lanServer.on('presence', (payload) => {
        const phoneId = String(payload?.phoneId || '').trim();
        const channelOnline = Boolean(payload?.online);
        let overallOnline = this.peerOnline;
        let deviceName = payload?.deviceName || '';

        if (phoneId) {
          const prevSession = this.phoneSessions.get(phoneId);
          const next = this._upsertPhoneSession(phoneId, {
            deviceName: payload?.deviceName || prevSession?.deviceName || '',
            lanPaired: payload?.unpaired ? false : prevSession?.lanPaired || channelOnline,
            lanOnline: channelOnline,
            lanIp: channelOnline ? payload?.ip || prevSession?.lanIp || '' : '',
            preferredChannel: channelOnline ? 'lan' : prevSession?.preferredChannel || 'wan',
            lastSeenAt: Date.now(),
          });
          overallOnline = Boolean(next && (next.lanOnline || next.wanOnline));
          deviceName = next?.deviceName || deviceName;
          if (next && !next.lanPaired && !next.wanPaired && !next.lanOnline && !next.wanOnline) {
            this.phoneSessions.delete(phoneId);
          }
        } else if (!channelOnline) {
          // Bulk LAN shutdown/unpair: mark all LAN sessions offline
          for (const [pid, s] of this.phoneSessions.entries()) {
            if (s.lanOnline) {
              this._upsertPhoneSession(pid, { lanOnline: false, lanIp: '' });
            }
          }
        }

        this._recomputePeerMode();
        this._syncCombinedRuntimeStatus();
        this.emit('presence', {
          phoneId,
          deviceName,
          online: phoneId ? overallOnline : this.peerOnline,
          channelOnline,
          anyPeerOnline: this.peerOnline,
          transport: 'lan',
        });
      });

      this.lanServer.on('status.changed', () => {
        this._syncCombinedRuntimeStatus();
      });

      this.lanServer.on('message', (envelope) => {
        const phoneId = String(envelope?.phoneId || '').trim();
        if (phoneId) {
          this._upsertPhoneSession(phoneId, {
            lanPaired: true,
            lanOnline: true,
            preferredChannel: 'lan',
            lastSeenAt: Date.now(),
          });
          this._recomputePeerMode();
        }
        if (envelope.type === 'client.mode') {
          const reportedMode = String(envelope.payload?.mode || 'lan').toLowerCase();
          if (phoneId) {
            this._upsertPhoneSession(phoneId, {
              preferredChannel: reportedMode === 'wan' ? 'wan' : 'lan',
            });
            this._recomputePeerMode();
          } else {
            this.peerConnectionMode = reportedMode;
          }
          this.lanServer.sendEnvelope('ack', { ok: true, mode: reportedMode }, envelope.reqId, phoneId || null);
          this._syncCombinedRuntimeStatus();
          return;
        }
        this.emit('message', { ...envelope, phoneId, transport: 'lan' });
      });
    }
  }

  /**
   * Starts BOTH LAN Direct listener (when `lanEnabled !== false`) AND WAN Relay client simultaneously!
   */
  async startInitial() {
    let lanRes = { ok: true };
    if (this.config.lanEnabled !== false && this.lanServer) {
      lanRes = await this.lanServer.start();
    }
    if (this.relayClient && !this.relayClient.manualPaused) {
      this.relayClient.start();
    }
    this._syncCombinedRuntimeStatus();
    return {
      ok: lanRes.ok,
      mode: this.mode,
      lanRunning: Boolean(this.lanServer?.running),
      error: lanRes.error || null,
    };
  }

  async setLanEnabled(enabled) {
    const want = Boolean(enabled);
    this.config.lanEnabled = want;
    if (!this.config._ephemeral) {
      saveConfig(this.config);
    }
    if (want) {
      const startRes = await this.lanServer.start();
      this._syncCombinedRuntimeStatus();
      logger.info('Transport', `LAN Direct listener enabled (port=${this.lanServer.port}, ok=${startRes.ok})`);
      return {
        ok: startRes.ok,
        lanEnabled: true,
        lanRunning: this.lanServer.running,
        lanPort: this.lanServer.port,
        lanIps: this.lanServer.getLanIps(),
        error: startRes.error || null,
      };
    } else {
      await this.lanServer.stop();
      this._recomputePeerMode();
      this._syncCombinedRuntimeStatus();
      logger.info('Transport', 'LAN Direct listener stopped');
      return {
        ok: true,
        lanEnabled: false,
        lanRunning: false,
      };
    }
  }

  /**
   * Supports `'dual'` (both open), `'lan'` (enable LAN without killing WAN unless requested),
   * or `'wan'` (stop LAN listener & ensure WAN running).
   */
  async setMode(targetMode, { exclusive = false } = {}) {
    const normalized = String(targetMode || '').trim().toLowerCase();
    if (normalized === 'dual') {
      this.config.lanEnabled = true;
      this.config.lastConnectionMode = 'dual';
      if (!this.config._ephemeral) saveConfig(this.config);
      const startRes = await this.lanServer.start();
      this.relayClient?.resumeFromLanMode();
      this._syncCombinedRuntimeStatus();
      return {
        ok: startRes.ok,
        mode: this.mode,
        lanRunning: this.lanServer.running,
        lanPort: this.lanServer.port,
        lanIps: this.lanServer.getLanIps(),
        error: startRes.error || null,
      };
    }

    if (normalized === 'lan') {
      this.config.lanEnabled = true;
      this.config.lastConnectionMode = exclusive ? 'lan' : 'dual';
      if (!this.config._ephemeral) saveConfig(this.config);
      if (exclusive) {
        this.relayClient?.pauseForLanMode();
      }
      const startRes = await this.lanServer.start();
      this._syncCombinedRuntimeStatus();
      logger.info('Transport', `LAN Direct listener started (port=${this.lanServer.port}, ok=${startRes.ok})`);
      return {
        ok: startRes.ok,
        mode: this.mode,
        lanRunning: this.lanServer.running,
        lanPort: this.lanServer.port,
        lanIps: this.lanServer.getLanIps(),
        error: startRes.error || null,
      };
    }

    // normalized === 'wan' -> stop LAN listener, keep/resume WAN Relay
    this.config.lanEnabled = false;
    this.config.lastConnectionMode = 'wan';
    if (!this.config._ephemeral) saveConfig(this.config);
    await this.lanServer.stop();
    this._recomputePeerMode();
    this.relayClient?.resumeFromLanMode();
    this._syncCombinedRuntimeStatus();
    logger.info('Transport', 'Stopped LAN listener; WAN Relay active');
    return {
      ok: true,
      mode: 'wan',
      lanRunning: false,
    };
  }

  async stopAll() {
    await this.lanServer?.stop();
    this.relayClient?.stop();
  }

  _syncCombinedRuntimeStatus() {
    if (this.config._ephemeral) return;
    writeRuntimeStatus({
      pid: process.pid,
      connectionMode: this.mode,
      activePhoneChannel: this.peerConnectionMode || null,
      // LAN Direct state
      lanEnabled: Boolean(this.config.lanEnabled),
      lanRunning: Boolean(this.lanServer?.running),
      lanPort: this.lanServer?.port || this.config.lanPort || 18791,
      lanIps: this.lanServer ? this.lanServer.getLanIps() : [],
      lanBindError: this.lanServer?.bindError || null,
      lanPaired: Boolean(this.lanServer?.paired),
      lanPairedDeviceName: this.lanServer?.pairedDeviceName || '',
      lanPeerOnline: Boolean(this.lanServer?.peerOnline),
      lanLastRttMs: this.lanServer?.lastRttMs ?? null,
      lanPairingCode: this.lanServer?.currentPairingCode || null,
      // WAN Relay state
      relayUrl: this.config.relayUrl,
      deviceId: this.config.deviceId,
      manualPaused: Boolean(this.relayClient?.manualPaused),
      connected: Boolean(this.relayClient?.connected),
      authenticated: Boolean(this.relayClient?.authenticated),
      paired: Boolean(this.relayClient?.paired),
      pairedDeviceName: this.relayClient?.pairedDeviceName || '',
      peerOnline: Boolean(this.relayClient?.peerOnline),
      anyPeerOnline: this.peerOnline,
      onlinePhoneCount: this.getOnlinePhoneIds().length,
      phones: this.getPhoneSessionsSnapshot(),
      lastRttMs: this.relayClient?.lastRttMs ?? null,
      pairingCode: this.relayClient?.currentPairingCode || null,
      pairingExpiresAt: this.relayClient?.pairingExpiresAt || null,
    });
  }
}
