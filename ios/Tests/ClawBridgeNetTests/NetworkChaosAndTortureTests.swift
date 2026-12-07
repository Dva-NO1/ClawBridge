import XCTest
import ClawBridgeProtocol
import ClawBridgeSecurity
@testable import ClawBridgeNet

final class NetworkChaosAndTortureTests: XCTestCase {

    private func makeTempURL(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cb_chaos_\(UUID().uuidString)_\(suffix)")
    }

    private func makeIsolatedPreferences() -> ConnectionPreferencesStore {
        let suite = "com.clawbridge.net.chaos.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        return ConnectionPreferencesStore(userDefaults: ud)
    }

    // MARK: - 1. 10x Rapid Wi-Fi <-> 5G Flapping Storm + Close 1000 Mutual Exclusion + SSID Unlock

    @MainActor
    func testTenRapidWifiCellularFlappingStormConvergesToSingleSocketWithClose1000AndSSIDUnlock() async throws {
        let prefs = makeIsolatedPreferences()
        prefs.relayUrl = "wss://relay.clawbridge.test"
        prefs.autoNetworkSwitch = true

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        try vault.saveWanPairing(deviceToken: String(repeating: "1", count: 64), pairedBridgeId: "bridge-wan-01")
        try vault.saveLanToken(String(repeating: "2", count: 64))

        let cellularSnap = PhysicalNetworkSnapshot(
            kind: .cellular,
            networkKey: "cell:5g",
            displayLabel: "5G/4G 移动网"
        )
        let coffeeWifiSnap = PhysicalNetworkSnapshot(
            kind: .wifi,
            networkKey: "wifi:en0:172.20.10.8/28:1",
            displayLabel: "Wi-Fi",
            bsdInterfaceName: "en0"
        )
        let homeWifiSnap = PhysicalNetworkSnapshot(
            kind: .wifi,
            networkKey: "wifi:en0:192.168.1.23/24:2",
            displayLabel: "Wi-Fi",
            bsdInterfaceName: "en0"
        )

        let pathProvider = MockNetworkPathProvider(initial: cellularSnap)
        let wsFactory = MockWebSocketClientFactory()
        wsFactory.onConnectionCreated = { conn in
            conn.simulateOpen()
        }
        let lanDiscovery = MockLANDiscoveryDriver()
        // Initially Coffee-Shop Wi-Fi has no PC
        lanDiscovery.udpOutcome = .notFound

        let coordinator = DualModeConnectionCoordinator(
            preferences: prefs,
            vault: vault,
            ledger: OutboundRequestLedger(fileURL: nil),
            logger: SanitizedLocalLogger(logDirectoryURL: makeTempURL("logs1")),
            pathObserver: pathProvider,
            wsFactory: wsFactory,
            lanDiscoveryDriver: lanDiscovery,
            bgDriver: MockBackgroundTaskDriver(),
            handoverDebounceMs: 60
        )

        await coordinator.awaitStart()
        try await Task.sleep(nanoseconds: 50_000_000)

        // Phase A: Fire 10 rapid Wi-Fi <-> 5G bounces (every 10ms < 60ms debounce) ending on Coffee-Shop Wi-Fi
        for i in 0..<10 {
            let nextNet = (i % 2 == 0) ? cellularSnap : coffeeWifiSnap
            pathProvider.emit(nextNet)
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // Wait for debounce + coffee-shop LAN auto-probe failure -> fallback to WAN
        try await Task.sleep(nanoseconds: 220_000_000)
        await coordinator.awaitPendingTransitions()

        XCTAssertEqual(coordinator.uiState.connectionMode, .wan, "Failed outside Wi-Fi probe must fall back to WAN")
        XCTAssertEqual(coordinator.autoProbeFailedNetworkKeySnapshot, coffeeWifiSnap.networkKey)

        // Re-emitting the SAME failed Coffee-Shop SSID must NOT loop back into LAN probing!
        let udpCallsAfterFallback = lanDiscovery.udpCallCount
        pathProvider.emit(coffeeWifiSnap)
        try await Task.sleep(nanoseconds: 100_000_000)
        await coordinator.awaitPendingTransitions()
        XCTAssertEqual(lanDiscovery.udpCallCount, udpCallsAfterFallback, "Must NOT re-probe failed outside Wi-Fi in an infinite loop")

        // Phase B: User walks onto Home Wi-Fi (new SSID/subnet networkKey) where PC IS reachable!
        lanDiscovery.udpOutcome = .found(
            DiscoveredBridgeEndpoint(host: "192.168.1.100", port: 18791, deviceId: "bridge-lan", deviceName: "HOME-PC")
        )
        pathProvider.emit(homeWifiSnap)
        try await Task.sleep(nanoseconds: 180_000_000)
        await coordinator.awaitPendingTransitions()

        XCTAssertNil(coordinator.autoProbeFailedNetworkKeySnapshot, "Switching to a new SSID must unlock autoProbeFailedNetworkKey")
        XCTAssertEqual(coordinator.uiState.connectionMode, .lan)

        // Verify strict Single-Active-Socket invariant & Close 1000 on every superseded socket!
        let allConns = wsFactory.connections
        let runningConns = allConns.filter { $0.isRunning }
        let closedConns = allConns.filter { !$0.isRunning }

        XCTAssertEqual(runningConns.count, 1, "Exactly ONE WebSocket connection may remain active after flapping storm")
        XCTAssertEqual(runningConns.first?.options.mode, .lan)
        XCTAssertFalse(closedConns.isEmpty)
        for closed in closedConns {
            XCTAssertEqual(closed.closedWith?.code, 1000, "Every superseded socket must close exclusively with code 1000")
        }

        await coordinator.awaitStop()
    }

    // MARK: - 2. Exact 1199ms Keep-Alive vs 1200ms Half-Open Zombie Reconstruction (Zero False Red Error)

    func testExact1199msKeepAliveVs1200msHalfOpenZombieReconstructionZeroFalseError() async throws {
        let prefs = makeIsolatedPreferences()
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        _ = try vault.ensureDeviceId()
        try vault.saveWanPairing(deviceToken: String(repeating: "a", count: 64), pairedBridgeId: "bridge-z")

        let clock = SteppedClock(initialMs: 1_800_000_000_000)
        let wsFactory = MockWebSocketClientFactory()
        let path = MockNetworkPathProvider(
            initial: PhysicalNetworkSnapshot(kind: .cellular, networkKey: "cell:1", displayLabel: "5G/4G 移动网")
        )

        let wan = WANRelayTransport(
            preferences: prefs,
            vault: vault,
            ledger: OutboundRequestLedger(fileURL: nil),
            logger: SanitizedLocalLogger(logDirectoryURL: makeTempURL("logs2")),
            wsFactory: wsFactory,
            pathProvider: path,
            nowMsProvider: { clock.now() }
        )

        let stateRecorder = UIStateHistoryRecorder()
        let stateWatchTask = Task {
            for await st in wan.uiStateStream {
                stateRecorder.record(st)
            }
        }
        defer { stateWatchTask.cancel() }

        await wan.start()
        try await Task.sleep(nanoseconds: 50_000_000)
        let sock1 = try XCTUnwrap(wsFactory.latestConnection)
        sock1.simulateOpen()
        sock1.simulateServerText(
            #"{"v":1,"type":"hello.ack","reqId":"h1","ts":1800000000000,"payload":{"role":"phone","deviceId":"d1","paired":true,"peerOnline":true}}"#
        )
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(wan.currentUiState.socketStatus, .connected)

        // Sub-case A: Foreground resume Ping answered at exact 1199ms -> stays online without reconnect!
        clock.advance(by: 10_000)
        let resume1Start = clock.now()
        await wan.resumeFromForeground(forceImmediateReconnect: false, trigger: .foregroundResume)
        XCTAssertEqual(sock1.controlPingCount, 1)

        clock.advance(by: 1_199) // Exact 1199ms boundary (< 1200ms)
        let graceOutcome = await wan.evaluateActiveZombieProbe()
        XCTAssertEqual(graceOutcome, .withinGraceWindow(elapsedMs: 1_199))
        XCTAssertEqual(wsFactory.connections.count, 1, "Must NOT tear down socket at 1199ms")

        // Pong arrives at 1199ms
        sock1.simulateServerText(
            "{\"v\":1,\"type\":\"pong\",\"reqId\":\"p1\",\"ts\":\(clock.now()),\"payload\":{\"clientTs\":\(resume1Start),\"peerOnline\":true}}"
        )
        try await Task.sleep(nanoseconds: 40_000_000)
        let healthyOutcome = await wan.evaluateActiveZombieProbe()
        XCTAssertEqual(healthyOutcome, .healthyPongReceivedWithinWindow)
        XCTAssertEqual(wsFactory.connections.count, 1)
        XCTAssertEqual(wan.currentUiState.latencyMs, 1_199)

        // Sub-case B: Next foreground resume hits a silent half-open zombie -> at 1200ms immediately destroys & rebuilds!
        clock.advance(by: 20_000)
        await wan.resumeFromForeground(forceImmediateReconnect: false, trigger: .foregroundResume)
        XCTAssertEqual(sock1.controlPingCount, 2)

        clock.advance(by: 1_200) // Exact 1200ms cutoff
        let zombieOutcome = await wan.evaluateActiveZombieProbe()
        XCTAssertEqual(zombieOutcome, .zombieDetectedAndReconnected(elapsedMs: 1_200))
        XCTAssertEqual(sock1.closedWith?.code, 1000, "Dead zombie socket must be closed cleanly with 1000")

        // Wait briefly for 0ms-backoff reconnect loop to create sock2 and complete handshake
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(wsFactory.connections.count, 2, "Must immediately dial replacement WebSocket with 0ms backoff")
        let sock2 = try XCTUnwrap(wsFactory.latestConnection)
        XCTAssertFalse(sock1 === sock2)
        sock2.simulateOpen()
        sock2.simulateServerText(
            "{\"v\":1,\"type\":\"hello.ack\",\"reqId\":\"h2\",\"ts\":\(clock.now()),\"payload\":{\"role\":\"phone\",\"deviceId\":\"d1\",\"paired\":true,\"peerOnline\":true}}"
        )
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(wan.currentUiState.socketStatus, .connected)
        XCTAssertTrue(wan.currentUiState.desktopOnline)

        // Verify ZERO false red error states (`socketStatus == .error` or non-nil `lastError`) throughout the entire probe & rebuild!
        let history = stateRecorder.snapshot()
        XCTAssertFalse(history.isEmpty)
        for st in history {
            XCTAssertNotEqual(st.socketStatus, .error, "Zero false red disconnect errors allowed during zombie recovery")
            XCTAssertNil(st.lastError, "lastError must remain nil throughout silent zombie reconstruction")
        }

        await wan.stop()
    }

    // MARK: - 3. Self-Signed TLS Strict Hostname Binding & Spoofed Certificate Interception

    func testSelfSignedTLSStrictHostBindingAcceptsConfiguredHostAndRejectsSpoofedHostCertificates() {
        // 1. Exact bare IPv4 match when allowSelfSignedTLS == true -> Accepted
        let validIPv4 = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "203.0.113.10",
            challengedHost: "203.0.113.10",
            leafCommonName: "203.0.113.10",
            sanHosts: ["203.0.113.10", "127.0.0.1"]
        )
        XCTAssertEqual(validIPv4, .acceptSelfSignedForBoundHost(host: "203.0.113.10"))

        // 2. Valid domain / single-label wildcard match when allowSelfSignedTLS == true -> Accepted
        let validWildcard = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "relay.clawbridge.test",
            challengedHost: "relay.clawbridge.test",
            leafCommonName: "*.clawbridge.test"
        )
        XCTAssertEqual(validWildcard, .acceptSelfSignedForBoundHost(host: "relay.clawbridge.test"))

        // 3. Spoofed certificate presenting another host/IP even on matching challengedHost -> IMMEDIATELY REJECTED!
        let spoofedCertDomain = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "203.0.113.10",
            challengedHost: "203.0.113.10",
            leafCommonName: "evil.attacker.example",
            sanHosts: ["198.51.100.99"]
        )
        if case .rejectHandshake(let reason) = spoofedCertDomain {
            XCTAssertTrue(reason.contains("spoofed_cert_host"))
        } else {
            XCTFail("Spoofed certificate CN/SAN for another host MUST be rejected immediately")
        }

        // 4. Redirect / proxy SNI challenge host mismatch -> IMMEDIATELY REJECTED even when allowSelfSignedTLS == true!
        let mismatchedChallengeHost = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "relay.clawbridge.test",
            challengedHost: "mitm.other-domain.net",
            leafCommonName: "mitm.other-domain.net"
        )
        if case .rejectHandshake(let reason) = mismatchedChallengeHost {
            XCTAssertTrue(reason.contains("challenge_host_mismatch"))
        } else {
            XCTFail("Mismatched challengedHost MUST be rejected immediately")
        }

        // 5. Wildcard pattern must NEVER match bare IPv4 literals or multi-level subdomains
        let illegalIPv4Wildcard = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "203.0.113.10",
            challengedHost: "203.0.113.10",
            leafCommonName: "*.0.113.10"
        )
        if case .rejectHandshake = illegalIPv4Wildcard {} else {
            XCTFail("Wildcard cert pattern must never match an IPv4 address")
        }

        // 5b. SAN-only spoofed X.509 certificate (leafCommonName == nil, SAN = ["evil.attacker.com"]) -> MUST REJECT!
        let sanOnlySpoofPolicy = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: true,
            configuredHost: "203.0.113.10",
            challengedHost: "203.0.113.10",
            leafCommonName: nil,
            sanHosts: ["evil.attacker.com"]
        )
        if case .rejectHandshake(let reason) = sanOnlySpoofPolicy {
            XCTAssertTrue(reason.contains("spoofed_cert_host"))
        } else {
            XCTFail("SAN-only certificate with spoofed SAN and nil CN MUST be rejected")
        }

        // Runtime SecTrust fallback check: when sslPinnedTrustPassed == false and leafCommonName == nil (modern SAN-only spoofed cert),
        // fallback MUST return false (never bypass via nil CN!), and legacy CN fallback requires BOTH matching CN AND basicX509 signature validity!
        XCTAssertFalse(
            WANServerTrustPolicyEvaluator.shouldAcceptPinnedOrLegacyCNTrust(
                boundHost: "203.0.113.10",
                sslPinnedTrustPassed: false,
                basicX509PinnedPassed: true,
                leafCommonName: nil
            ),
            "SAN-only spoofed cert with leafCommonName == nil MUST NEVER bypass evaluateSelfSignedPinnedTrust failure"
        )
        XCTAssertFalse(
            WANServerTrustPolicyEvaluator.shouldAcceptPinnedOrLegacyCNTrust(
                boundHost: "203.0.113.10",
                sslPinnedTrustPassed: false,
                basicX509PinnedPassed: false,
                leafCommonName: "203.0.113.10"
            ),
            "Expired or invalid-signature legacy CN cert MUST be rejected when basicX509PinnedPassed == false"
        )
        XCTAssertTrue(
            WANServerTrustPolicyEvaluator.shouldAcceptPinnedOrLegacyCNTrust(
                boundHost: "203.0.113.10",
                sslPinnedTrustPassed: false,
                basicX509PinnedPassed: true,
                leafCommonName: "203.0.113.10"
            )
        )

        // 6. allowSelfSignedTLS == false requires standard OS CA chain validation
        let standardCA = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: .wan,
            allowSelfSignedTLS: false,
            configuredHost: "relay.clawbridge.test",
            challengedHost: "relay.clawbridge.test",
            leafCommonName: "relay.clawbridge.test"
        )
        XCTAssertEqual(standardCA, .requireStandardSystemCATrust)
    }

    // MARK: - 4. Multi-Round Kill + Network Switch Compound Ledger Reconciliation (Zero Non-Idempotent Replay)

    @MainActor
    func testMultiRoundKillAndNetworkSwitchCompoundLedgerReconcilesZeroWriteReplay() async throws {
        let ledgerURL = makeTempURL("compound_ledger.json")
        defer { try? FileManager.default.removeItem(at: ledgerURL) }

        let forbiddenWriteTypes: Set<String> = [
            ProtocolMessageType.approvalRespond.rawValue,
            ProtocolMessageType.chatSend.rawValue,
            ProtocolMessageType.quickCommand.rawValue,
            ProtocolMessageType.projectCreate.rawValue,
            ProtocolMessageType.uploadComplete.rawValue,
            ProtocolMessageType.uploadChunk.rawValue,
        ]

        // Step 1: Pre-crash process stages all 5 non-idempotent mutation types in-flight at T = 10_000ms
        do {
            let preKillLedger = OutboundRequestLedger(
                fileURL: ledgerURL,
                maxEntries: 500,
                uncertainTimeoutMs: 60_000,
                reconcileCrashOnInit: false,
                nowMs: 10_000
            )
            // 3 approvals: ap-done (executed by bridge), ap-expired (timed out), ap-active (still waiting on bridge)
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-ap-done",
                type: "approval.respond",
                policy: .nonReplayableMutation(semanticKey: "approval:ap-done"),
                nowMs: 10_000
            )
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-ap-expired",
                type: "approval.respond",
                policy: .nonReplayableMutation(semanticKey: "approval:ap-expired"),
                nowMs: 10_010
            )
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-ap-active",
                type: "approval.respond",
                policy: .nonReplayableMutation(semanticKey: "approval:ap-active"),
                nowMs: 10_020
            )
            // Plus chat.send, quick.command, project.create, upload.complete
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-chat-1",
                type: "chat.send",
                policy: .nonReplayableMutation(semanticKey: nil),
                nowMs: 10_030
            )
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-quick-1",
                type: "quick.command",
                policy: .nonReplayableMutation(semanticKey: nil),
                nowMs: 10_040
            )
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-proj-1",
                type: "project.create",
                policy: .nonReplayableMutation(semanticKey: nil),
                nowMs: 10_050
            )
            _ = preKillLedger.registerSendAttempt(
                reqId: "req-upload-1",
                type: "upload.complete",
                policy: .nonReplayableMutation(semanticKey: "upload_complete:up-99"),
                nowMs: 10_060
            )
            XCTAssertTrue(preKillLedger.hasInFlightMutations)
        }

        // Step 2: Process force-killed & relaunched on Home Wi-Fi (T = 30_000ms), then switches to 5G WAN (T = 100_000ms)
        let clock = SteppedClock(initialMs: 30_000)
        let prefs = makeIsolatedPreferences()
        prefs.relayUrl = "wss://relay.clawbridge.test"
        prefs.autoNetworkSwitch = true

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        try vault.saveWanPairing(deviceToken: String(repeating: "c", count: 64), pairedBridgeId: "bridge-wan")
        try vault.saveLanToken(String(repeating: "d", count: 64))

        let relaunchedLedger = OutboundRequestLedger(
            fileURL: ledgerURL,
            maxEntries: 500,
            uncertainTimeoutMs: 60_000,
            reconcileCrashOnInit: true,
            nowMs: clock.now()
        )
        XCTAssertFalse(relaunchedLedger.hasInFlightMutations, "Cold launch must convert all inFlight mutations to uncertainAfterCrash")

        let homeWifi = PhysicalNetworkSnapshot(kind: .wifi, networkKey: "wifi:en0:192.168.1.50/24:1", displayLabel: "Wi-Fi", bsdInterfaceName: "en0")
        let cell5G = PhysicalNetworkSnapshot(kind: .cellular, networkKey: "cell:5g", displayLabel: "5G/4G 移动网")
        let pathProvider = MockNetworkPathProvider(initial: homeWifi)
        let wsFactory = MockWebSocketClientFactory()
        let lanDiscovery = MockLANDiscoveryDriver()
        lanDiscovery.udpOutcome = .found(
            DiscoveredBridgeEndpoint(host: "192.168.1.10", port: 18791, deviceId: "bridge-lan", deviceName: "PC")
        )

        let coordinator = DualModeConnectionCoordinator(
            preferences: prefs,
            vault: vault,
            ledger: relaunchedLedger,
            logger: SanitizedLocalLogger(logDirectoryURL: makeTempURL("logs4")),
            pathObserver: pathProvider,
            wsFactory: wsFactory,
            lanDiscoveryDriver: lanDiscovery,
            bgDriver: MockBackgroundTaskDriver(),
            handoverDebounceMs: 30,
            nowMsProvider: { clock.now() }
        )

        // Connect Round 1 on LAN after kill
        await coordinator.awaitStart()
        try await Task.sleep(nanoseconds: 70_000_000)
        let lanSock = try XCTUnwrap(wsFactory.latestConnection)
        lanSock.simulateOpen()
        lanSock.simulateServerText(
            #"{"v":1,"type":"auth.ack","reqId":"a1","ts":30010,"payload":{"ok":true,"bridgeDeviceId":"bridge-lan","bridgeDeviceName":"PC"}}"#
        )
        try await Task.sleep(nanoseconds: 50_000_000)

        // Stage another mid-flight chat.send right before sudden network cut + switch to 5G WAN (T = 100_000ms > 60_000ms timeout for Round 1 items)
        _ = coordinator.sendRawEnvelope(
            type: "chat.send",
            payloadJSON: #"{"sessionId":"s1","source":"codex","text":"mid-flight before cut"}"#,
            reqId: "req-chat-round2",
            policy: .nonReplayableMutation(semanticKey: nil)
        )
        try await Task.sleep(nanoseconds: 30_000_000)

        clock.advance(by: 70_000) // Now T = 100_000ms
        pathProvider.emit(cell5G)
        try await Task.sleep(nanoseconds: 120_000_000)
        await coordinator.awaitPendingTransitions()

        let wanSock = try XCTUnwrap(wsFactory.latestConnection)
        XCTAssertEqual(wanSock.options.mode, .wan)
        wanSock.simulateOpen()
        wanSock.simulateServerText(
            #"{"v":1,"type":"hello.ack","reqId":"h1","ts":100010,"payload":{"role":"phone","deviceId":"d1","paired":true,"peerOnline":true}}"#
        )
        try await Task.sleep(nanoseconds: 60_000_000)

        // CRITICAL VERIFICATION: 0 non-idempotent write frames auto-replayed on WAN reconnect socket!
        let wanSentTypes = wanSock.parsedSentEnvelopes().compactMap { $0["type"] as? String }
        for sentType in wanSentTypes {
            XCTAssertFalse(
                forbiddenWriteTypes.contains(sentType),
                "Forbidden non-idempotent write frame \(sentType) MUST NEVER be auto-replayed on reconnect!"
            )
        }

        // Also verify Round 1 post-kill LAN socket sent 0 pre-kill write frames (only req-chat-round2 explicitly triggered AFTER auth)
        let lanAutoFramesBeforeExplicitSend = lanSock.parsedSentEnvelopes()
            .filter { ($0["reqId"] as? String) != "req-chat-round2" }
            .compactMap { $0["type"] as? String }
        for sentType in lanAutoFramesBeforeExplicitSend {
            XCTAssertFalse(forbiddenWriteTypes.contains(sentType))
        }

        // Step 3: Bridge sends `approval.list` snapshot on WAN reconnect:
        // - `ap-done` is absent (already executed by bridge -> reconciled to `.acked`, permanently locked!)
        // - `ap-expired` has `expiresAt: 50_000 <= 100_000` (marked `.expiredOrTimedOut`)
        // - `ap-active` has `expiresAt: 500_000 > 100_000` (unlocked to `.failedError` so user can approve fresh)
        // - Pre-kill chat/quick/project/upload (age 90_000ms >= 60_000ms timeout) -> swept to `.expiredOrTimedOut`!
        wanSock.simulateServerText(
            #"{"v":1,"type":"approval.list","reqId":"alist-1","ts":100050,"payload":{"approvals":[{"approvalId":"ap-expired","sessionId":"s1","source":"codex","project":"p","title":"t","commandPreview":"rm -rf tmp","riskLevel":"high","createdAt":10000,"expiresAt":50000},{"approvalId":"ap-active","sessionId":"s1","source":"codex","project":"p","title":"t2","commandPreview":"git status","riskLevel":"low","createdAt":95000,"expiresAt":500000}]}}"#
        )
        try await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-ap-done")?.state, .acked)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-ap-expired")?.state, .expiredOrTimedOut)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-ap-active")?.state, .failedError)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-chat-1")?.state, .expiredOrTimedOut)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-quick-1")?.state, .expiredOrTimedOut)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-proj-1")?.state, .expiredOrTimedOut)
        XCTAssertEqual(relaunchedLedger.entry(forReqId: "req-upload-1")?.state, .expiredOrTimedOut)

        // Attempting to re-submit completed `ap-done` is blocked permanently, whereas still-active `ap-active` is permitted!
        let blockedDone = relaunchedLedger.registerSendAttempt(
            reqId: "req-ap-done-dup",
            type: "approval.respond",
            policy: .nonReplayableMutation(semanticKey: "approval:ap-done"),
            nowMs: clock.now()
        )
        if case .success = blockedDone {
            XCTFail("Completed approval ap-done must remain permanently locked after approval.list reconciliation")
        }

        let allowedActive = relaunchedLedger.registerSendAttempt(
            reqId: "req-ap-active-retry",
            type: "approval.respond",
            policy: .nonReplayableMutation(semanticKey: "approval:ap-active"),
            nowMs: clock.now()
        )
        if case .failure(let err) = allowedActive {
            XCTFail("Unexpired pending approval ap-active should be unlocked for explicit user decision, got \(err)")
        }

        await coordinator.awaitStop()
    }
}

// MARK: - Deterministic Helpers

private final class SteppedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(initialMs: Int64) { self.current = initialMs }

    func now() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by deltaMs: Int64) {
        lock.lock()
        current += deltaMs
        lock.unlock()
    }
}

private final class UIStateHistoryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ConnectionUiState] = []

    func record(_ state: ConnectionUiState) {
        lock.lock()
        items.append(state)
        lock.unlock()
    }

    func snapshot() -> [ConnectionUiState] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}
