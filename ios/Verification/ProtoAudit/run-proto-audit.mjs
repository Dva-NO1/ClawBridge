/**
 * Master Cross-Platform Protocol Compatibility & Redline Auditor (`verifier-proto`)
 * Location: `ios/Verification/ProtoAudit/run-proto-audit.mjs`
 *
 * Usage:
 *   node ios/Verification/ProtoAudit/run-proto-audit.mjs --self-test
 *   node ios/Verification/ProtoAudit/run-proto-audit.mjs --module a
 *   node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all
 *
 * Strict Isolation Guarantees:
 *   1. Redirects `process.env.APPDATA` to a disposable `os.tmpdir()` folder BEFORE importing any
 *      `bridge/src/` module so `%APPDATA%\clawbridge` receives ZERO writes (verified via pre/post digest).
 *   2. Never opens any socket to ports `18790`/`18791`/`18792` or `wss://relay.example.com`.
 *   3. Read-only against `ios/Sources/`, `bridge/`, `android/`, and `relay/`.
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// ─── STEP 0: Snapshot Real Production `%APPDATA%\clawbridge` & Isolate APPDATA ─
const REAL_ROAMING_APPDATA =
  process.env.APPDATA || path.join(process.env.USERPROFILE || os.homedir(), 'AppData', 'Roaming');
const PROD_CLAWBRIDGE_DIR = path.join(REAL_ROAMING_APPDATA, 'clawbridge');

// Files the LIVE production bridge rewrites on its own every few seconds (heartbeat status, rolling logs,
// quota/model caches). Excluding them avoids false "touched" alarms; config/credential files stay strictly locked.
const PROD_SELF_VOLATILE = /^(runtime-status\.json|quota-cache\.json|model-catalog-cache\.json|logs[\\/].*)$/i;

function snapshotProductionDirectory(dirPath) {
  if (!fs.existsSync(dirPath)) return 'ABSENT';
  const entries = [];
  function walk(cur) {
    for (const item of fs.readdirSync(cur, { withFileTypes: true })) {
      const full = path.join(cur, item.name);
      if (item.isDirectory()) {
        walk(full);
      } else if (item.isFile()) {
        const rel = path.relative(dirPath, full);
        if (PROD_SELF_VOLATILE.test(rel)) continue;
        const st = fs.statSync(full);
        entries.push(`${rel}:${st.size}:${Math.floor(st.mtimeMs)}`);
      }
    }
  }
  walk(dirPath);
  entries.sort();
  return crypto.createHash('sha256').update(entries.join('|'), 'utf-8').digest('hex');
}

const prodSnapshotBefore = snapshotProductionDirectory(PROD_CLAWBRIDGE_DIR);
const isolatedAppData = fs.mkdtempSync(path.join(os.tmpdir(), 'cb-proto-audit-appdata-'));
process.env.APPDATA = isolatedAppData;

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, '..', '..', '..');

const {
  EXPECTED_55_MESSAGE_TYPES,
  VERIFIER_TORTURE_ENVELOPES,
  VERIFIER_PURE_FUNCTION_VECTORS,
} = await import('./torture-vectors.mjs');

const {
  androidNormalizeRelayUrl,
  androidIsIpv4RelayHost,
  androidValidateWanSecurity,
  androidParseLanHostAndPort,
  androidHashPin,
  androidDecideAutoNetworkAction,
  evaluateRiskFailClosed,
  loadBridgeModules,
  validateEnvelopeAgainstOracle,
} = await import('./android-bridge-oracle.mjs');

function parseArgs(argv) {
  const selfTest = argv.includes('--self-test');
  const modIdx = argv.indexOf('--module');
  const targetModule = modIdx >= 0 && argv[modIdx + 1] ? argv[modIdx + 1].toLowerCase() : 'all';
  return { selfTest, targetModule };
}

function runVerifierOracleChecks(bridge) {
  const failures = [];
  let passedChecks = 0;

  // 1. Validate all Verifier Torture Envelopes against Bridge + Android Oracle
  for (const vec of VERIFIER_TORTURE_ENVELOPES) {
    const res = validateEnvelopeAgainstOracle(vec.envelope, {
      direction: vec.direction,
      bridge,
    });
    if (!res.ok) {
      failures.push(`[Torture:${vec.id}] Unexpected failure: ${res.errorCode} - ${res.message}`);
    } else {
      passedChecks++;
    }
  }

  // 2. Verify negative rejection rules on Bridge `parseAndValidateEnvelope` + Zero-Extra-Field guard
  const negativeProbes = [
    { name: 'version_v2', raw: JSON.stringify({ v: 2, type: 'ping', reqId: 'r1', ts: 1, payload: {} }), expectCode: 'version_mismatch' },
    { name: 'version_v0', raw: JSON.stringify({ v: 0, type: 'ping', reqId: 'r2', ts: 1, payload: {} }), expectCode: 'version_mismatch' },
    { name: 'version_str', raw: JSON.stringify({ v: '1', type: 'ping', reqId: 'r3', ts: 1, payload: {} }), expectCode: 'version_mismatch' },
    { name: 'invalid_json', raw: '{broken_json', expectCode: 'invalid_json' },
    { name: 'missing_type', raw: JSON.stringify({ v: 1, type: '', reqId: 'r4', ts: 1, payload: {} }), expectCode: 'missing_type' },
    {
      name: 'extra_outbound_field_rejected',
      raw: JSON.stringify({
        v: 1,
        type: 'chat.send',
        reqId: 'r5',
        ts: 1,
        payload: { sessionId: 's1', source: 'antigravity', text: 'hi', iosExtraField: true },
      }),
      direction: 'outbound',
      expectCode: 'zero_extra_wire_field_violation',
    },
    {
      name: 'extra_symbol_manifest_get_field_rejected',
      raw: JSON.stringify({
        v: 1,
        type: 'symbol.manifest.get',
        reqId: 'r6',
        ts: 1,
        payload: { sessionId: 's1', source: 'antigravity', force: true },
      }),
      direction: 'outbound',
      expectCode: 'zero_extra_wire_field_violation',
    },
    {
      name: 'extra_session_question_answer_field_rejected',
      raw: JSON.stringify({
        v: 1,
        type: 'session.question.answer',
        reqId: 'r7',
        ts: 1,
        payload: { sessionId: 's1', source: 'antigravity', questionId: 'q1', text: 'ok', freeText: 'unapproved_alias' },
      }),
      direction: 'outbound',
      expectCode: 'zero_extra_wire_field_violation',
    },
  ];
  for (const probe of negativeProbes) {
    const res = validateEnvelopeAgainstOracle(probe.raw, {
      direction: probe.direction || 'auto',
      bridge,
    });
    if (res.ok || res.errorCode !== probe.expectCode) {
      failures.push(`[NegativeProbe:${probe.name}] Expected ${probe.expectCode}, got ok=${res.ok} code=${res.errorCode}`);
    } else {
      passedChecks++;
    }
  }

  // 3. Cross-verify URL normalizer & IPv4 host detection (Android SettingsStore vs Bridge claw-config)
  for (const u of VERIFIER_PURE_FUNCTION_VECTORS.relayUrl) {
    const andNorm = androidNormalizeRelayUrl(u.raw);
    const andIpv4 = androidIsIpv4RelayHost(u.raw);
    const wanSec = androidValidateWanSecurity(u.raw);
    if (andNorm !== u.normalized || andIpv4 !== u.isIpv4 || wanSec.ok !== u.wanAllowed) {
      failures.push(`[RelayURL:${u.raw}] Mismatch: got norm=${andNorm}, ipv4=${andIpv4}, wanOk=${wanSec.ok}`);
    } else {
      passedChecks++;
    }
    if (u.raw.trim() !== '') {
      const brNorm = bridge.normalizeRelayUrlInput(u.raw);
      const brIpv4 = bridge.isIpv4RelayUrl(u.raw);
      if (brNorm !== andNorm || brIpv4 !== andIpv4) {
        failures.push(`[BridgeVsAndroidURL:${u.raw}] Bridge(${brNorm},${brIpv4}) != Android(${andNorm},${andIpv4})`);
      } else {
        passedChecks++;
      }
    }
  }

  // 4. Cross-verify LAN host/port parser
  for (const l of VERIFIER_PURE_FUNCTION_VECTORS.lanHost) {
    const parsed = androidParseLanHostAndPort(l.raw);
    const match =
      (parsed === null && l.expected === null) ||
      (parsed && l.expected && parsed.host === l.expected.host && parsed.port === l.expected.port);
    if (!match) {
      failures.push(`[LANHost:${l.raw}] Expected ${JSON.stringify(l.expected)}, got ${JSON.stringify(parsed)}`);
    } else {
      passedChecks++;
    }
  }

  // 5. Cross-verify SHA-256(saltHex:pin)
  for (const p of VERIFIER_PURE_FUNCTION_VECTORS.pinHash) {
    const actual = androidHashPin(p.pin, p.saltHex);
    if (actual !== p.expectedSha256Hex) {
      failures.push(`[PINHash:${p.pin}] Expected ${p.expectedSha256Hex}, got ${actual}`);
    } else {
      passedChecks++;
    }
  }

  // 6. Cross-verify Bridge `sanitizeProjectName` & `classifyApprovalRisk` & Smart Auto-Switch
  for (const pn of VERIFIER_PURE_FUNCTION_VECTORS.projectName) {
    let ok = false;
    let out = '';
    try {
      out = bridge.sanitizeProjectName(pn.raw);
      ok = true;
    } catch {
      ok = false;
    }
    if (ok !== pn.ok || (ok && out !== pn.sanitized)) {
      failures.push(`[ProjectName:${pn.raw}] Expected ok=${pn.ok} "${pn.sanitized || ''}", got ok=${ok} "${out}"`);
    } else {
      passedChecks++;
    }
  }

  if (bridge.classifyApprovalRisk('powershell -File deploy.ps1') !== 'high') {
    failures.push('[RiskClassifier] powershell script must classify as high');
  } else {
    passedChecks++;
  }
  if (bridge.classifyApprovalRisk('git status && npm test') !== 'low') {
    failures.push('[RiskClassifier] git status && npm test must classify as low');
  } else {
    passedChecks++;
  }
  if (bridge.classifyApprovalRisk('') !== 'high' || evaluateRiskFailClosed(undefined, '') !== 'high') {
    failures.push('[RiskClassifier] empty command must fail-closed to high');
  } else {
    passedChecks++;
  }

  for (const sw of VERIFIER_PURE_FUNCTION_VECTORS.autoNetworkSwitch) {
    const act = androidDecideAutoNetworkAction(sw);
    if (act !== sw.expectedAction) {
      failures.push(`[AutoSwitch:${sw.name}] Expected ${sw.expectedAction}, got ${act}`);
    } else {
      passedChecks++;
    }
  }

  // 7. Live Bridge `buildSymbolManifest` shape cross-verification (strictly isolated homeDir)
  if (typeof bridge.buildSymbolManifest === 'function') {
    const liveManifest = bridge.buildSymbolManifest({
      sessionId: 'audit-symbol-sess',
      source: 'antigravity',
      workspacePath: '',
      homeDir: isolatedAppData,
    });
    const liveEnv = {
      v: 1,
      type: 'symbol.manifest.data',
      reqId: 'audit-live-symbol-manifest',
      ts: Date.now(),
      payload: liveManifest,
    };
    const liveRes = validateEnvelopeAgainstOracle(liveEnv, { direction: 'inbound', bridge });
    if (!liveRes.ok || !Array.isArray(liveManifest.commands) || liveManifest.commands.length === 0) {
      failures.push(`[LiveBridgeSymbolManifest] Unexpected invalid live manifest: ${liveRes.errorCode || 'empty commands'} - ${liveRes.message || ''}`);
    } else {
      passedChecks++;
    }
  }

  return { ok: failures.length === 0, passedChecks, failures };
}

function validateSharedVectorFile(vectorsPath, bridge) {
  if (!fs.existsSync(vectorsPath)) {
    return {
      ok: false,
      exists: false,
      failures: [`Shared vector file not found at ${vectorsPath}`],
      stats: {},
    };
  }

  const failures = [];
  let doc;
  try {
    doc = JSON.parse(fs.readFileSync(vectorsPath, 'utf-8'));
  } catch (err) {
    return { ok: false, exists: true, failures: [`Invalid JSON in ${vectorsPath}: ${err.message}`], stats: {} };
  }

  if (doc.protocolVersion !== 1) {
    failures.push(`protocolVersion must be 1, got ${doc.protocolVersion}`);
  }

  const posList = Array.isArray(doc.positiveVectors) ? doc.positiveVectors : [];
  const negList = Array.isArray(doc.negativeVectors) ? doc.negativeVectors : [];
  const urlList = Array.isArray(doc.relayUrlVectors) ? doc.relayUrlVectors : [];
  const lanList = Array.isArray(doc.lanHostVectors) ? doc.lanHostVectors : [];
  const projList = Array.isArray(doc.projectNameVectors) ? doc.projectNameVectors : [];
  const pinList = Array.isArray(doc.pinHashVectors) ? doc.pinHashVectors : [];
  const autoNetList = Array.isArray(doc.autoNetworkVectors)
    ? doc.autoNetworkVectors
    : Array.isArray(doc.autoNetworkSwitchVectors)
      ? doc.autoNetworkSwitchVectors
      : [];
  const chunkList = Array.isArray(doc.chunkBoundaryVectors) ? doc.chunkBoundaryVectors : [];

  const coveredTypes = new Set();

  for (const item of posList) {
    const vid = item.id || item.name || 'unnamed_pos';
    const env = item.envelope ?? (item.rawJson ? JSON.parse(item.rawJson) : null);
    const dir =
      item.direction === 'phone_to_relay' || item.direction === 'phone_to_bridge' || item.direction === 'outbound'
        ? 'outbound'
        : item.direction === 'inbound'
          ? 'inbound'
          : 'auto';

    if (!env) {
      failures.push(`[Vector:${vid}] Missing envelope / rawJson`);
      continue;
    }
    const res = validateEnvelopeAgainstOracle(env, { direction: dir, bridge });
    if (!res.ok) {
      failures.push(`[Vector:${vid}] Failed Oracle validation: ${res.errorCode} - ${res.message}`);
    } else {
      coveredTypes.add(res.type);
    }
    if (item.expectedRiskLevel && env.payload) {
      const cmdPreview = env.payload.commandPreview ?? env.payload.body ?? '';
      const resolvedRisk = evaluateRiskFailClosed(env.payload.riskLevel, cmdPreview);
      if (resolvedRisk !== item.expectedRiskLevel) {
        failures.push(`[Vector:${vid}] Expected riskLevel=${item.expectedRiskLevel}, oracle=${resolvedRisk}`);
      }
    }
  }

  // Ensure every single one of the 55 Protocol v1 message types is covered in `positiveVectors`!
  const missingVectorTypes = EXPECTED_55_MESSAGE_TYPES.filter((t) => !coveredTypes.has(t));
  if (missingVectorTypes.length > 0) {
    failures.push(
      `protocol_v1_vectors.json positiveVectors missing ${missingVectorTypes.length}/55 wire types: ${missingVectorTypes.join(', ')}`
    );
  }
  if (Array.isArray(doc.allMessageTypes) && doc.allMessageTypes.length !== EXPECTED_55_MESSAGE_TYPES.length) {
    failures.push(
      `protocol_v1_vectors.json allMessageTypes count=${doc.allMessageTypes.length}, expected=${EXPECTED_55_MESSAGE_TYPES.length}`
    );
  }

  // Validate negativeVectors
  for (const neg of negList) {
    const nid = neg.id || neg.name || 'unnamed_neg';
    if (typeof neg.rawFrame === 'string' || typeof neg.rawJson === 'string') {
      const raw = neg.rawFrame ?? neg.rawJson;
      const parsed = bridge.parseAndValidateEnvelope(raw);
      if (parsed.ok && neg.expectEnvelopeRejected !== false) {
        const envCodes = new Set(['version_mismatch', 'invalid_json', 'invalid_envelope', 'missing_type']);
        const exp = neg.expectedErrorCode || neg.expectedCode || '';
        if (envCodes.has(exp)) {
          failures.push(`[NegVector:${nid}] Expected envelope rejection (${exp}), but Bridge accepted it`);
        }
      }
    }
    if (neg.expectedRiskLevel && neg.envelope && neg.envelope.payload) {
      const cmdPreview = neg.envelope.payload.commandPreview ?? neg.envelope.payload.body ?? '';
      const resolvedRisk = evaluateRiskFailClosed(neg.envelope.payload.riskLevel, cmdPreview);
      if (resolvedRisk !== neg.expectedRiskLevel) {
        failures.push(`[NegVector:${nid}] Expected fail-closed risk=${neg.expectedRiskLevel}, oracle=${resolvedRisk}`);
      }
    }
  }

  // Validate relayUrlVectors against Android SettingsStore & Bridge claw-config
  for (const rv of urlList) {
    const raw = rv.raw ?? rv.input ?? '';
    const expNorm = rv.expectedNormalized ?? rv.normalized;
    const expIpv4 = rv.expectedIsIPv4 ?? rv.expectedIsIpv4 ?? rv.isIpv4;
    const expWanValid = rv.expectedWanValid ?? rv.wanAllowed;
    if (expNorm !== undefined) {
      const actual = androidNormalizeRelayUrl(raw);
      if (actual !== expNorm) {
        failures.push(`[RelayUrlVector:"${raw}"] Android normalized="${actual}" != vector="${expNorm}"`);
      }
    }
    if (expIpv4 !== undefined) {
      const actualIp = androidIsIpv4RelayHost(raw);
      if (actualIp !== expIpv4) {
        failures.push(`[RelayUrlVector:"${raw}"] Android isIpv4=${actualIp} != vector=${expIpv4}`);
      }
    }
    if (expWanValid !== undefined) {
      const wanSec = androidValidateWanSecurity(raw);
      if (wanSec.ok !== expWanValid) {
        failures.push(`[RelayUrlVector:"${raw}"] Android wanValid=${wanSec.ok} != vector=${expWanValid}`);
      }
    }
  }

  // Validate lanHostVectors against Android LanCredentialStore.parseHostAndPort
  for (const lv of lanList) {
    const raw = lv.raw ?? lv.input ?? '';
    const defPort = lv.defaultPort ?? 18791;
    const actual = androidParseLanHostAndPort(raw, defPort);
    const expectValid = lv.valid ?? (lv.expectedHost != null || lv.host != null);
    if (!expectValid) {
      if (actual !== null) {
        failures.push(`[LanHostVector:"${raw}"] Expected invalid (null), got ${JSON.stringify(actual)}`);
      }
    } else {
      const eh = lv.expectedHost ?? lv.host;
      const ep = lv.expectedPort ?? lv.port;
      if (!actual || actual.host !== eh || actual.port !== ep) {
        failures.push(`[LanHostVector:"${raw}"] Expected ${eh}:${ep}, got ${JSON.stringify(actual)}`);
      }
    }
  }

  // Validate projectNameVectors against real Bridge `sanitizeProjectName`
  for (const pnv of projList) {
    const raw = String(pnv.raw ?? pnv.input ?? '');
    const expectValid = Boolean(pnv.valid ?? pnv.ok);
    let actualValid = false;
    let actualSanitized = null;
    try {
      actualSanitized = bridge.sanitizeProjectName(raw);
      actualValid = true;
    } catch {
      actualValid = false;
    }
    if (actualValid !== expectValid) {
      failures.push(`[ProjectNameVector:"${raw}"] Bridge valid=${actualValid} != vector=${expectValid}`);
    } else if (expectValid && pnv.sanitized != null && actualSanitized !== pnv.sanitized) {
      failures.push(`[ProjectNameVector:"${raw}"] Bridge sanitized="${actualSanitized}" != vector="${pnv.sanitized}"`);
    }
  }

  // Validate pinHashVectors against Android SettingsStore.hashPin (`SHA-256(saltHex:pin)`)
  for (const pv of pinList) {
    const pin = String(pv.pin ?? '');
    const salt = String(pv.saltHex ?? pv.salt ?? '');
    const expHash = String(pv.expectedHashHex ?? pv.expectedSha256Hex ?? pv.hashHex ?? '').toLowerCase();
    const actualHash = androidHashPin(pin, salt);
    if (expHash && actualHash !== expHash) {
      failures.push(`[PinHashVector:pin=${pin}] Android SHA-256="${actualHash}" != vector="${expHash}"`);
    }
  }

  // Validate autoNetworkVectors (if present) against Android MonitorRepository.decideAutoNetworkAction
  for (const anv of autoNetList) {
    const vid = anv.id || anv.name || 'unnamed_autonet';
    const expAction = anv.expectedAction ?? anv.expected;
    if (expAction !== undefined) {
      const actualAction = androidDecideAutoNetworkAction(anv);
      if (actualAction !== expAction) {
        failures.push(`[AutoNetVector:${vid}] Android action="${actualAction}" != vector="${expAction}"`);
      }
    }
  }

  // Validate chunkBoundaryVectors (if present) against 256KB slice & 64MB cap
  for (const cbv of chunkList) {
    const vid = cbv.id || cbv.name || `size_${cbv.sizeBytes}`;
    const sizeBytes = Number(cbv.sizeBytes ?? 0);
    const maxBytes = 64 * 1024 * 1024;
    const chunkRaw = 256 * 1024;
    const expectAllowed = cbv.valid ?? cbv.allowed ?? (sizeBytes >= 0 && sizeBytes <= maxBytes);
    const actualAllowed = sizeBytes >= 0 && sizeBytes <= maxBytes;
    if (actualAllowed !== expectAllowed) {
      failures.push(`[ChunkVector:${vid}] Expected allowed=${expectAllowed}, got ${actualAllowed}`);
    } else if (actualAllowed && cbv.expectedTotalChunks !== undefined) {
      const expectedChunks = sizeBytes === 0 ? (cbv.expectedTotalChunks === 0 ? 0 : 1) : Math.ceil(sizeBytes / chunkRaw);
      if (cbv.expectedTotalChunks !== expectedChunks && !(sizeBytes === 0 && (cbv.expectedTotalChunks === 0 || cbv.expectedTotalChunks === 1))) {
        failures.push(`[ChunkVector:${vid}] Expected totalChunks=${expectedChunks}, vector=${cbv.expectedTotalChunks}`);
      }
    }
  }

  const totalVectorCount =
    posList.length +
    negList.length +
    urlList.length +
    lanList.length +
    projList.length +
    pinList.length +
    autoNetList.length +
    chunkList.length;

  return {
    ok: failures.length === 0,
    exists: true,
    failures,
    stats: {
      totalVectorCount,
      positiveCount: posList.length,
      coveredWireTypes: coveredTypes.size,
      negativeCount: negList.length,
      relayUrlCount: urlList.length,
      lanHostCount: lanList.length,
      projectNameCount: projList.length,
      pinHashCount: pinList.length,
      autoNetworkCount: autoNetList.length,
      chunkBoundaryCount: chunkList.length,
    },
  };
}

function runPythonSwiftAuditor(targetModule) {
  const pyScript = path.join(__dirname, 'swift-codable-auditor.py');
  let lastErr = null;
  for (const pyBin of ['python', 'python3']) {
    try {
      const out = execFileSync(pyBin, [pyScript, targetModule], {
        cwd: REPO_ROOT,
        encoding: 'utf-8',
        timeout: 30_000,
      });
      return JSON.parse(out);
    } catch (err) {
      if (err.stdout) {
        try {
          return JSON.parse(err.stdout);
        } catch {
          // fall through
        }
      }
      lastErr = err;
      if (err.code !== 'ENOENT') break;
    }
  }
  return {
    ok: false,
    errors: [{ code: 'PYTHON_AUDITOR_EXEC_ERROR', file: pyScript, line: 0, message: lastErr ? lastErr.message : 'python not found' }],
    warnings: [],
    stats: {},
  };
}

async function main() {
  const { selfTest, targetModule } = parseArgs(process.argv.slice(2));
  try {
    const bridge = await loadBridgeModules(REPO_ROOT);
    const oracleSelf = runVerifierOracleChecks(bridge);

    let sharedVectorsResult = { ok: true, skipped: true };
    let swiftAuditResult = { ok: true, skipped: true };

    if (!selfTest) {
      const vectorsPath = path.join(REPO_ROOT, 'ios', 'TestVectors', 'protocol_v1_vectors.json');
      if (targetModule === 'all' || targetModule === 'a' || targetModule === 'proto') {
        sharedVectorsResult = validateSharedVectorFile(vectorsPath, bridge);
      }
      swiftAuditResult = runPythonSwiftAuditor(targetModule);
    }

    // Verify 0-byte / 0-mtime touch on real `%APPDATA%\clawbridge`
    const prodSnapshotAfter = snapshotProductionDirectory(PROD_CLAWBRIDGE_DIR);
    const prodUntouched = prodSnapshotBefore === prodSnapshotAfter;

    const overallOk =
      oracleSelf.ok &&
      sharedVectorsResult.ok &&
      swiftAuditResult.ok &&
      prodUntouched;

    const summary = {
      ok: overallOk,
      mode: selfTest ? 'self-test' : `module:${targetModule}`,
      productionClawBridgeUntouched: prodUntouched,
      oracleSelfCheck: oracleSelf,
      sharedVectorsCheck: sharedVectorsResult,
      swiftStaticAndCodableAudit: swiftAuditResult,
    };

    console.log(JSON.stringify(summary, null, 2));
    process.exitCode = overallOk ? 0 : 1;
  } finally {
    try {
      fs.rmSync(isolatedAppData, { recursive: true, force: true });
    } catch {
      // ignore temp cleanup warning
    }
  }
}

main();
