import Foundation
import ClawBridgeProtocol
import ClawBridgeSecurity
@testable import ClawBridgeNet

// MARK: - Deterministic In-Memory WebSocket & LAN Discovery Mocks for ClawBridgeNetTests

final class MockManagedWebSocketConnection: ManagedWebSocketConnectionProtocol, @unchecked Sendable {
    let options: WebSocketDialOptions
    let events: AsyncStream<WebSocketWireEvent>
    private let continuation: AsyncStream<WebSocketWireEvent>.Continuation

    private let lock = NSLock()
    private var _isRunning = true
    private(set) var sentTexts: [String] = []
    private(set) var controlPingCount = 0
    private(set) var closedWith: (code: Int, reason: String)?
    var shouldFailControlPing = false

    init(options: WebSocketDialOptions) {
        self.options = options
        var captured: AsyncStream<WebSocketWireEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(256)) { cont in
            captured = cont
        }
        self.continuation = captured
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    func sendText(_ text: String) async throws {
        lock.lock()
        let active = _isRunning
        if active {
            sentTexts.append(text)
        }
        lock.unlock()
        if !active {
            throw URLError(.networkConnectionLost)
        }
    }

    func sendControlPing() async throws {
        lock.lock()
        let fail = shouldFailControlPing || !_isRunning
        if !fail {
            controlPingCount += 1
        }
        lock.unlock()
        if fail {
            throw URLError(.networkConnectionLost)
        }
    }

    func close(code: Int, reason: String) {
        let shouldFinish: Bool = {
            lock.lock()
            defer { lock.unlock() }
            if !_isRunning { return false }
            _isRunning = false
            closedWith = (code, reason)
            return true
        }()
        if shouldFinish {
            continuation.yield(.closed(code: code, reason: reason))
            continuation.finish()
        }
    }

    func cancelImmediately() {
        close(code: 1006, reason: "cancelled")
    }

    // Test drivers
    func simulateOpen() {
        continuation.yield(.opened)
    }

    func simulateServerText(_ jsonText: String) {
        continuation.yield(.textFrame(jsonText))
    }

    func simulateServerBinary(bytes: Int = 16) {
        continuation.yield(.binaryFrameRejected(byteCount: bytes))
    }

    func simulateServerClose(code: Int, reason: String = "") {
        lock.lock()
        _isRunning = false
        closedWith = (code, reason)
        lock.unlock()
        continuation.yield(.closed(code: code, reason: reason))
        continuation.finish()
    }

    func simulateFailure(message: String, isTLS: Bool = false) {
        lock.lock()
        _isRunning = false
        lock.unlock()
        continuation.yield(.failed(errorDescription: message, isTLSHandshakeFailure: isTLS))
        continuation.finish()
    }

    func parsedSentEnvelopes() -> [[String: Any]] {
        lock.lock()
        let copy = sentTexts
        lock.unlock()
        return copy.compactMap { raw in
            guard let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return obj
        }
    }
}

final class MockWebSocketClientFactory: WebSocketClientFactoryProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var connections: [MockManagedWebSocketConnection] = []
    var onConnectionCreated: (@Sendable (MockManagedWebSocketConnection) -> Void)?

    func openConnection(_ options: WebSocketDialOptions) -> ManagedWebSocketConnectionProtocol {
        let conn = MockManagedWebSocketConnection(options: options)
        lock.lock()
        connections.append(conn)
        let hook = onConnectionCreated
        lock.unlock()
        hook?(conn)
        return conn
    }

    var latestConnection: MockManagedWebSocketConnection? {
        lock.lock()
        defer { lock.unlock() }
        return connections.last
    }
}

final class MockLANDiscoveryDriver: LANDiscoveryAndProbeDriverProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var healthzResult: DiscoveredBridgeEndpoint?
    var udpOutcome: LANDiscoveryOutcome = .notFound
    private(set) var healthzCallCount = 0
    private(set) var udpCallCount = 0

    func probeHealthzOnce(host: String, port: Int, timeoutSeconds: TimeInterval) async throws -> DiscoveredBridgeEndpoint? {
        lock.lock()
        healthzCallCount += 1
        let res = healthzResult
        lock.unlock()
        return res
    }

    func discoverViaUDPOnce(udpPort: Int, timeoutMs: Int, preferredBSDInterfaceName: String?) async -> LANDiscoveryOutcome {
        lock.lock()
        udpCallCount += 1
        let out = udpOutcome
        lock.unlock()
        return out
    }
}

final class MockNetworkPathProvider: NetworkPathProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PhysicalNetworkSnapshot
    private var continuations: [UUID: AsyncStream<PhysicalNetworkSnapshot>.Continuation] = [:]

    init(initial: PhysicalNetworkSnapshot) {
        self.snapshot = initial
    }

    func currentSnapshot() -> PhysicalNetworkSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    var snapshots: AsyncStream<PhysicalNetworkSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { cont in
            self.lock.lock()
            let cur = self.snapshot
            self.continuations[id] = cont
            self.lock.unlock()
            cont.yield(cur)
        }
    }

    func start() {}
    func stop() {}

    func emit(_ next: PhysicalNetworkSnapshot) {
        let targets: [AsyncStream<PhysicalNetworkSnapshot>.Continuation] = {
            lock.lock()
            defer { lock.unlock() }
            snapshot = next
            return Array(continuations.values)
        }()
        for cont in targets {
            cont.yield(next)
        }
    }
}

final class MockBackgroundTaskDriver: BackgroundTaskAssertionDriverProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var nextTicketId = 100
    var remainingSeconds: TimeInterval = 28.0
    private(set) var begunTickets: [BackgroundTaskTicket] = []
    private(set) var endedTickets: [BackgroundTaskTicket] = []
    private var expirationHandlers: [BackgroundTaskTicket: @Sendable () -> Void] = [:]

    func beginTask(name: String, onExpiration: @escaping @Sendable () -> Void) -> BackgroundTaskTicket? {
        lock.lock()
        defer { lock.unlock() }
        nextTicketId += 1
        let ticket = BackgroundTaskTicket(rawValue: nextTicketId)
        begunTickets.append(ticket)
        expirationHandlers[ticket] = onExpiration
        return ticket
    }

    func endTask(_ ticket: BackgroundTaskTicket) {
        lock.lock()
        endedTickets.append(ticket)
        expirationHandlers.removeValue(forKey: ticket)
        lock.unlock()
    }

    func remainingBackgroundSeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return remainingSeconds
    }

    func triggerExpiration(for ticket: BackgroundTaskTicket) {
        let handler: (@Sendable () -> Void)? = {
            lock.lock()
            defer { lock.unlock() }
            return expirationHandlers[ticket]
        }()
        handler?()
    }
}
