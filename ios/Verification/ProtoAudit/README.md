# ClawBridge iOS Protocol Compatibility & Redline Audit Suite (`verifier-proto`)

Location: `ios/Verification/ProtoAudit/`  
Baseline Contract: `docs/IOS_PROTOCOL_AND_FEATURE_ALIGNMENT.md` (`v1.1 · 双签核准定稿版`)

## Architecture (3-Layer Verification)

1. **`android-bridge-oracle.mjs` + `torture-vectors.mjs` (Node.js v24 Real Bridge & Android v2.3.2 Oracle)**
   - Redirects `APPDATA` to an isolated disposable directory in `os.tmpdir()` and snapshots real `%APPDATA%\clawbridge` pre/post execution to guarantee **0-byte touch on production**.
   - Loads real Desktop Bridge validators (`bridge/src/transport-router.mjs`, `claw-config.mjs`, `notification-engine.mjs`, `index.mjs`, `logger.mjs`) alongside 1:1 Android `v2.3.2` rules (`SettingsStore.normalizeRelayUrl`, `isIpv4RelayHost`, `hashPin`, `LanCredentialStore.parseHostAndPort`, `RelaySocketClient.decideAutoNetworkAction`).
   - Validates all **51 Protocol v1 wire types**, enforces **Zero Unapproved Outbound Fields** on all Phone → Relay/Bridge payloads, and verifies `ios/TestVectors/protocol_v1_vectors.json` + built-in sparse/edge torture vectors (`canDownloadFile`, `approval.pending`, `approval.list.createdAt`, `DshQuota` string balances, sparse `metrics.data`, `session.stream` & `chat.ack` sparse errors, `event.notify` `assistant.persona` & explicit `null` fields).

2. **`swift-codable-auditor.py` (Python 3.13 Compiler-Grade Swift Syntax, `Codable` & Redline Static Verifier)**
   - Lexes Swift 5.9+ comments, raw strings, multiline strings, and interpolations across all `.swift` files under `ios/`, checking balanced `{}`/`()`/`[]` and UTF-8 cleanliness.
   - Extracts `Codable` `struct`/`enum` definitions, `CodingKeys`, stored property optionality, and custom `init(from:)` implementations to catch runtime `DecodingError` crashes on sparse/nullable wire frames.
   - Verifies `relay/` is 100% untouched via `git status --porcelain relay/`, blocks Tailscale & screen-streaming APIs, enforces `hasPin` baseline before Face ID (`deviceOwnerAuthenticationWithBiometrics`), blocks background `pinVerified: true`, and checks `Package.swift` + `project.yml` contracts.

3. **`ProtoAuditSwiftRunner.swift` (Native Swift / Xcode XCTest Runner)**
   - Ready-to-compile Swift verifier for macOS / Xcode CI executing `ProtocolFrameDispatcher`, `RelayURLNormalizer`, `LANHostParser`, and `PinSecurityManager` directly against `ios/TestVectors/protocol_v1_vectors.json`.

## Commands

```powershell
# Self-test the Oracle & Torture Suite (0 network sockets, 0 production touch)
node ios/Verification/ProtoAudit/run-proto-audit.mjs --self-test

# Audit Module A (`ClawBridgeProtocol` + `protocol_v1_vectors.json`)
node ios/Verification/ProtoAudit/run-proto-audit.mjs --module a

# Full Repository Audit across Modules A–F
node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all
```
