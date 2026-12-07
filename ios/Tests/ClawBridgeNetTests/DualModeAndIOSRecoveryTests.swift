import XCTest
import ClawBridgeProtocol
import ClawBridgeSecurity
@testable import ClawBridgeNet

final class DualModeAndIOSRecoveryTests: XCTestCase {

    private func makeTempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("clawbridge_net_\(UUID().uuidString)_\(name)")
    }

    private func makeIsolatedPreferences() -> ConnectionPreferencesStore {
        let suite = "com.clawbridge.net.recovery.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        return ConnectionPreferencesStore(userDefaults: ud)
    }

    // MARK: - 1. Smart Auto-Network State Machine & VPN Penetration

    func testSmartAutoNetworkStateMachineSixScenariosAndVPNClassification() {
        let homeWifi = NetworkPathObserver.classifyCapabilities(
            epochOrHandle: 1,
            hasWifi: true,
            hasEthernet: false,
            hasCellular: false,
            isSatisfied: true,
            isVPNActive: true,
            bsdInterfaceName: "en0",
            subnetFingerprint: "192.168.1.23/255.255.255.0"
        )
        let cellular5G = NetworkPathObserver.classifyCapabilities(
            epochOrHandle: 2,
            hasWifi: false,
            hasEthernet: false,
            hasCellular: true,
            isSatisfied: true,
            isVPNActive: false
        )
        let coffeeWifi = NetworkPathObserver.classifyCapabilities(
            epochOrHandle: 3,
            hasWifi: true,
            hasEthernet: false,
            hasCellular: false,
            isSatisfied: true,
            isVPNActive: false,
            bsdInterfaceName: "en0",
            subnetFingerprint: "172.20.10.9/255.255.255.240"
        )

        // Penetrates utun VPN and still identifies physical Wi-Fi
        XCTAssertEqual(homeWifi.kind, .wifi)
        XCTAssertTrue(homeWifi.isVPNActive)
        XCTAssertEqual(cellular5G.kind, .cellular)
        XCTAssertNotEqual(homeWifi.networkKey, coffeeWifi.networkKey)

        // Case 1: 5G -> Home Wi-Fi switches WAN -> LAN auto probe
        let d1 = decideAutoNetworkAction(
            net: homeWifi,
            currentMode: .wan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: true,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: nil
        )
        if case .switchToLanAutoProbe = d1 {} else { XCTFail("Expected switchToLanAutoProbe") }

        // Case 2: Home Wi-Fi -> 5G Cellular switches LAN -> WAN
        let d2 = decideAutoNetworkAction(
            net: cellular5G,
            currentMode: .lan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: true,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: nil
        )
        if case .switchToWan = d2 {} else { XCTFail("Expected switchToWan") }

        // Case 3: Pure LAN-only user (no WAN configured/paired) on 5G stays on LAN
        let d3 = decideAutoNetworkAction(
            net: cellular5G,
            currentMode: .lan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: false,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: nil
        )
        XCTAssertEqual(d3, .keepCurrent)

        // Case 4: Outside Coffee-Shop Wi-Fi after failed auto-probe stays on WAN without infinite retry loop
        let d4 = decideAutoNetworkAction(
            net: coffeeWifi,
            currentMode: .wan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: true,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: coffeeWifi.networkKey
        )
        XCTAssertEqual(d4, .keepCurrent)

        // Case 5: Returning from Coffee-Shop Wi-Fi to Home Wi-Fi probes LAN again
        let d5 = decideAutoNetworkAction(
            net: homeWifi,
            currentMode: .wan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: true,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: coffeeWifi.networkKey
        )
        if case .switchToLanAutoProbe = d5 {} else { XCTFail("Expected switchToLanAutoProbe on Home Wi-Fi") }

        // Case 6: Manual tap on Home Wi-Fi pins WAN on homeWifi.networkKey until network changes
        let d6 = decideAutoNetworkAction(
            net: homeWifi,
            currentMode: .wan,
            autoNetworkSwitchEnabled: true,
            isWanConfiguredOrPaired: true,
            manualOverrideNetworkKey: homeWifi.networkKey,
            autoProbeFailedNetworkKey: nil
        )
        XCTAssertEqual(d6, .keepCurrent)
    }

    // MARK: - 2. OutboundRequestLedger Idempotency, PIN Retry Unlock & Force-Kill Zero-Replay

    func testOutboundRequestLedgerDeduplicationPinRequiredRetryAndCrashReconciliation() throws {
        let ledgerURL = makeTempURL("ledger.json")
        defer { try? FileManager.default.removeItem(at: ledgerURL) }

        let ledger = OutboundRequestLedger(fileURL: ledgerURL, maxEntries: 500, reconcileCrashOnInit: true, nowMs: 1_000)

        // 1. High-risk approval initially sent without PIN (or stale state) -> blocked from concurrent duplicate send while inFlight
        let payload1 = #"{"approvalId":"ap-101","sessionId":"s-1","decision":"approve","pinVerified":false}"#
        let policy1 = OutboundIdempotencyPolicy.inferred(forType: "approval.respond", payloadJSON: payload1)
        XCTAssertTrue((try? ledger.registerSendAttempt(reqId: "req-1", type: "approval.respond", policy: policy1, nowMs: 1_010).get()) != nil)

        // Duplicate semantic submission for same approvalId while inFlight MUST be rejected before touching wire!
        let dupWhileInFlight = ledger.registerSendAttempt(reqId: "req-2", type: "approval.respond", policy: policy1, nowMs: 1_020)
        if case .success = dupWhileInFlight {
            XCTFail("Duplicate approval.respond while inFlight must be blocked")
        }

        // 2. Bridge returns pin_required (ok: false) -> unlocks semantic key so PIN-verified retry is permitted!
        ledger.reconcileInboundFrame(
            type: "approval.ack",
            reqId: "req-1",
            rawText: #"{"v":1,"type":"approval.ack","reqId":"req-1","ts":1030,"payload":{"ok":false,"approvalId":"ap-101","code":"pin_required","message":"需要安全 PIN"}}"#,
            nowMs: 1_030
        )
        let pinVerifiedPayload = #"{"approvalId":"ap-101","sessionId":"s-1","decision":"approve","pinVerified":true}"#
        let retryAfterPin = ledger.registerSendAttempt(
            reqId: "req-3",
            type: "approval.respond",
            policy: .inferred(forType: "approval.respond", payloadJSON: pinVerifiedPayload),
            nowMs: 1_040
        )
        if case .failure(let reason) = retryAfterPin {
            XCTFail("PIN-verified retry after pin_required should succeed, got \(reason)")
        }

        // 3. Bridge acknowledges execution (ok: true) -> permanently locked as .acked in 500-entry ring buffer!
        ledger.reconcileInboundFrame(
            type: "approval.ack",
            reqId: "req-3",
            rawText: #"{"v":1,"type":"approval.ack","reqId":"req-3","ts":1050,"payload":{"ok":true,"approvalId":"ap-101","decision":"approve"}}"#,
            nowMs: 1_050
        )
        let postAckDup = ledger.registerSendAttempt(
            reqId: "req-4",
            type: "approval.respond",
            policy: .inferred(forType: "approval.respond", payloadJSON: pinVerifiedPayload),
            nowMs: 1_060
        )
        if case .success = postAckDup {
            XCTFail("Already-executed approvalId MUST NEVER be sent a second time")
        }

        // 4. Simulate Force-Kill mid-flight for ap-202 and chat-99 -> reload from disk transitions to .uncertainAfterCrash (zero replay!)
        _ = ledger.registerSendAttempt(
            reqId: "req-kill-ap",
            type: "approval.respond",
            policy: .nonReplayableMutation(semanticKey: "approval:ap-202"),
            nowMs: 2_000
        )
        _ = ledger.registerSendAttempt(
            reqId: "req-kill-chat",
            type: "chat.send",
            policy: .nonReplayableMutation(semanticKey: nil),
            nowMs: 2_005
        )

        let coldBootLedger = OutboundRequestLedger(fileURL: ledgerURL, maxEntries: 500, reconcileCrashOnInit: true, nowMs: 5_000)
        XCTAssertFalse(coldBootLedger.hasInFlightMutations)
        XCTAssertEqual(coldBootLedger.entry(forReqId: "req-kill-ap")?.state, .uncertainAfterCrash)
        XCTAssertEqual(coldBootLedger.entry(forReqId: "req-kill-chat")?.state, .uncertainAfterCrash)

        // When reconnect receives approval.list WITHOUT ap-202, bridge already executed it -> promoted to .acked!
        coldBootLedger.reconcileInboundFrame(
            type: "approval.list",
            reqId: "r-list",
            rawText: #"{"v":1,"type":"approval.list","reqId":"r-list","ts":5100,"payload":{"approvals":[]}}"#,
            nowMs: 5_100
        )
        XCTAssertEqual(coldBootLedger.entry(forReqId: "req-kill-ap")?.state, .acked)
    }

    // MARK: - 3. iOS 6-State Lifecycle FSM (.inactive Face ID Preservation + beginBackgroundTask Drain + Fast Resume)

    func testIOSLifecyclePreservesFaceIDInactiveDrainsBackgroundAndCalculatesFastReconnect() async {
        let bgDriver = MockBackgroundTaskDriver()
        let clock = LockedNetTestClock(100_000)
        let lifecycle = IOSConnectionLifecycleManager(
            bgDriver: bgDriver,
            nowMsProvider: { clock.now() }
        )

        // 1. Face ID sheet triggers .inactive -> keeps state .foregroundInactive without suspending socket
        await lifecycle.enterInactive()
        let inactiveState = await lifecycle.state
        XCTAssertEqual(inactiveState, .foregroundInactive)

        // 2. Entering .background acquires beginBackgroundTask, waits until pending mutation clears, then suspends & ends ticket
        let pendingBox = AtomicFlagBox(value: true)
        let didSuspendBox = AtomicFlagBox(value: false)

        let bgTask = Task {
            await lifecycle.enterBackground(
                hasPendingWork: { pendingBox.get() },
                onReadyToSuspend: { didSuspendBox.set(true) }
            )
        }

        try? await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(bgDriver.begunTickets.count, 1)
        XCTAssertEqual(bgDriver.endedTickets.count, 0, "Background ticket must remain held while in-flight mutation drains")

        pendingBox.set(false)
        await bgTask.value
        XCTAssertTrue(didSuspendBox.get())
        XCTAssertEqual(bgDriver.endedTickets.count, 1, "endBackgroundTask MUST be called once drained to prevent 0x8badf00d")

        // 3. Suspended >= 75s on WAN -> foreground resume demands 0ms immediate reconnect without waiting for zombie ping timeout
        clock.advance(by: 80_000)
        let resumeInfo = await lifecycle.beginForegroundRecovery(activeMode: .wan)
        XCTAssertTrue(resumeInfo.wasSuspended)
        XCTAssertTrue(resumeInfo.forceImmediateReconnect)
        await lifecycle.markForegroundActive()
    }

    // MARK: - 4. DualModeConnectionCoordinator Outside-Wi-Fi Auto Fallback & Single-Active-Socket Guarantee

    @MainActor
    func testCoordinatorOutsideWifiAutoFallbackAndSingleActiveTransport() async throws {
        let prefs = makeIsolatedPreferences()
        prefs.relayUrl = "wss://relay.clawbridge.test"
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        try vault.saveWanPairing(deviceToken: String(repeating: "e", count: 64), pairedBridgeId: "bridge-wan")

        let coffeeWifi = PhysicalNetworkSnapshot(
            kind: .wifi,
            networkKey: "wifi:en0:172.20.10.2/28:1",
            displayLabel: "Wi-Fi",
            bsdInterfaceName: "en0"
        )
        let pathProvider = MockNetworkPathProvider(initial: coffeeWifi)
        let wsFactory = MockWebSocketClientFactory()
        let lanDiscovery = MockLANDiscoveryDriver()
        lanDiscovery.udpOutcome = .notFound // Coffee-shop Wi-Fi has no PC!

        let coordinator = DualModeConnectionCoordinator(
            preferences: prefs,
            vault: vault,
            ledger: OutboundRequestLedger(fileURL: nil),
            logger: SanitizedLocalLogger(logDirectoryURL: makeTempURL("logs")),
            pathObserver: pathProvider,
            wsFactory: wsFactory,
            lanDiscoveryDriver: lanDiscovery,
            bgDriver: MockBackgroundTaskDriver()
        )
        coordinator.recordActiveOpenSession(sessionId: "sess-keep-alive", source: "codex")

        // Auto-switch probes LAN first on Wi-Fi, sees lanDiscoveryFailed, and automatically falls back to WAN!
        await coordinator.awaitStart()
        try await Task.sleep(nanoseconds: 180_000_000)

        XCTAssertEqual(coordinator.uiState.connectionMode, .wan)
        XCTAssertEqual(lanDiscovery.udpCallCount, 1, "Outside Wi-Fi auto-probe must do 0 retries and fall back cleanly without looping")
        XCTAssertEqual(wsFactory.connections.last?.options.mode, .wan)

        await coordinator.awaitStop()
    }

    func testExtensionSafeNoOpBackgroundDriverAndMainAppConvenienceInit() async {
        let noOpDriver = NoOpBackgroundTaskAssertionDriver()
        XCTAssertNil(noOpDriver.beginTask(name: "ext-test", onExpiration: {}))
        XCTAssertEqual(noOpDriver.remainingBackgroundSeconds(), 0)
        noOpDriver.endTask(BackgroundTaskTicket(rawValue: 42))

        let clock = LockedNetTestClock(10_000)
        let extSafeLifecycle = IOSConnectionLifecycleManager(
            bgDriver: noOpDriver,
            nowMsProvider: { clock.now() }
        )
        let suspendedBox = AtomicFlagBox(value: false)
        await extSafeLifecycle.enterBackground(
            hasPendingWork: { false },
            onReadyToSuspend: { suspendedBox.set(true) }
        )
        XCTAssertTrue(suspendedBox.get())
        clock.advance(by: 50_000)
        let recovery = await extSafeLifecycle.beginForegroundRecovery(activeMode: .lan)
        XCTAssertTrue(recovery.wasSuspended)
        XCTAssertTrue(recovery.forceImmediateReconnect)
    }
}

private final class LockedNetTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64
    init(_ initialMs: Int64) { self.currentMs = initialMs }
    func now() -> Int64 { lock.lock(); defer { lock.unlock() }; return currentMs }
    func advance(by deltaMs: Int64) { lock.lock(); currentMs += deltaMs; lock.unlock() }
}

private final class AtomicFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(value: Bool) { self.value = value }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: Bool) { lock.lock(); value = next; lock.unlock() }
}
