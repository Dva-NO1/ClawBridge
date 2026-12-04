import Foundation
import ClawBridgeProtocol
import ClawBridgeSecurity
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Pluggable LAN /healthz HTTP Probe & UDP 18792 Broadcast Driver

public enum LANDiscoveryOutcome: Sendable, Equatable {
    case found(DiscoveredBridgeEndpoint)
    case notFound
    case localNetworkPermissionDeniedSuspected(String)
}

public protocol LANDiscoveryAndProbeDriverProtocol: Sendable {
    func probeHealthzOnce(host: String, port: Int, timeoutSeconds: TimeInterval) async throws -> DiscoveredBridgeEndpoint?
    func discoverViaUDPOnce(
        udpPort: Int,
        timeoutMs: Int,
        preferredBSDInterfaceName: String?
    ) async -> LANDiscoveryOutcome
}

public final class SystemLANDiscoveryAndProbeDriver: LANDiscoveryAndProbeDriverProtocol {
    public init() {}

    public func probeHealthzOnce(host: String, port: Int, timeoutSeconds: TimeInterval) async throws -> DiscoveredBridgeEndpoint? {
        let healthzURLString = "http://\(host):\(port)/healthz"
        guard let url = URL(string: healthzURLString) else {
            return nil
        }

        let config = URLSessionConfiguration.ephemeral
        // Strictly disable system/VPN HTTP/SOCKS proxies and block cellular routing (1:1 parity with Android Proxy.NO_PROXY + WIFI binding)
        config.connectionProxyDictionary = [AnyHashable: Any]()
        config.allowsCellularAccess = false
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds

        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        req.httpMethod = "GET"
        req.allowsCellularAccess = false
        req.allowsExpensiveNetworkAccess = true
        req.allowsConstrainedNetworkAccess = true

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let ok = (obj["ok"] as? Bool) ?? false
        let enabled = (obj["lanEnabled"] as? Bool) ?? false
        guard ok && enabled else { return nil }
        let name = (obj["deviceName"] as? String) ?? ""
        return DiscoveredBridgeEndpoint(host: host, port: port, deviceName: name)
    }

    public func discoverViaUDPOnce(
        udpPort: Int,
        timeoutMs: Int,
        preferredBSDInterfaceName: String?
    ) async -> LANDiscoveryOutcome {
        await Task.detached(priority: .userInitiated) {
            Self.performBlockingBSDUDPDiscovery(
                udpPort: udpPort,
                timeoutMs: timeoutMs,
                preferredBSDInterfaceName: preferredBSDInterfaceName
            )
        }.value
    }

    private static func performBlockingBSDUDPDiscovery(
        udpPort: Int,
        timeoutMs: Int,
        preferredBSDInterfaceName: String?
    ) -> LANDiscoveryOutcome {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return .notFound }
        defer { _ = Darwin.close(fd) }

        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        // Force physical Wi-Fi / Ethernet BSD interface via IP_BOUND_IF so active utun VPN or 5G never hijacks UDP broadcast!
        let chosenIfaceName = preferredBSDInterfaceName ?? POSIXInterfaceInspector.primaryPhysicalLANInterface()?.name
        if let ifaceName = chosenIfaceName {
            var ifIdx = if_nametoindex(ifaceName)
            if ifIdx > 0 {
                _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIdx, socklen_t(MemoryLayout<UInt32>.size))
            }
        }

        let currentFlags = fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        var localAddr = sockaddr_in()
        localAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        localAddr.sin_family = sa_family_t(AF_INET)
        localAddr.sin_port = in_port_t(0).bigEndian
        localAddr.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &localAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        let payloadBytes = Array(ProtocolConstants.lanDiscoverMagic.utf8)
        let broadcastTargets = POSIXInterfaceInspector.collectLANBroadcastTargets()
        let startNs = DispatchTime.now().uptimeNanoseconds
        let totalBudgetNs = UInt64(max(200, timeoutMs)) * 1_000_000
        let midpointNs = startNs + (totalBudgetNs / 2)
        let deadlineNs = startNs + totalBudgetNs

        var burstCount = 0
        var permissionDeniedErrnoSeen = false
        var recvBuffer = [UInt8](repeating: 0, count: 2048)

        func sendBroadcastBurst() {
            for targetIP in broadcastTargets {
                var dst = sockaddr_in()
                dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dst.sin_family = sa_family_t(AF_INET)
                dst.sin_port = in_port_t(UInt16(clamping: udpPort)).bigEndian
                guard inet_pton(AF_INET, targetIP, &dst.sin_addr) == 1 else { continue }

                let sent = payloadBytes.withUnsafeBytes { rawBuf -> Int in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return withUnsafePointer(to: &dst) { dstPtr in
                        dstPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                            sendto(fd, base, payloadBytes.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent < 0 {
                    let err = errno
                    if err == EHOSTUNREACH || err == EACCES || err == EPERM {
                        permissionDeniedErrnoSeen = true
                    }
                }
            }
        }

        sendBroadcastBurst()
        burstCount = 1

        while DispatchTime.now().uptimeNanoseconds < deadlineNs {
            if burstCount < 2 && DispatchTime.now().uptimeNanoseconds >= midpointNs {
                sendBroadcastBurst()
                burstCount = 2
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remainingMs = Int32(max(10, min(150, (deadlineNs - DispatchTime.now().uptimeNanoseconds) / 1_000_000)))
            let ready = poll(&pfd, 1, remainingMs)
            if ready <= 0 { continue }

            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = recvBuffer.withUnsafeMutableBytes { bufPtr -> Int in
                guard let base = bufPtr.baseAddress else { return -1 }
                return withUnsafeMutablePointer(to: &senderAddr) { senderPtr in
                    senderPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        recvfrom(fd, base, bufPtr.count, 0, saPtr, &senderLen)
                    }
                }
            }
            guard bytesRead > 0 else { continue }

            let text = String(decoding: recvBuffer.prefix(bytesRead), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let jsonData = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let lanEnabled = obj["lanEnabled"] as? Bool,
                  lanEnabled else {
                continue
            }

            var ipChars = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &senderAddr.sin_addr, &ipChars, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let senderIP = String(cString: ipChars)
            guard !senderIP.isEmpty else { continue }

            let discoveredPort = WANRelayTransport.jsonInt(obj["lanPort"]) ?? ProtocolConstants.defaultLANPort
            let devId = (obj["deviceId"] as? String) ?? ""
            let devName = (obj["deviceName"] as? String) ?? "ClawBridge-PC"
            return .found(
                DiscoveredBridgeEndpoint(
                    host: senderIP,
                    port: discoveredPort,
                    deviceId: devId,
                    deviceName: devName
                )
            )
        }

        if permissionDeniedErrnoSeen {
            return .localNetworkPermissionDeniedSuspected(
                "iOS 本地网络广播权限可能未授权：请在系统设置开启「本地网络」权限，或直接在下方输入电脑局域网 IP 直连（免组播权限）"
            )
        }
        return .notFound
        #else
        return .notFound
        #endif
    }
}

// MARK: - LANDirectTransport (ws://<ip>:18791 + /healthz + UDP 18792 + 15s Ping + Silent Auto-Heal)

public actor LANDirectTransport: ConnectionTransportProtocol {
    public static let defaultLANPort = 18791
    public static let defaultDiscoveryUDPPort = 18792
    public static let discoverMagic = "CLAWBRIDGE_DISCOVER v1"
    public static let discoveryMaxRetries = 2
    public static let normalDiscoveryTimeoutMs = 3_000
    public static let autoProbeDiscoveryTimeoutMs = 2_000
    public static let silentRecoveryDiscoveryTimeoutMs = 1_600

    private enum SocketExitKind: Sendable, Equatable {
        case stopped
        case serverExplicitOff
        case authOrRateRejected
        case pairingRetry
        case transientDrop
    }

    private let preferences: ConnectionPreferencesStore
    private let vault: KeychainVault
    private let ledger: OutboundRequestLedger
    private let logger: SanitizedLocalLogger
    private let wsFactory: WebSocketClientFactoryProtocol
    private let discoveryDriver: LANDiscoveryAndProbeDriverProtocol
    private let pathProvider: NetworkPathProviding
    private let discoveryUDPPort: Int
    private let nowMsProvider: @Sendable () -> Int64

    private let snapshotBox: FastTransportSnapshotBox
    private let stateHub = TransportStreamHub<ConnectionUiState>(bufferLimit: 64)
    private let frameHub = TransportStreamHub<InboundProtocolFrame>(bufferLimit: 512)
    private let recoveryHub = TransportStreamHub<ConnectionRecoveryEvent>(bufferLimit: 32)

    private var running = false
    private var pausedForBackground = false
    private var workerTask: Task<Void, Never>?
    private var pingLoopTask: Task<Void, Never>?
    private var backoffWakeContinuation: CheckedContinuation<Void, Never>?
    private var currentEndpoint: DiscoveredBridgeEndpoint?
    private var lastRxAtMs: Int64 = 0
    private var lastConnectAttemptStartMs: Int64 = 0
    private var pendingRecoveryTrigger: ConnectionRecoveryTrigger = .initialConnect
    private var activeZombieProbe: (socket: ManagedWebSocketConnectionProtocol, startedAtMs: Int64, baselineRxMs: Int64)?

    public init(
        preferences: ConnectionPreferencesStore,
        vault: KeychainVault,
        ledger: OutboundRequestLedger,
        logger: SanitizedLocalLogger,
        wsFactory: WebSocketClientFactoryProtocol = URLSessionWebSocketClientFactory(),
        discoveryDriver: LANDiscoveryAndProbeDriverProtocol = SystemLANDiscoveryAndProbeDriver(),
        pathProvider: NetworkPathProviding,
        discoveryUDPPort: Int = ProtocolConstants.defaultDiscoveryUDPPort,
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.preferences = preferences
        self.vault = vault
        self.ledger = ledger
        self.logger = logger
        self.wsFactory = wsFactory
        self.discoveryDriver = discoveryDriver
        self.pathProvider = pathProvider
        self.discoveryUDPPort = discoveryUDPPort
        self.nowMsProvider = nowMsProvider

        let snap = preferences.lanSnapshot(vault: vault)
        let initial = ConnectionUiState(
            connectionMode: .lan,
            socketStatus: .disconnected,
            relayUrl: preferences.relayUrl,
            paired: snap.isPaired,
            desktopOnline: false,
            networkTypeLabel: Self.formatLANNetworkLabel(pathProvider.currentSnapshot().kind),
            physicalNetworkKind: pathProvider.currentSnapshot().kind,
            autoNetworkSwitch: preferences.autoNetworkSwitch,
            lanKnownIp: snap.knownIp,
            lanManualHost: snap.manualHostOverride,
            lanPairedDeviceName: snap.bridgeDeviceName
        )
        self.snapshotBox = FastTransportSnapshotBox(initialState: initial)
    }

    // MARK: - Nonisolated Streams & Synchronous Send

    public nonisolated var currentUiState: ConnectionUiState {
        snapshotBox.currentState
    }

    public nonisolated var uiStateStream: AsyncStream<ConnectionUiState> {
        stateHub.makeStream(initialValue: snapshotBox.currentState)
    }

    public nonisolated var incomingFrames: AsyncStream<InboundProtocolFrame> {
        frameHub.makeStream()
    }

    public nonisolated var recoveryEvents: AsyncStream<ConnectionRecoveryEvent> {
        recoveryHub.makeStream()
    }

    @discardableResult
    public nonisolated func sendRawEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) -> Bool {
        let now = nowMsProvider()
        switch ledger.registerSendAttempt(reqId: reqId, type: type, policy: policy, nowMs: now) {
        case .failure(let reason):
            logger.warn("LANDirect", "Blocked duplicate outbound frame \(type)", meta: ["reqId": reqId, "reason": reason.message])
            return false
        case .success:
            break
        }

        let envelopeText = WANRelayTransport.composeEnvelopeJSON(type: type, reqId: reqId, ts: now, payloadJSON: payloadJSON)
        let ok = snapshotBox.enqueueTextIfConnected(envelopeText)
        if !ok {
            ledger.revertFailedImmediateSend(reqId: reqId, nowMs: now)
        }
        return ok
    }

    @discardableResult
    public func sendEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) async -> SendEnvelopeOutcome {
        let now = nowMsProvider()
        if case .failure(let reason) = ledger.registerSendAttempt(reqId: reqId, type: type, policy: policy, nowMs: now) {
            logger.warn("LANDirect", "Deduplicated outbound frame \(type)", meta: ["reqId": reqId, "reason": reason.message])
            return .deduplicatedDrop(reqId: reqId, reason: reason.message)
        }

        guard let sock = snapshotBox.currentSocket, sock.isRunning else {
            ledger.revertFailedImmediateSend(reqId: reqId, nowMs: now)
            return .rejectedSocketNotConnected
        }

        let envelopeText = WANRelayTransport.composeEnvelopeJSON(type: type, reqId: reqId, ts: now, payloadJSON: payloadJSON)
        do {
            try await sock.sendText(envelopeText)
            return .sent(reqId: reqId)
        } catch {
            ledger.revertFailedImmediateSend(reqId: reqId, nowMs: now)
            return .rejectedSocketNotConnected
        }
    }

    // MARK: - Lifecycle & Fast Auto-Probe

    public func start() async {
        running = true
        pausedForBackground = false
        if let task = workerTask, !task.isCancelled, snapshotBox.currentSocket != nil {
            return
        }
        launchConnectAttempt(preferManualOnly: false, fastAutoProbe: false)
    }

    /// Fast Wi-Fi probe (~100ms on Home Wi-Fi, <=3.1s on outside public Wi-Fi) so `DualModeConnectionCoordinator`
    /// can cleanly fall back to WAN Relay when the PC is not on the newly joined Wi-Fi.
    public func startAutoProbe() async {
        running = true
        pausedForBackground = false
        let st = snapshotBox.currentState
        if snapshotBox.currentSocket != nil && st.socketStatus == .connected && st.desktopOnline {
            return
        }
        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: "auto_probe_restart")
        launchConnectAttempt(preferManualOnly: false, fastAutoProbe: true)
    }

    public func stop(reason: String = "switched_to_wan") async {
        running = false
        pausedForBackground = false
        pingLoopTask?.cancel()
        pingLoopTask = nil
        workerTask?.cancel()
        workerTask = nil
        wakeBackoffIfWaiting()

        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: reason)
        ledger.markInFlightUncertainOnDisconnect(nowMs: nowMsProvider())

        let snap = preferences.lanSnapshot(vault: vault)
        publishState { st in
            st.socketStatus = .disconnected
            st.desktopOnline = false
            st.pairingBusy = false
            st.paired = snap.isPaired
            st.lanKnownIp = snap.knownIp
            st.lanManualHost = snap.manualHostOverride
            st.lanPairedDeviceName = snap.bridgeDeviceName
        }
    }

    public func suspendForBackground() async {
        pausedForBackground = true
        pingLoopTask?.cancel()
        pingLoopTask = nil
        wakeBackoffIfWaiting()
    }

    public func reconnectNow() async {
        guard running else { return }
        pausedForBackground = false
        activeZombieProbe = nil
        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: "reconnect_superseded")
        wakeBackoffIfWaiting()
        launchConnectAttempt(preferManualOnly: false, fastAutoProbe: false)
    }

    public func connectWithManualHost(_ rawInput: String) async {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Self.parseHostAndPort(trimmed) else {
            publishState { st in
                st.socketStatus = .error
                st.lastError = "请输入有效的局域网 IP 地址（例如 192.168.1.50 或 192.168.1.5:18791）"
            }
            return
        }
        preferences.lanManualHost = trimmed
        preferences.updateKnownLanEndpoint(host: parsed.host, port: parsed.port)
        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: "manual_host_override")
        running = true
        pausedForBackground = false
        launchConnectAttempt(preferManualOnly: true, fastAutoProbe: false)
    }

    public func sendPingNow() async {
        _ = await sendEnvelope(
            type: ProtocolMessageType.ping.rawValue,
            payloadJSON: "{}",
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    public func onForegroundResume() async {
        await resumeFromForeground(forceImmediateReconnect: false, trigger: .foregroundResume)
    }

    public func resumeFromForeground(
        forceImmediateReconnect: Bool,
        trigger: ConnectionRecoveryTrigger
    ) async {
        pausedForBackground = false
        pendingRecoveryTrigger = trigger
        guard running else {
            await start()
            return
        }

        let st = snapshotBox.currentState
        guard !forceImmediateReconnect,
              let sock = snapshotBox.currentSocket,
              sock.isRunning,
              st.socketStatus == .connected,
              (!st.paired || st.desktopOnline) else {
            await wakeOrReconnectImmediate()
            return
        }

        let startedAt = nowMsProvider()
        let baselineRx = lastRxAtMs
        do {
            try await sock.sendControlPing()
            let pingSent = await sendEnvelope(
                type: ProtocolMessageType.ping.rawValue,
                payloadJSON: "{}",
                reqId: UUID().uuidString.lowercased(),
                policy: .readOnlyQuery
            )
            if !pingSent.isSent {
                await reconnectNow()
                return
            }
        } catch {
            await reconnectNow()
            return
        }

        activeZombieProbe = (socket: sock, startedAtMs: startedAt, baselineRxMs: baselineRx)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: IOSConnectionLifecycleManager.foregroundZombieProbeTimeoutMs * 1_000_000)
            _ = await self?.evaluateActiveZombieProbe()
        }
    }

    @discardableResult
    public func evaluateActiveZombieProbe() async -> ZombieProbeOutcome {
        guard running, !pausedForBackground, let probe = activeZombieProbe else {
            return .noActiveProbe
        }
        guard snapshotBox.currentSocket === probe.socket else {
            activeZombieProbe = nil
            return .noActiveProbe
        }
        if lastRxAtMs > probe.baselineRxMs {
            activeZombieProbe = nil
            return .healthyPongReceivedWithinWindow
        }
        let elapsed = max(0, nowMsProvider() - probe.startedAtMs)
        let cutoff = Int64(IOSConnectionLifecycleManager.foregroundZombieProbeTimeoutMs)
        if elapsed < cutoff {
            return .withinGraceWindow(elapsedMs: elapsed)
        }
        activeZombieProbe = nil
        logger.warn("LANDirect", "Half-open LAN zombie socket timed out at \(elapsed)ms (>=1200ms); rebuilding silently")
        await reconnectNow()
        return .zombieDetectedAndReconnected(elapsedMs: elapsed)
    }

    public func notifyNetworkChanged(forceReconnect: Bool) async {
        let netSnap = pathProvider.currentSnapshot()
        publishState { st in
            st.physicalNetworkKind = netSnap.kind
            st.networkTypeLabel = Self.formatLANNetworkLabel(netSnap.kind)
        }
        guard running, !pausedForBackground else { return }
        if forceReconnect || snapshotBox.currentSocket == nil || snapshotBox.currentState.socketStatus != .connected {
            if forceReconnect, let old = snapshotBox.currentSocket {
                snapshotBox.bindActiveSocket(nil)
                old.close(code: 1000, reason: "network_changed")
            }
            pendingRecoveryTrigger = .networkDropRecovered
            await wakeOrReconnectImmediate()
        }
    }

    public func setNextRecoveryTrigger(_ trigger: ConnectionRecoveryTrigger) {
        pendingRecoveryTrigger = trigger
    }

    private func wakeOrReconnectImmediate() async {
        guard running else { return }
        wakeBackoffIfWaiting()
        let st = snapshotBox.currentState
        let activeJob = (workerTask != nil && workerTask?.isCancelled == false)
        let recentlyStarted = (nowMsProvider() - lastConnectAttemptStartMs) < 1_200
        if !activeJob || st.socketStatus == .error || (!recentlyStarted && snapshotBox.currentSocket == nil) {
            await reconnectNow()
        }
    }

    // MARK: - Pairing & Unpair

    public func submitPairingCode(_ code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: #"^\d{6}$"#, options: .regularExpression) != nil else {
            publishState { st in
                st.pairingError = "请输入桌面端显示的 6 位内网配对码"
                st.pairingBusy = false
            }
            return
        }

        let deviceId = (try? vault.ensureDeviceId()) ?? vault.currentDeviceId
        let snap = preferences.lanSnapshot(vault: vault)
        let endpoint: DiscoveredBridgeEndpoint? = currentEndpoint
            ?? Self.parseHostAndPort(snap.manualHostOverride).map { DiscoveredBridgeEndpoint(host: $0.host, port: $0.port) }
            ?? (snap.knownIp.isEmpty ? nil : DiscoveredBridgeEndpoint(host: snap.knownIp, port: snap.knownPort))

        guard let targetEndpoint = endpoint else {
            publishState { st in
                st.pairingBusy = false
                st.pairingError = "尚未发现电脑地址，请先确认同一 Wi-Fi 点击重新扫描，或在下方输入电脑局域网 IP"
            }
            return
        }

        publishState { st in
            st.pairingBusy = true
            st.pairingError = nil
            st.pairingSuccessHint = false
            st.socketStatus = .connecting
        }

        workerTask?.cancel()
        workerTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.openAuthenticatedOrPairingSocket(
                endpoint: targetEndpoint,
                deviceId: deviceId,
                lanToken: "",
                pairCodeToSubmit: trimmed
            )
        }
    }

    public func unpairAndReset() async {
        _ = await sendEnvelope(
            type: ProtocolMessageType.pairUnpair.rawValue,
            payloadJSON: "{}",
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
        try? vault.clearLanToken()
        preferences.clearLanPairingMetadata(keepKnownIp: true)

        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: "lan_unpaired")

        let snap = preferences.lanSnapshot(vault: vault)
        publishState { st in
            st.paired = false
            st.desktopOnline = false
            st.pairingBusy = false
            st.pairingError = nil
            st.pairingSuccessHint = false
            st.lanPairedDeviceName = ""
            st.lanKnownIp = snap.knownIp
        }

        if running {
            launchConnectAttempt(preferManualOnly: false, fastAutoProbe: false)
        }
    }

    // MARK: - Discovery & Connect Worker Loop

    private func launchConnectAttempt(preferManualOnly: Bool, fastAutoProbe: Bool) {
        workerTask?.cancel()
        workerTask = Task { [weak self] in
            await self?.runConnectLoop(preferManualOnly: preferManualOnly, initialAutoProbe: fastAutoProbe)
        }
    }

    private func runConnectLoop(preferManualOnly: Bool, initialAutoProbe: Bool) async {
        var isAutoProbeCycle = initialAutoProbe
        var consecutiveFailures = 0
        var silentRecovery = false

        while running && !Task.isCancelled {
            if pausedForBackground {
                _ = await waitInterruptibleBackoff(ms: 6_000)
                silentRecovery = true
                continue
            }

            lastConnectAttemptStartMs = nowMsProvider()
            let deviceId = (try? vault.ensureDeviceId()) ?? vault.currentDeviceId
            let snap = preferences.lanSnapshot(vault: vault)
            let lanToken = vault.getLanToken()
            let netSnap = pathProvider.currentSnapshot()

            let preserveErrorBannerDuringQuietRetry =
                consecutiveFailures >= 2 && snapshotBox.currentState.socketStatus == .error && !preferManualOnly

            if !preserveErrorBannerDuringQuietRetry {
                publishState { st in
                    st.connectionMode = .lan
                    st.socketStatus = .connecting
                    st.paired = !lanToken.isEmpty
                    st.desktopOnline = false
                    st.lanKnownIp = snap.knownIp
                    st.lanManualHost = snap.manualHostOverride
                    st.lanPairedDeviceName = snap.bridgeDeviceName
                    st.lanDiscoveryFailed = false
                    st.lanServerOffSuspected = false
                    st.lastError = nil
                    st.physicalNetworkKind = netSnap.kind
                    st.networkTypeLabel = Self.formatLANNetworkLabel(netSnap.kind)
                    if silentRecovery {
                        st.modeSwitchingHint = "正在自动恢复内网直连..."
                    } else if isAutoProbeCycle {
                        st.modeSwitchingHint = "检测到 Wi-Fi，正在主动尝试内网直连..."
                    } else {
                        st.modeSwitchingHint = "正在扫描并直连局域网电脑..."
                    }
                }
            }

            // 1. Fast Path: Manual Host Override OR Known IP (/healthz probe)
            let fastCandidate: (host: String, port: Int)? =
                Self.parseHostAndPort(snap.manualHostOverride)
                ?? (snap.knownIp.isEmpty ? nil : (snap.knownIp, snap.knownPort))

            var targetEndpoint: DiscoveredBridgeEndpoint? = nil
            if let candidate = fastCandidate {
                let probed = await probeHealthzWithThawGrace(
                    host: candidate.host,
                    port: candidate.port,
                    fast: isAutoProbeCycle || silentRecovery
                )
                guard running && !Task.isCancelled else { return }
                if let probed {
                    targetEndpoint = probed
                } else if preferManualOnly {
                    publishState { st in
                        st.socketStatus = .error
                        st.desktopOnline = false
                        st.lanDiscoveryFailed = true
                        st.lanServerOffSuspected = true
                        st.modeSwitchingHint = nil
                        st.lastError = "无法连接到 \(candidate.host):\(candidate.port)，请确认手机与电脑处于同一 Wi-Fi 且电脑端内网通道开启"
                    }
                    return
                }
            }

            // 2. UDP 18792 Broadcast Discovery (`CLAWBRIDGE_DISCOVER v1`) if fastCandidate missed
            var permissionHint: String? = nil
            if targetEndpoint == nil {
                let maxRetries = (isAutoProbeCycle || silentRecovery) ? 0 : Self.discoveryMaxRetries
                let udpTimeoutMs = isAutoProbeCycle
                    ? Self.autoProbeDiscoveryTimeoutMs
                    : (silentRecovery ? Self.silentRecoveryDiscoveryTimeoutMs : Self.normalDiscoveryTimeoutMs)

                for attempt in 0...maxRetries {
                    guard running && !Task.isCancelled else { return }
                    if !preserveErrorBannerDuringQuietRetry {
                        publishState { st in
                            st.socketStatus = .connecting
                            if silentRecovery {
                                st.modeSwitchingHint = "正在重新发现局域网电脑..."
                            } else if isAutoProbeCycle {
                                st.modeSwitchingHint = "检测到 Wi-Fi，正在局域网广播寻找电脑..."
                            } else if attempt == 0 {
                                st.modeSwitchingHint = "正在局域网广播发现电脑 (UDP \(discoveryUDPPort))..."
                            } else {
                                st.modeSwitchingHint = "正在重试局域网发现 (\(attempt)/\(maxRetries))..."
                            }
                        }
                    }

                    let outcome = await discoveryDriver.discoverViaUDPOnce(
                        udpPort: discoveryUDPPort,
                        timeoutMs: udpTimeoutMs,
                        preferredBSDInterfaceName: netSnap.bsdInterfaceName
                    )
                    switch outcome {
                    case .found(let foundEndpoint):
                        targetEndpoint = foundEndpoint
                    case .localNetworkPermissionDeniedSuspected(let msg):
                        permissionHint = msg
                    case .notFound:
                        break
                    }
                    if targetEndpoint != nil { break }
                }
            }

            guard running && !Task.isCancelled else { return }

            guard let resolvedEndpoint = targetEndpoint else {
                // Automatic Wi-Fi probe on outside Wi-Fi must exit immediately so Coordinator falls back to WAN!
                if isAutoProbeCycle {
                    publishState { st in
                        st.socketStatus = .error
                        st.desktopOnline = false
                        st.lanDiscoveryFailed = true
                        st.lanServerOffSuspected = true
                        st.modeSwitchingHint = nil
                        st.lastError = permissionHint ?? "未发现电脑，请确认同一 Wi-Fi 或手动输入 IP（电脑端需开启「内网直连」模式）"
                    }
                    return
                }

                consecutiveFailures += 1
                if silentRecovery && consecutiveFailures <= 1 {
                    _ = await waitInterruptibleBackoff(ms: 400)
                    continue
                }

                publishState { st in
                    st.socketStatus = .error
                    st.desktopOnline = false
                    st.lanDiscoveryFailed = true
                    st.lanServerOffSuspected = true
                    st.modeSwitchingHint = nil
                    st.lastError = permissionHint ?? "未发现电脑，请确认同一 Wi-Fi 或手动输入 IP（电脑端需开启「内网直连」模式）"
                }
                if lanToken.isEmpty {
                    return
                }
                // Paired LAN mode: quietly re-poll every 5s so it auto-heals as soon as PC LAN starts
                _ = await waitInterruptibleBackoff(ms: 5_000)
                silentRecovery = true
                continue
            }

            currentEndpoint = resolvedEndpoint
            preferences.updateKnownLanEndpoint(host: resolvedEndpoint.host, port: resolvedEndpoint.port)

            if lanToken.isEmpty {
                // Unpaired: endpoint verified reachable! Present 6-digit LAN pairing guide card cleanly.
                publishState { st in
                    st.socketStatus = .connected
                    st.paired = false
                    st.desktopOnline = false
                    st.lanConnectedHost = "\(resolvedEndpoint.host):\(resolvedEndpoint.port)"
                    st.lanKnownIp = resolvedEndpoint.host
                    st.lanDiscoveredDeviceName = resolvedEndpoint.deviceName
                    st.lanDiscoveryFailed = false
                    st.lanServerOffSuspected = false
                    st.lastError = nil
                    st.modeSwitchingHint = nil
                }
                return
            }

            let (exitKind, wasAuthenticated) = await openAuthenticatedOrPairingSocket(
                endpoint: resolvedEndpoint,
                deviceId: deviceId,
                lanToken: lanToken,
                pairCodeToSubmit: nil
            )
            guard running && !Task.isCancelled else { return }

            switch exitKind {
            case .stopped, .serverExplicitOff, .authOrRateRejected, .pairingRetry:
                return
            case .transientDrop:
                isAutoProbeCycle = false
                silentRecovery = true
                if wasAuthenticated {
                    consecutiveFailures = 0
                } else {
                    consecutiveFailures += 1
                }
                let waitMs: UInt64 = {
                    if pausedForBackground { return 4_000 }
                    if consecutiveFailures == 0 { return 250 }
                    if consecutiveFailures == 1 { return 700 }
                    return 2_500
                }()

                if consecutiveFailures >= 3 && !pausedForBackground {
                    publishState { st in
                        st.socketStatus = .error
                        st.desktopOnline = false
                        st.pairingBusy = false
                        st.lanServerOffSuspected = true
                        st.lanDiscoveryFailed = true
                        st.modeSwitchingHint = nil
                        st.lastError = "无法直连电脑 (\(resolvedEndpoint.host):\(resolvedEndpoint.port))：连接中断，正在后台重试..."
                    }
                } else {
                    publishState { st in
                        st.socketStatus = .connecting
                        st.desktopOnline = false
                        st.pairingBusy = false
                        st.lanServerOffSuspected = false
                        st.lanDiscoveryFailed = false
                        st.lastError = nil
                        st.modeSwitchingHint = "正在自动重连内网电脑..."
                    }
                }
                _ = await waitInterruptibleBackoff(ms: waitMs)
            }
        }
    }

    private func probeHealthzWithThawGrace(host: String, port: Int, fast: Bool) async -> DiscoveredBridgeEndpoint? {
        let thawDelaysMs: [UInt64] = fast ? [0, 250, 550] : [0, 250, 550, 950]
        let timeoutSec: TimeInterval = fast ? 1.1 : 1.6

        for delayMs in thawDelaysMs {
            guard running && !Task.isCancelled else { return nil }
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            let t0 = nowMsProvider()
            do {
                if let hit = try await discoveryDriver.probeHealthzOnce(host: host, port: port, timeoutSeconds: timeoutSec) {
                    return hit
                }
            } catch {
                // Fall through to elapsed check
            }
            let elapsed = nowMsProvider() - t0
            if elapsed >= 600 {
                break
            }
        }
        return nil
    }

    // MARK: - Authenticated / First-Frame Pairing Socket

    private func openAuthenticatedOrPairingSocket(
        endpoint: DiscoveredBridgeEndpoint,
        deviceId: String,
        lanToken: String,
        pairCodeToSubmit: String?
    ) async -> (exitKind: SocketExitKind, wasAuthenticated: Bool) {
        let wsURLStr = "ws://\(endpoint.host):\(endpoint.port)"
        guard let wsURL = URL(string: wsURLStr) else {
            publishState { st in
                st.socketStatus = .error
                st.pairingBusy = false
                st.modeSwitchingHint = nil
                st.lastError = "内网直连地址无效: \(wsURLStr)"
            }
            return (.authOrRateRejected, false)
        }

        let dialOptions = WebSocketDialOptions(
            url: wsURL,
            mode: .lan,
            trustSelfSignedTLS: false,
            expectedTLSHost: endpoint.host,
            connectTimeoutSeconds: 2.5
        )

        let conn = wsFactory.openConnection(dialOptions)
        snapshotBox.bindActiveSocket(conn)
        var everAuthenticated = false
        var resolvedExit: SocketExitKind = .stopped

        for await event in conn.events {
            guard running && !Task.isCancelled else {
                conn.close(code: 1000, reason: "stopped")
                resolvedExit = .stopped
                break
            }

            switch event {
            case .opened:
                lastRxAtMs = nowMsProvider()
                let devName = DeviceIdentityHelper.currentDeviceDisplayName()
                if let code = pairCodeToSubmit, !code.isEmpty {
                    let payload = WANRelayTransport.encodeJSONDictionary([
                        "code": code,
                        "deviceId": deviceId,
                        "deviceName": devName,
                    ])
                    _ = await sendEnvelope(
                        type: ProtocolMessageType.pairRequest.rawValue,
                        payloadJSON: payload,
                        reqId: UUID().uuidString.lowercased(),
                        policy: .readOnlyQuery
                    )
                } else {
                    let payload = WANRelayTransport.encodeJSONDictionary([
                        "deviceId": deviceId,
                        "lanToken": lanToken,
                        "deviceName": devName,
                        "mode": ConnectionMode.lan.rawValue,
                    ])
                    _ = await sendEnvelope(
                        type: ProtocolMessageType.auth.rawValue,
                        payloadJSON: payload,
                        reqId: UUID().uuidString.lowercased(),
                        policy: .readOnlyQuery
                    )
                }

            case .binaryFrameRejected(let byteCount):
                let msg = "内网收到不支持的二进制帧 (\(byteCount) bytes)"
                publishState { st in st.protocolError = msg }

            case .textFrame(let text):
                lastRxAtMs = nowMsProvider()
                if await handleIncomingLanText(endpoint: endpoint, conn: conn, text: text) {
                    everAuthenticated = true
                }

            case .closed(let code, _):
                resolvedExit = classifyClosedCode(code: code, pairCodeToSubmit: pairCodeToSubmit)

            case .failed(let errDesc, _):
                resolvedExit = classifySocketFailure(endpoint: endpoint, errorDescription: errDesc, pairCodeToSubmit: pairCodeToSubmit)
            }
        }

        if snapshotBox.currentSocket === conn {
            snapshotBox.bindActiveSocket(nil)
        }
        pingLoopTask?.cancel()
        pingLoopTask = nil
        ledger.markInFlightUncertainOnDisconnect(nowMs: nowMsProvider())
        return (resolvedExit, everAuthenticated)
    }

    private func classifyClosedCode(code: Int, pairCodeToSubmit: String?) -> SocketExitKind {
        let isPairedNow = vault.hasLanToken
        if !running || code == 1000 {
            if let pairCode = pairCodeToSubmit, !pairCode.isEmpty, !isPairedNow, running {
                publishState { st in
                    st.socketStatus = .connected
                    st.desktopOnline = false
                    st.pairingBusy = false
                    st.modeSwitchingHint = nil
                }
                return .pairingRetry
            }
            return .stopped
        }

        switch code {
        case 1001:
            // Desktop explicitly stopped LAN Direct server (`lan_server_stopped`)
            publishState { st in
                st.socketStatus = .error
                st.desktopOnline = false
                st.pairingBusy = false
                st.lanServerOffSuspected = true
                st.lanDiscoveryFailed = true
                st.modeSwitchingHint = nil
                st.lastError = "电脑端已关闭内网直连模式，请在电脑端重新开启或切回外网模式"
            }
            return .serverExplicitOff

        case 4029:
            publishState { st in
                st.socketStatus = .error
                st.desktopOnline = false
                st.pairingBusy = false
                st.modeSwitchingHint = nil
                st.lastError = st.pairingError ?? st.lastError ?? "连续验证失败次数过多，该 IP 已被锁定 5 分钟"
            }
            return .authOrRateRejected

        case 4003, 4004:
            if code == 4004 {
                try? vault.clearLanToken()
                preferences.clearLanPairingMetadata(keepKnownIp: true)
            }
            let curErr = snapshotBox.currentState.pairingError ?? snapshotBox.currentState.lastError
            let pairedAfter = vault.hasLanToken
            publishState { st in
                st.socketStatus = .connected
                st.paired = pairedAfter
                st.desktopOnline = false
                st.pairingBusy = false
                st.modeSwitchingHint = nil
                st.lastError = curErr
            }
            return .authOrRateRejected

        default:
            if let pairCode = pairCodeToSubmit, !pairCode.isEmpty, !isPairedNow {
                publishState { st in
                    st.socketStatus = .connected
                    st.desktopOnline = false
                    st.pairingBusy = false
                    st.modeSwitchingHint = nil
                }
                return .pairingRetry
            }
            return .transientDrop
        }
    }

    private func classifySocketFailure(
        endpoint: DiscoveredBridgeEndpoint,
        errorDescription: String,
        pairCodeToSubmit: String?
    ) -> SocketExitKind {
        guard running else { return .stopped }
        if let pairCode = pairCodeToSubmit, !pairCode.isEmpty, !vault.hasLanToken {
            publishState { st in
                st.socketStatus = .error
                st.desktopOnline = false
                st.pairingBusy = false
                st.lanServerOffSuspected = true
                st.lanDiscoveryFailed = true
                st.modeSwitchingHint = nil
                st.lastError = "无法直连电脑 (\(endpoint.host):\(endpoint.port))：\(errorDescription.isEmpty ? "连接失败" : errorDescription)。请确认电脑端已开启内网模式"
            }
            return .pairingRetry
        }
        return .transientDrop
    }

    // MARK: - Protocol v1 LAN Frame Handler

    private func handleIncomingLanText(
        endpoint: DiscoveredBridgeEndpoint,
        conn: ManagedWebSocketConnectionProtocol,
        text: String
    ) async -> Bool {
        guard let rawData = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            return false
        }

        let reqId = (obj["reqId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString.lowercased()
        let ts = WANRelayTransport.jsonInt64(obj["ts"]) ?? nowMsProvider()
        let version = WANRelayTransport.jsonInt(obj["v"])

        if version != ProtocolConstants.version {
            let receivedStr = version.map(String.init) ?? String(describing: obj["v"] ?? "null")
            let msg = "协议版本不匹配：手机端 v=\(ProtocolConstants.version)，收到 v=\(receivedStr)"
            publishState { st in
                st.protocolError = msg
                st.lastError = msg
            }
            return false
        }

        guard let type = obj["type"] as? String, !type.isEmpty else {
            return false
        }
        let payload = (obj["payload"] as? [String: Any]) ?? [:]
        let now = nowMsProvider()
        ledger.reconcileInboundFrame(type: type, reqId: reqId, rawText: text, nowMs: now)

        switch type {
        case ProtocolMessageType.authAck.rawValue:
            let ok = (payload["ok"] as? Bool) ?? false
            guard ok else { return false }
            let bridgeId = (payload["bridgeDeviceId"] as? String) ?? endpoint.deviceId
            let bridgeName = (payload["bridgeDeviceName"] as? String)
                ?? (endpoint.deviceName.isEmpty ? "ClawBridge-PC" : endpoint.deviceName)
            preferences.saveLanPairingMetadata(
                bridgeDeviceId: bridgeId,
                bridgeDeviceName: bridgeName,
                connectedIp: endpoint.host,
                connectedPort: endpoint.port
            )
            let netLabel = Self.formatLANNetworkLabel(pathProvider.currentSnapshot().kind)
            publishState { st in
                st.socketStatus = .connected
                st.paired = true
                st.desktopOnline = true
                st.lanConnectedHost = "\(endpoint.host):\(endpoint.port)"
                st.lanKnownIp = endpoint.host
                st.lanPairedDeviceName = bridgeName
                st.lanDiscoveredDeviceName = bridgeName
                st.lanDiscoveryFailed = false
                st.lanServerOffSuspected = false
                st.protocolError = nil
                st.lastError = nil
                st.pairingError = nil
                st.pairingBusy = false
                st.modeSwitchingHint = nil
                st.networkTypeLabel = netLabel
            }
            startPingLoop(for: conn)
            await reportClientModeToBridge()
            emitRecoveryOnline()
            return true

        case ProtocolMessageType.authError.rawValue:
            let code = (payload["code"] as? String) ?? ""
            let msg: String
            if let retrySec = WANRelayTransport.jsonInt(payload["retryAfterSec"]), code == "rate_limited" {
                msg = (payload["message"] as? String) ?? "连续验证失败次数过多，请等待 \(retrySec) 秒后再试"
            } else {
                msg = (payload["message"] as? String) ?? "内网鉴权失败"
            }
            if code == "invalid_lan_token" {
                try? vault.clearLanToken()
                preferences.clearLanPairingMetadata(keepKnownIp: true)
                publishState { st in
                    st.paired = false
                    st.desktopOnline = false
                    st.pairingBusy = false
                    st.pairingError = msg
                    st.lastError = msg
                    st.modeSwitchingHint = nil
                }
            } else {
                publishState { st in
                    st.desktopOnline = false
                    st.pairingBusy = false
                    st.pairingError = msg
                    st.lastError = msg
                    st.modeSwitchingHint = nil
                }
            }
            return false

        case ProtocolMessageType.pairResult.rawValue:
            let success = (payload["success"] as? Bool) ?? false
            if success {
                let issuedToken = (payload["lanToken"] as? String) ?? ""
                let bridgeId = (payload["bridgeDeviceId"] as? String) ?? endpoint.deviceId
                let bridgeName = (payload["bridgeDeviceName"] as? String)
                    ?? (endpoint.deviceName.isEmpty ? "ClawBridge-PC" : endpoint.deviceName)
                if !issuedToken.isEmpty {
                    try? vault.saveLanToken(issuedToken)
                    preferences.saveLanPairingMetadata(
                        bridgeDeviceId: bridgeId,
                        bridgeDeviceName: bridgeName,
                        connectedIp: endpoint.host,
                        connectedPort: endpoint.port
                    )
                }
                publishState { st in
                    st.socketStatus = .connected
                    st.paired = true
                    st.desktopOnline = true
                    st.lanConnectedHost = "\(endpoint.host):\(endpoint.port)"
                    st.lanKnownIp = endpoint.host
                    st.lanPairedDeviceName = bridgeName
                    st.lanDiscoveredDeviceName = bridgeName
                    st.lanDiscoveryFailed = false
                    st.lanServerOffSuspected = false
                    st.pairingBusy = false
                    st.pairingError = nil
                    st.pairingSuccessHint = true
                    st.lastError = nil
                    st.modeSwitchingHint = nil
                }
                startPingLoop(for: conn)
                await reportClientModeToBridge()
                emitRecoveryOnline()
                return true
            } else {
                let code = (payload["code"] as? String) ?? ""
                let errMsg = (payload["message"] as? String) ?? "内网配对失败，请核对桌面端 6 位配对码"
                publishState { st in
                    st.socketStatus = (code == "rate_limited") ? .error : .connected
                    st.pairingBusy = false
                    st.pairingError = errMsg
                    st.pairingSuccessHint = false
                    if code == "rate_limited" {
                        st.lastError = errMsg
                    }
                    st.modeSwitchingHint = nil
                }
                if code != "rate_limited" {
                    // Close temporary pairing socket cleanly so next code attempt sends fresh first-frame pair.request
                    snapshotBox.bindActiveSocket(nil)
                    conn.close(code: 1000, reason: "retry_pair_code")
                }
                return false
            }

        case ProtocolMessageType.pairUnpaired.rawValue:
            try? vault.clearLanToken()
            preferences.clearLanPairingMetadata(keepKnownIp: true)
            publishState { st in
                st.paired = false
                st.desktopOnline = false
                st.pairingSuccessHint = false
                st.lanPairedDeviceName = ""
            }
            return false

        case ProtocolMessageType.pong.rawValue:
            let clientTs = WANRelayTransport.jsonInt64(payload["clientTs"])
            let rtt = clientTs.map { max(Int64(1), now - $0) }
            let netLabel = Self.formatLANNetworkLabel(pathProvider.currentSnapshot().kind)
            publishState { st in
                if let rtt { st.latencyMs = rtt }
                st.desktopOnline = st.paired
                st.networkTypeLabel = netLabel
            }
            return false

        case ProtocolMessageType.protocolError.rawValue:
            let msg = (payload["message"] as? String) ?? "协议错误"
            publishState { st in
                st.protocolError = msg
                st.lastError = msg
            }
            frameHub.broadcast(InboundProtocolFrame(v: ProtocolConstants.version, type: type, reqId: reqId, ts: ts, rawText: text))
            return false

        default:
            frameHub.broadcast(InboundProtocolFrame(v: ProtocolConstants.version, type: type, reqId: reqId, ts: ts, rawText: text))
            return false
        }
    }

    private func startPingLoop(for conn: ManagedWebSocketConnectionProtocol) {
        pingLoopTask?.cancel()
        pingLoopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.sendPingIfActive(conn)
            let intervalNs = UInt64(ProtocolConstants.lanPingIntervalMs) * 1_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled else { break }
                let stillActive = await self.sendPingIfActive(conn)
                if !stillActive { break }
            }
        }
    }

    @discardableResult
    private func sendPingIfActive(_ conn: ManagedWebSocketConnectionProtocol) async -> Bool {
        guard running, !pausedForBackground, snapshotBox.currentSocket === conn, conn.isRunning else {
            return false
        }
        let outcome = await sendEnvelope(
            type: ProtocolMessageType.ping.rawValue,
            payloadJSON: "{}",
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
        return outcome.isSent
    }

    private func reportClientModeToBridge() async {
        let payload = WANRelayTransport.encodeJSONDictionary(["mode": ConnectionMode.lan.rawValue])
        _ = await sendEnvelope(
            type: ProtocolMessageType.clientMode.rawValue,
            payloadJSON: payload,
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    private func emitRecoveryOnline() {
        let activeOpen = preferences.loadActiveOpenSession()
        let event = ConnectionRecoveryEvent(
            trigger: pendingRecoveryTrigger,
            mode: .lan,
            lastOpenSessionId: activeOpen?.sessionId,
            lastOpenSessionSource: activeOpen?.source
        )
        pendingRecoveryTrigger = .networkDropRecovered
        recoveryHub.broadcast(event)
    }

    // MARK: - Helpers

    @discardableResult
    private func publishState(_ mutate: (inout ConnectionUiState) -> Void) -> ConnectionUiState {
        let updated = snapshotBox.updateState(mutate)
        stateHub.broadcast(updated)
        return updated
    }

    private func waitInterruptibleBackoff(ms: UInt64) async -> Bool {
        var wasWokenEarly = false
        let sleepTask = Task {
            try? await Task.sleep(nanoseconds: ms * 1_000_000)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            backoffWakeContinuation = cont
            Task {
                await sleepTask.value
                self.completeBackoffWaitIfNeeded()
            }
        }
        if sleepTask.isCancelled {
            wasWokenEarly = true
        }
        sleepTask.cancel()
        return wasWokenEarly
    }

    private func wakeBackoffIfWaiting() {
        completeBackoffWaitIfNeeded()
    }

    private func completeBackoffWaitIfNeeded() {
        guard let cont = backoffWakeContinuation else { return }
        backoffWakeContinuation = nil
        cont.resume()
    }

    public static func parseHostAndPort(_ raw: String, defaultPort: Int = ProtocolConstants.defaultLANPort) -> (host: String, port: Int)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let schemePrefixes = ["ws://", "wss://", "http://", "https://"]
        for prefix in schemePrefixes {
            if cleaned.lowercased().hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIdx])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let host: String
        let port: Int
        if let colonIdx = cleaned.firstIndex(of: ":") {
            host = String(cleaned[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portStr = String(cleaned[cleaned.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let p = Int(portStr) else { return nil }
            port = p
        } else {
            host = cleaned
            port = defaultPort
        }

        guard !host.isEmpty, (1...65535).contains(port), !host.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        return (host, port)
    }

    public static func formatLANNetworkLabel(_ kind: NetworkBearerKind) -> String {
        switch kind {
        case .wifi: return "Wi-Fi 局域网"
        case .ethernet: return "有线局域网"
        case .cellular: return "5G/4G 移动网（内网直连需连同一 Wi-Fi）"
        case .none: return "无网络"
        case .other: return "局域网"
        }
    }
}
