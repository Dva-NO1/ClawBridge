import XCTest
import ClawBridgeProtocol
import ClawBridgeSecurity
@testable import ClawBridgeNet

final class ClawBridgeNetTransportTests: XCTestCase {

    private func makeIsolatedPreferences() -> ConnectionPreferencesStore {
        let suite = "com.clawbridge.net.tests.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        return ConnectionPreferencesStore(userDefaults: ud)
    }

    private func makeVault() -> KeychainVault {
        KeychainVault(backend: InMemoryKeychainBackend())
    }

    private func makeLogger() -> SanitizedLocalLogger {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("cb_net_logs_\(UUID().uuidString)")
        return SanitizedLocalLogger(logDirectoryURL: tmpDir)
    }

    func testWANPlaintextWSBlockedOnPublicHostWhileLoopbackAndWSSAllowed() async throws {
        XCTAssertTrue(WANRelayTransport.isForbiddenPlaintextWANURL("ws://203.0.113.10:8443"))
        XCTAssertTrue(WANRelayTransport.isForbiddenPlaintextWANURL("ws://relay.clawbridge.test"))
        XCTAssertFalse(WANRelayTransport.isForbiddenPlaintextWANURL("ws://127.0.0.1:8787"))
        XCTAssertFalse(WANRelayTransport.isForbiddenPlaintextWANURL("ws://localhost:8787"))
        XCTAssertFalse(WANRelayTransport.isForbiddenPlaintextWANURL("wss://203.0.113.10:8443"))

        let prefs = makeIsolatedPreferences()
        prefs.userDefaults.set("ws://203.0.113.10:8443", forKey: ConnectionPreferencesStore.Keys.relayURL)
        let vault = makeVault()
        let ledger = OutboundRequestLedger(fileURL: nil)
        let wsFactory = MockWebSocketClientFactory()
        let path = MockNetworkPathProvider(
            initial: PhysicalNetworkSnapshot(kind: .cellular, networkKey: "cell:1", displayLabel: "5G/4G 移动网")
        )

        let wan = WANRelayTransport(
            preferences: prefs,
            vault: vault,
            ledger: ledger,
            logger: makeLogger(),
            wsFactory: wsFactory,
            pathProvider: path
        )

        await wan.start()
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(wsFactory.connections.count, 0, "Plaintext public ws:// MUST be blocked before opening any socket")
        XCTAssertEqual(wan.currentUiState.socketStatus, .error)
        XCTAssertTrue(wan.currentUiState.lastError?.contains("wss://") == true)
        await wan.stop()
    }

    func testRelayConfigChangeRotatesDeviceIdAndClearsOnlyWANWhileKeepingLANCredentials() throws {
        let prefs = makeIsolatedPreferences()
        let vault = makeVault()

        let initialDeviceId = try vault.ensureDeviceId()
        let wanToken = String(repeating: "a", count: 64)
        let lanToken = String(repeating: "b", count: 64)
        try vault.saveWanPairing(deviceToken: wanToken, pairedBridgeId: "bridge-wan-01")
        try vault.saveLanToken(lanToken)

        // Bare public IPv4 automatically enables trustSelfSigned when nil is passed
        let changed = try prefs.updateRelayConfig(newUrlRaw: "203.0.113.10:8443", trustSelfSigned: nil, vault: vault)
        XCTAssertTrue(changed)
        XCTAssertEqual(prefs.relayUrl, "wss://203.0.113.10:8443")
        XCTAssertTrue(prefs.trustSelfSigned)

        // WAN credentials wiped + deviceId rotated, while LAN token remains 100% intact!
        XCTAssertFalse(vault.wanSnapshot().isPaired)
        XCTAssertNotEqual(vault.currentDeviceId, initialDeviceId)
        XCTAssertEqual(vault.getLanToken(), lanToken)
    }

    func testWANHandshakeClientModeGatingPresencePongAndVersionMismatch() async throws {
        let prefs = makeIsolatedPreferences()
        let vault = makeVault()
        _ = try vault.ensureDeviceId()
        try vault.saveWanPairing(
            deviceToken: String(repeating: "c", count: 64),
            pairedBridgeId: "bridge-01"
        )
        let ledger = OutboundRequestLedger(fileURL: nil)
        let wsFactory = MockWebSocketClientFactory()
        let path = MockNetworkPathProvider(
            initial: PhysicalNetworkSnapshot(kind: .cellular, networkKey: "cell:1", displayLabel: "5G/4G 移动网")
        )

        let nowMs = ManagedClockBox(now: 1_700_000_000_000)
        let wan = WANRelayTransport(
            preferences: prefs,
            vault: vault,
            ledger: ledger,
            logger: makeLogger(),
            wsFactory: wsFactory,
            pathProvider: path,
            nowMsProvider: { nowMs.read() }
        )

        await wan.start()
        try await Task.sleep(nanoseconds: 60_000_000)

        let sock = try XCTUnwrap(wsFactory.latestConnection)
        sock.simulateOpen()
        try await Task.sleep(nanoseconds: 50_000_000)

        // First outbound frame on WAN MUST be `hello`
        let afterOpenTypes = sock.parsedSentEnvelopes().compactMap { $0["type"] as? String }
        XCTAssertEqual(afterOpenTypes.first, "hello")

        // 1. hello.ack with paired=true, peerOnline=false -> MUST NOT send client.mode yet (Spec v1.1 §3.4 #4)
        sock.simulateServerText(#"{"v":1,"type":"hello.ack","reqId":"r1","ts":1700000000010,"payload":{"role":"phone","deviceId":"d1","paired":true,"pairId":"p1","peerDeviceId":"bridge-01","peerOnline":false}}"#)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(wan.currentUiState.paired)
        XCTAssertFalse(wan.currentUiState.desktopOnline)
        XCTAssertFalse(sock.parsedSentEnvelopes().contains { ($0["type"] as? String) == "client.mode" })

        // 2. presence online=true -> desktopOnline becomes true AND sends client.mode {"mode":"wan"}
        sock.simulateServerText(#"{"v":1,"type":"presence","reqId":"r2","ts":1700000000020,"payload":{"peer":"bridge","peerDeviceId":"bridge-01","online":true,"ts":1700000000020}}"#)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(wan.currentUiState.desktopOnline)
        XCTAssertTrue(sock.parsedSentEnvelopes().contains { ($0["type"] as? String) == "client.mode" })

        // 3. pong computes RTT = max(1, nowMs - clientTs)
        nowMs.advance(by: 42)
        sock.simulateServerText(#"{"v":1,"type":"pong","reqId":"r3","ts":1700000000042,"payload":{"clientTs":1700000000000,"peerOnline":true}}"#)
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(wan.currentUiState.latencyMs, 42)

        // 4. Version mismatch v=2 -> sets protocolError and replies protocol.error(version_mismatch)
        sock.simulateServerText(#"{"v":2,"type":"quota.data","reqId":"bad-v","ts":1700000000099,"payload":{}}"#)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNotNil(wan.currentUiState.protocolError)
        XCTAssertTrue(sock.parsedSentEnvelopes().contains {
            ($0["type"] as? String) == "protocol.error" && ($0["reqId"] as? String) == "bad-v"
        })

        // 5. hello.error(invalid_token) clears WAN credentials cleanly
        sock.simulateServerText(#"{"v":1,"type":"hello.error","reqId":"r4","ts":1700000000120,"payload":{"code":"invalid_token","message":"令牌失效"}}"#)
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertFalse(wan.currentUiState.paired)
        XCTAssertFalse(vault.wanSnapshot().isPaired)

        await wan.stop()
    }

    func testLANDirectDiscoveryPairingAndExplicitStopCode1001() async throws {
        let prefs = makeIsolatedPreferences()
        let vault = makeVault()
        _ = try vault.ensureDeviceId()
        let ledger = OutboundRequestLedger(fileURL: nil)
        let wsFactory = MockWebSocketClientFactory()
        let discovery = MockLANDiscoveryDriver()
        discovery.udpOutcome = .found(
            DiscoveredBridgeEndpoint(host: "192.168.1.50", port: 18791, deviceId: "bridge-pc", deviceName: "WIN-PC")
        )
        let path = MockNetworkPathProvider(
            initial: PhysicalNetworkSnapshot(kind: .wifi, networkKey: "wifi:en0:10.0.0.5/24:1", displayLabel: "Wi-Fi", bsdInterfaceName: "en0")
        )

        let lan = LANDirectTransport(
            preferences: prefs,
            vault: vault,
            ledger: ledger,
            logger: makeLogger(),
            wsFactory: wsFactory,
            discoveryDriver: discovery,
            pathProvider: path
        )

        // Unpaired start -> discovers via UDP 18792 and enters connected unpaired guide state
        await lan.start()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(lan.currentUiState.socketStatus, .connected)
        XCTAssertFalse(lan.currentUiState.paired)
        XCTAssertEqual(lan.currentUiState.lanConnectedHost, "192.168.1.50:18791")
        XCTAssertEqual(lan.currentUiState.lanDiscoveredDeviceName, "WIN-PC")

        // Submit 6-digit LAN pairing code -> opens socket and sends pair.request as FIRST frame
        await lan.submitPairingCode("805377")
        try await Task.sleep(nanoseconds: 60_000_000)
        let pairSock = try XCTUnwrap(wsFactory.latestConnection)
        pairSock.simulateOpen()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(pairSock.parsedSentEnvelopes().first?["type"] as? String, "pair.request")

        let issuedLanToken = String(repeating: "d", count: 64)
        pairSock.simulateServerText(
            #"{"v":1,"type":"pair.result","reqId":"lp1","ts":1700000000100,"payload":{"success":true,"lanToken":"\#(issuedLanToken)","bridgeDeviceId":"bridge-pc","bridgeDeviceName":"WIN-PC","bridgeOnline":true}}"#
        )
        try await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertTrue(lan.currentUiState.paired)
        XCTAssertTrue(lan.currentUiState.desktopOnline)
        XCTAssertEqual(vault.getLanToken(), issuedLanToken)
        XCTAssertTrue(pairSock.parsedSentEnvelopes().contains { ($0["type"] as? String) == "client.mode" })

        // Desktop explicitly stops LAN server (Close 1001) -> immediate clear error, no infinite loop!
        pairSock.simulateServerClose(code: 1001, reason: "lan_server_stopped")
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(lan.currentUiState.socketStatus, .error)
        XCTAssertTrue(lan.currentUiState.lanServerOffSuspected)

        await lan.stop()
    }
}

private final class ManagedClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var now: Int64

    init(now: Int64) { self.now = now }

    func read() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return now
    }

    func advance(by deltaMs: Int64) {
        lock.lock()
        now += deltaMs
        lock.unlock()
    }
}
