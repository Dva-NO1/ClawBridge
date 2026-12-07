import Foundation
import ClawBridgeProtocol
import ClawBridgeSecurity

/// Thread-safe reactive broadcaster for `ConnectionUiState`, `InboundProtocolFrame`, and `ConnectionRecoveryEvent`.
internal final class TransportStreamHub<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private let bufferLimit: Int

    init(bufferLimit: Int = 512) {
        self.bufferLimit = bufferLimit
    }

    func makeStream(initialValue: Element? = nil) -> AsyncStream<Element> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(bufferLimit)) { cont in
            self.lock.lock()
            self.continuations[id] = cont
            self.lock.unlock()
            if let initialValue {
                cont.yield(initialValue)
            }
            cont.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    func broadcast(_ value: Element) {
        let targets: [AsyncStream<Element>.Continuation] = {
            lock.lock()
            defer { lock.unlock() }
            return Array(continuations.values)
        }()
        for cont in targets {
            cont.yield(value)
        }
    }
}

/// Atomic box holding the currently open WebSocket connection and state snapshot so synchronous callers
/// (`sendRawEnvelope` / `currentUiState`) execute in O(1) without actor contention.
internal final class FastTransportSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var state: ConnectionUiState
    private var activeSocket: ManagedWebSocketConnectionProtocol?
    private var sendQueueContinuation: AsyncStream<String>.Continuation?
    private var sendQueueWorker: Task<Void, Never>?

    init(initialState: ConnectionUiState) {
        self.state = initialState
    }

    var currentState: ConnectionUiState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func updateState(_ transform: (inout ConnectionUiState) -> Void) -> ConnectionUiState {
        lock.lock()
        defer { lock.unlock() }
        transform(&state)
        return state
    }

    func bindActiveSocket(_ socket: ManagedWebSocketConnectionProtocol?) {
        lock.lock()
        let oldWorker = sendQueueWorker
        let oldCont = sendQueueContinuation
        activeSocket = socket
        if let socket {
            var captured: AsyncStream<String>.Continuation!
            let stream = AsyncStream<String>(bufferingPolicy: .bufferingNewest(512)) { cont in
                captured = cont
            }
            sendQueueContinuation = captured
            sendQueueWorker = Task {
                for await rawFrame in stream {
                    guard !Task.isCancelled else { break }
                    try? await socket.sendText(rawFrame)
                }
            }
        } else {
            sendQueueContinuation = nil
            sendQueueWorker = nil
        }
        lock.unlock()

        oldCont?.finish()
        oldWorker?.cancel()
    }

    var currentSocket: ManagedWebSocketConnectionProtocol? {
        lock.lock()
        defer { lock.unlock() }
        return activeSocket
    }

    func enqueueTextIfConnected(_ rawFrame: String) -> Bool {
        lock.lock()
        guard let sock = activeSocket, sock.isRunning, let cont = sendQueueContinuation else {
            lock.unlock()
            return false
        }
        let yieldResult = cont.yield(rawFrame)
        lock.unlock()
        switch yieldResult {
        case .enqueued:
            return true
        case .dropped, .terminated:
            return false
        @unknown default:
            return false
        }
    }
}

// MARK: - WANRelayTransport (WSS + Self-Signed TLS + Plaintext Block + 1s->30s Backoff + 25s Ping)

public actor WANRelayTransport: ConnectionTransportProtocol {
    public static let initialBackoffMs: UInt64 = 1_000
    public static let maxBackoffMs: UInt64 = 30_000

    private let preferences: ConnectionPreferencesStore
    private let vault: KeychainVault
    private let ledger: OutboundRequestLedger
    private let logger: SanitizedLocalLogger
    private let wsFactory: WebSocketClientFactoryProtocol
    private let pathProvider: NetworkPathProviding
    private let nowMsProvider: @Sendable () -> Int64

    private let snapshotBox: FastTransportSnapshotBox
    private let stateHub = TransportStreamHub<ConnectionUiState>(bufferLimit: 64)
    private let frameHub = TransportStreamHub<InboundProtocolFrame>(bufferLimit: 512)
    private let recoveryHub = TransportStreamHub<ConnectionRecoveryEvent>(bufferLimit: 32)

    private var running = false
    private var pausedForBackground = false
    private var skipNextBackoff = false
    private var reconnectLoopTask: Task<Void, Never>?
    private var pingLoopTask: Task<Void, Never>?
    private var backoffWakeContinuation: CheckedContinuation<Void, Never>?
    private var lastRxAtMs: Int64 = 0
    private var pendingRecoveryTrigger: ConnectionRecoveryTrigger = .initialConnect
    private var activeZombieProbe: (socket: ManagedWebSocketConnectionProtocol, startedAtMs: Int64, baselineRxMs: Int64)?

    public init(
        preferences: ConnectionPreferencesStore,
        vault: KeychainVault,
        ledger: OutboundRequestLedger,
        logger: SanitizedLocalLogger,
        wsFactory: WebSocketClientFactoryProtocol = URLSessionWebSocketClientFactory(),
        pathProvider: NetworkPathProviding,
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.preferences = preferences
        self.vault = vault
        self.ledger = ledger
        self.logger = logger
        self.wsFactory = wsFactory
        self.pathProvider = pathProvider
        self.nowMsProvider = nowMsProvider

        let wanSnap = vault.wanSnapshot()
        let initial = ConnectionUiState(
            connectionMode: .wan,
            socketStatus: .disconnected,
            relayUrl: preferences.relayUrl,
            paired: wanSnap.isPaired,
            desktopOnline: false,
            networkTypeLabel: pathProvider.currentSnapshot().displayLabel,
            physicalNetworkKind: pathProvider.currentSnapshot().kind,
            autoNetworkSwitch: preferences.autoNetworkSwitch
        )
        self.snapshotBox = FastTransportSnapshotBox(initialState: initial)
    }

    // MARK: - Nonisolated Reactive Streams & Synchronous Send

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
            logger.warn("WANRelay", "Blocked duplicate outbound frame \(type)", meta: ["reqId": reqId, "reason": reason.message])
            return false
        case .success:
            break
        }

        let envelopeText = Self.composeEnvelopeJSON(type: type, reqId: reqId, ts: now, payloadJSON: payloadJSON)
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
            logger.warn("WANRelay", "Deduplicated outbound frame \(type)", meta: ["reqId": reqId, "reason": reason.message])
            return .deduplicatedDrop(reqId: reqId, reason: reason.message)
        }

        guard let sock = snapshotBox.currentSocket, sock.isRunning else {
            ledger.revertFailedImmediateSend(reqId: reqId, nowMs: now)
            return .rejectedSocketNotConnected
        }

        let envelopeText = Self.composeEnvelopeJSON(type: type, reqId: reqId, ts: now, payloadJSON: payloadJSON)
        do {
            try await sock.sendText(envelopeText)
            return .sent(reqId: reqId)
        } catch {
            ledger.revertFailedImmediateSend(reqId: reqId, nowMs: now)
            return .rejectedSocketNotConnected
        }
    }

    // MARK: - Lifecycle Controls

    public func start() async {
        running = true
        pausedForBackground = false
        if let task = reconnectLoopTask, !task.isCancelled {
            wakeBackoffIfWaiting()
            return
        }
        _ = try? vault.ensureDeviceId()
        reconnectLoopTask = Task { [weak self] in
            await self?.runReconnectLoop()
        }
    }

    public func stop(reason: String = "stopped") async {
        running = false
        pausedForBackground = false
        pingLoopTask?.cancel()
        pingLoopTask = nil
        reconnectLoopTask?.cancel()
        reconnectLoopTask = nil
        wakeBackoffIfWaiting()

        let oldSock = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        oldSock?.close(code: 1000, reason: reason)
        ledger.markInFlightUncertainOnDisconnect(nowMs: nowMsProvider())

        publishState { st in
            st.socketStatus = .disconnected
            st.desktopOnline = false
            st.pairingBusy = false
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
        skipNextBackoff = true
        activeZombieProbe = nil
        let old = snapshotBox.currentSocket
        snapshotBox.bindActiveSocket(nil)
        old?.close(code: 1000, reason: "reconnect_superseded")
        wakeBackoffIfWaiting()
        if reconnectLoopTask == nil || reconnectLoopTask?.isCancelled == true {
            reconnectLoopTask = Task { [weak self] in
                await self?.runReconnectLoop()
            }
        }
    }

    public func sendPingNow() async {
        _ = await sendEnvelope(type: ProtocolMessageType.ping.rawValue, payloadJSON: "{}", reqId: UUID().uuidString.lowercased(), policy: .readOnlyQuery)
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
              st.socketStatus == .connected else {
            await reconnectNow()
            return
        }

        // Half-open zombie check (<100ms dispatch, exact 1,200ms cutoff: <=1199ms grace, >=1200ms tear down & rebuild with zero false error)
        let startedAt = nowMsProvider()
        let baselineRx = lastRxAtMs
        do {
            try await sock.sendControlPing()
            let pingOutcome = await sendEnvelope(
                type: ProtocolMessageType.ping.rawValue,
                payloadJSON: "{}",
                reqId: UUID().uuidString.lowercased(),
                policy: .readOnlyQuery
            )
            if !pingOutcome.isSent {
                await reconnectNow()
                return
            }
        } catch {
            // Immediate broken-pipe / ENOTCONN right after screen unlock -> instant 0ms silent reconnect without false red error!
            await reconnectNow()
            return
        }

        activeZombieProbe = (socket: sock, startedAtMs: startedAt, baselineRxMs: baselineRx)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: IOSConnectionLifecycleManager.foregroundZombieProbeTimeoutMs * 1_000_000)
            _ = await self?.evaluateActiveZombieProbe()
        }
    }

    /// Evaluates the active half-open foreground zombie probe against the exact `1,200ms` deadline:
    /// - If a `pong` or any valid frame arrived (`lastRxAtMs > baselineRxMs`), clears the probe and keeps the socket alive seamlessly.
    /// - If `elapsedMs < 1200` (`0...1199ms`), remains within the grace window without disconnecting.
    /// - If `elapsedMs >= 1200`, closes the dead zombie socket (`Close 1000`) and immediately rebuilds with `0ms` backoff and zero `.error` flash.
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
        logger.warn("WANRelay", "Half-open zombie socket timed out at \(elapsed)ms (>=1200ms); rebuilding silently")
        await reconnectNow()
        return .zombieDetectedAndReconnected(elapsedMs: elapsed)
    }

    public func notifyNetworkChanged(forceReconnect: Bool) async {
        let snap = pathProvider.currentSnapshot()
        publishState { st in
            st.physicalNetworkKind = snap.kind
            st.networkTypeLabel = snap.displayLabel
        }
        guard running, !pausedForBackground else { return }
        if snap.kind == .none {
            let old = snapshotBox.currentSocket
            snapshotBox.bindActiveSocket(nil)
            old?.close(code: 1000, reason: "network_lost")
            ledger.markInFlightUncertainOnDisconnect(nowMs: nowMsProvider())
            publishState { st in
                st.socketStatus = .disconnected
                st.desktopOnline = false
                st.lastError = "当前无网络连接，恢复联网后将自动重连"
            }
            return
        }
        pendingRecoveryTrigger = .networkDropRecovered
        if forceReconnect || snapshotBox.currentSocket == nil || snapshotBox.currentState.socketStatus != .connected {
            await reconnectNow()
        }
    }

    // MARK: - Pairing & Relay Config Mutations

    public func submitPairingCode(_ code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: #"^\d{6}$"#, options: .regularExpression) != nil else {
            publishState { st in
                st.pairingError = "请输入 6 位数字配对码"
                st.pairingBusy = false
            }
            return
        }

        guard let sock = snapshotBox.currentSocket, sock.isRunning, snapshotBox.currentState.socketStatus == .connected else {
            publishState { st in
                st.pairingError = "尚未连上中继服务器，正在重连..."
                st.pairingBusy = false
            }
            await reconnectNow()
            return
        }

        publishState { st in
            st.pairingBusy = true
            st.pairingError = nil
            st.pairingSuccessHint = false
        }

        let devName = DeviceIdentityHelper.currentDeviceDisplayName()
        let payload = Self.encodeJSONDictionary([
            "code": trimmed,
            "deviceName": devName
        ])
        _ = await sendEnvelope(
            type: ProtocolMessageType.pairRequest.rawValue,
            payloadJSON: payload,
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    public func unpairAndReset() async {
        _ = await sendEnvelope(
            type: ProtocolMessageType.pairUnpair.rawValue,
            payloadJSON: "{}",
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
        try? vault.clearWanPairing(rotateDeviceId: false)
        publishState { st in
            st.paired = false
            st.desktopOnline = false
            st.pairingBusy = false
            st.pairingError = nil
            st.pairingSuccessHint = false
        }
        if running {
            await reconnectNow()
        }
    }

    public func applyNewRelayConfig(newUrl: String, trustSelfSigned: Bool) async {
        let changed = (try? preferences.updateRelayConfig(newUrlRaw: newUrl, trustSelfSigned: trustSelfSigned, vault: vault)) ?? false
        let normalized = preferences.relayUrl
        publishState { st in
            st.relayUrl = normalized
            if changed {
                st.paired = false
                st.desktopOnline = false
            }
            st.latencyMs = nil
            st.lastError = nil
            st.protocolError = nil
            st.pairingError = nil
            st.pairingSuccessHint = false
        }
        if running {
            await reconnectNow()
        }
    }

    public func setNextRecoveryTrigger(_ trigger: ConnectionRecoveryTrigger) {
        pendingRecoveryTrigger = trigger
    }

    // MARK: - Reconnect Loop & Session Lifecycle

    private func runReconnectLoop() async {
        var backoffMs: UInt64 = Self.initialBackoffMs

        while running && !Task.isCancelled {
            if pausedForBackground {
                _ = await waitInterruptibleBackoff(ms: Self.maxBackoffMs)
                continue
            }

            let netSnap = pathProvider.currentSnapshot()
            if netSnap.kind == .none {
                publishState { st in
                    st.socketStatus = .disconnected
                    st.desktopOnline = false
                    st.physicalNetworkKind = .none
                    st.networkTypeLabel = netSnap.displayLabel
                }
                _ = await waitInterruptibleBackoff(ms: 5_000)
                continue
            }

            let relayUrl = preferences.relayUrl
            let trustSelfSigned = preferences.trustSelfSigned
            let wanCreds = vault.wanSnapshot()

            publishState { st in
                st.connectionMode = .wan
                st.socketStatus = .connecting
                st.relayUrl = relayUrl
                st.paired = wanCreds.isPaired
                st.physicalNetworkKind = netSnap.kind
                st.networkTypeLabel = netSnap.displayLabel
                st.modeSwitchingHint = nil
            }

            let (everAuthenticated, blockedBySecurityPolicy) = await openSessionOnce(
                relayUrl: relayUrl,
                trustSelfSigned: trustSelfSigned,
                credentials: wanCreds
            )

            guard running && !Task.isCancelled else { break }

            if blockedBySecurityPolicy {
                // Wait quietly until user updates Relay URL in Settings or manually triggers reconnect
                _ = await waitInterruptibleBackoff(ms: Self.maxBackoffMs)
                backoffMs = Self.initialBackoffMs
                continue
            }

            if skipNextBackoff {
                skipNextBackoff = false
                backoffMs = Self.initialBackoffMs
                continue
            }

            if everAuthenticated {
                backoffMs = Self.initialBackoffMs
            } else {
                backoffMs = min(backoffMs * 2, Self.maxBackoffMs)
            }

            let interrupted = await waitInterruptibleBackoff(ms: backoffMs)
            if interrupted {
                backoffMs = Self.initialBackoffMs
            }
        }
    }

    private func openSessionOnce(
        relayUrl: String,
        trustSelfSigned: Bool,
        credentials: WanCredentialSnapshot
    ) async -> (everAuthenticated: Bool, blockedBySecurityPolicy: Bool) {
        // Hard security requirement (Spec §2.2 & RelayTransport.kt:298):
        // Block plaintext ws:// on public hosts locally without opening any socket!
        if Self.isForbiddenPlaintextWANURL(relayUrl) {
            let msg = "安全策略拒绝外网明文 ws:// 连接，请使用 wss://"
            logger.error("WANRelay", msg, meta: ["relayUrl": relayUrl])
            publishState { st in
                st.socketStatus = .error
                st.desktopOnline = false
                st.lastError = msg
            }
            return (false, true)
        }

        guard let parsedURL = URL(string: relayUrl),
              let scheme = parsedURL.scheme?.lowercased(),
              (scheme == "wss" || scheme == "ws"),
              let host = parsedURL.host, !host.isEmpty else {
            let msg = "中继地址格式无效: \(relayUrl)"
            publishState { st in
                st.socketStatus = .error
                st.desktopOnline = false
                st.lastError = msg
            }
            return (false, true)
        }

        let dialOptions = WebSocketDialOptions(
            url: parsedURL,
            mode: .wan,
            trustSelfSignedTLS: trustSelfSigned,
            expectedTLSHost: host,
            connectTimeoutSeconds: 10.0
        )

        let conn = wsFactory.openConnection(dialOptions)
        snapshotBox.bindActiveSocket(conn)
        var everAuthenticated = false

        for await event in conn.events {
            guard running && !Task.isCancelled else {
                conn.close(code: 1000, reason: "stopped")
                break
            }

            switch event {
            case .opened:
                lastRxAtMs = nowMsProvider()
                let netLabel = pathProvider.currentSnapshot().displayLabel
                publishState { st in
                    st.socketStatus = .connected
                    st.lastError = nil
                    st.networkTypeLabel = netLabel
                }

                let deviceId = credentials.deviceId.isEmpty ? vault.currentDeviceId : credentials.deviceId
                let helloJSON = Self.encodeJSONDictionary([
                    "role": "phone",
                    "deviceId": deviceId,
                    "deviceToken": credentials.deviceToken,
                    "deviceName": DeviceIdentityHelper.currentDeviceDisplayName(),
                    "appVersion": preferences.appVersion,
                ])
                _ = await sendEnvelope(
                    type: ProtocolMessageType.hello.rawValue,
                    payloadJSON: helloJSON,
                    reqId: UUID().uuidString.lowercased(),
                    policy: .readOnlyQuery
                )
                startPingLoop(for: conn)

            case .binaryFrameRejected(let byteCount):
                let msg = "收到不支持的二进制帧 (\(byteCount) bytes)，Protocol v1 仅允许 UTF-8 JSON 文本帧"
                logger.warn("WANRelay", msg)
                publishState { st in
                    st.protocolError = msg
                }

            case .textFrame(let text):
                lastRxAtMs = nowMsProvider()
                if await handleIncomingText(text) {
                    everAuthenticated = true
                }

            case .closed(let code, _):
                cleanupClosedConnection(conn, closeCode: code, errorMessage: nil)

            case .failed(let errorDescription, let isTLSHandshakeFailure):
                let friendly: String
                if isTLSHandshakeFailure && !trustSelfSigned {
                    friendly = "TLS 证书校验失败：若使用 VPS 公网 IP 免域名直连，请在「设置」开启「信任自签 TLS 证书」后重连"
                } else {
                    friendly = errorDescription.isEmpty ? "网络连接中断" : errorDescription
                }
                logger.warn("WANRelay", "Socket failure: \(friendly)")
                cleanupClosedConnection(conn, closeCode: 1006, errorMessage: friendly)
            }
        }

        cleanupClosedConnection(conn, closeCode: 1000, errorMessage: nil)
        return (everAuthenticated, false)
    }

    private func cleanupClosedConnection(
        _ conn: ManagedWebSocketConnectionProtocol,
        closeCode: Int,
        errorMessage: String?
    ) {
        guard snapshotBox.currentSocket === conn else { return }
        snapshotBox.bindActiveSocket(nil)
        pingLoopTask?.cancel()
        pingLoopTask = nil
        ledger.markInFlightUncertainOnDisconnect(nowMs: nowMsProvider())

        if closeCode == 4004 {
            try? vault.clearWanPairing(rotateDeviceId: false)
        }

        guard running else { return }
        let netLabel = pathProvider.currentSnapshot().displayLabel
        publishState { st in
            if closeCode == 4004 {
                st.paired = false
                st.pairingSuccessHint = false
            }
            st.socketStatus = (errorMessage != nil) ? .error : .disconnected
            st.desktopOnline = false
            st.pairingBusy = false
            if let errorMessage {
                st.lastError = errorMessage
            }
            st.networkTypeLabel = netLabel
        }
    }

    private func startPingLoop(for conn: ManagedWebSocketConnectionProtocol) {
        pingLoopTask?.cancel()
        pingLoopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.sendPingIfActive(conn)
            let intervalNs = UInt64(ProtocolConstants.wanPingIntervalMs) * 1_000_000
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
        let payload = Self.encodeJSONDictionary(["mode": ConnectionMode.wan.rawValue])
        _ = await sendEnvelope(
            type: ProtocolMessageType.clientMode.rawValue,
            payloadJSON: payload,
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    private func emitRecoveryOnlineIfNeeded() {
        let activeOpen = preferences.loadActiveOpenSession()
        let event = ConnectionRecoveryEvent(
            trigger: pendingRecoveryTrigger,
            mode: .wan,
            lastOpenSessionId: activeOpen?.sessionId,
            lastOpenSessionSource: activeOpen?.source
        )
        pendingRecoveryTrigger = .networkDropRecovered
        recoveryHub.broadcast(event)
    }

    // MARK: - Protocol v1 WAN Frame Handler

    private func handleIncomingText(_ text: String) async -> Bool {
        guard let rawData = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            return false
        }

        let reqId = (obj["reqId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString.lowercased()
        let ts = Self.jsonInt64(obj["ts"]) ?? nowMsProvider()
        let version = Self.jsonInt(obj["v"])

        // Hard requirement: explicit version mismatch error on both ends, never silent!
        if version != ProtocolConstants.version {
            let receivedStr = version.map(String.init) ?? String(describing: obj["v"] ?? "null")
            let msg = "协议版本不匹配：手机端 v=\(ProtocolConstants.version)，收到 v=\(receivedStr)"
            publishState { st in
                st.protocolError = msg
                st.lastError = msg
            }
            let errPayload = Self.encodeJSONDictionary([
                "code": "version_mismatch",
                "message": msg,
                "expectedVersion": ProtocolConstants.version,
            ])
            _ = await sendEnvelope(
                type: ProtocolMessageType.protocolError.rawValue,
                payloadJSON: errPayload,
                reqId: reqId,
                policy: .readOnlyQuery
            )
            return false
        }

        guard let type = obj["type"] as? String, !type.isEmpty else {
            return false
        }
        let payload = (obj["payload"] as? [String: Any]) ?? [:]
        let now = nowMsProvider()
        ledger.reconcileInboundFrame(type: type, reqId: reqId, rawText: text, nowMs: now)

        switch type {
        case ProtocolMessageType.pong.rawValue:
            let clientTs = Self.jsonInt64(payload["clientTs"])
            let peerOnline = payload["peerOnline"] as? Bool
            let rtt = clientTs.map { max(Int64(1), now - $0) }
            let netLabel = pathProvider.currentSnapshot().displayLabel
            let wasOnline = snapshotBox.currentState.paired && snapshotBox.currentState.desktopOnline
            let nextState = publishState { st in
                if let rtt { st.latencyMs = rtt }
                if st.paired, let peerOnline {
                    st.desktopOnline = peerOnline
                }
                st.networkTypeLabel = netLabel
            }
            if !wasOnline && nextState.paired && nextState.desktopOnline {
                emitRecoveryOnlineIfNeeded()
            }
            return true

        case ProtocolMessageType.helloAck.rawValue:
            let paired = (payload["paired"] as? Bool) ?? false
            let peerOnline = (payload["peerOnline"] as? Bool) ?? false
            if !paired {
                try? vault.clearWanPairing(rotateDeviceId: false)
            }
            publishState { st in
                st.paired = paired
                st.desktopOnline = paired && peerOnline
                st.protocolError = nil
                st.lastError = nil
            }
            await sendPingNow()
            // Alignment v1.1 §3.4 #4: ONLY send client.mode when paired && peerOnline!
            if paired && peerOnline {
                await reportClientModeToBridge()
                emitRecoveryOnlineIfNeeded()
            }
            return true

        case ProtocolMessageType.helloError.rawValue:
            let code = (payload["code"] as? String) ?? ""
            let msg = (payload["message"] as? String) ?? "中继握手鉴权失败"
            if code == "invalid_token" {
                try? vault.clearWanPairing(rotateDeviceId: false)
                publishState { st in
                    st.paired = false
                    st.desktopOnline = false
                    st.pairingBusy = false
                    st.pairingError = msg
                    st.lastError = msg
                }
            } else {
                publishState { st in
                    st.desktopOnline = false
                    st.lastError = msg
                }
            }
            return false

        case ProtocolMessageType.pairResult.rawValue:
            let success = (payload["success"] as? Bool) ?? false
            if success {
                let token = (payload["deviceToken"] as? String) ?? ""
                let bridgeId = (payload["bridgeDeviceId"] as? String) ?? ""
                let bridgeOnline = (payload["bridgeOnline"] as? Bool) ?? true
                if !token.isEmpty && !bridgeId.isEmpty {
                    try? vault.saveWanPairing(deviceToken: token, pairedBridgeId: bridgeId)
                }
                publishState { st in
                    st.paired = true
                    st.desktopOnline = bridgeOnline
                    st.pairingBusy = false
                    st.pairingError = nil
                    st.pairingSuccessHint = true
                }
                await sendPingNow()
                if bridgeOnline {
                    await reportClientModeToBridge()
                    emitRecoveryOnlineIfNeeded()
                }
            } else {
                let errMsg = (payload["message"] as? String) ?? "配对失败，请检查配对码"
                publishState { st in
                    st.pairingBusy = false
                    st.pairingError = errMsg
                    st.pairingSuccessHint = false
                }
            }
            return success

        case ProtocolMessageType.pairUnpaired.rawValue:
            try? vault.clearWanPairing(rotateDeviceId: false)
            publishState { st in
                st.paired = false
                st.desktopOnline = false
                st.pairingSuccessHint = false
            }
            return false

        case ProtocolMessageType.presence.rawValue:
            let online = (payload["online"] as? Bool) ?? false
            let wasOnline = snapshotBox.currentState.paired && snapshotBox.currentState.desktopOnline
            let netLabel = pathProvider.currentSnapshot().displayLabel
            let nextState = publishState { st in
                st.desktopOnline = st.paired && online
                st.networkTypeLabel = netLabel
            }
            if nextState.paired && online {
                await reportClientModeToBridge()
                if !wasOnline {
                    emitRecoveryOnlineIfNeeded()
                }
            }
            return true

        case ProtocolMessageType.desktopOffline.rawValue:
            publishState { st in
                st.desktopOnline = false
            }
            frameHub.broadcast(InboundProtocolFrame(v: ProtocolConstants.version, type: type, reqId: reqId, ts: ts, rawText: text))
            return true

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
            return true
        }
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
                self.completeBackoffWaitIfNeeded(wokenEarly: false)
            }
        }
        if sleepTask.isCancelled {
            wasWokenEarly = true
        }
        sleepTask.cancel()
        return wasWokenEarly
    }

    private func wakeBackoffIfWaiting() {
        completeBackoffWaitIfNeeded(wokenEarly: true)
    }

    private func completeBackoffWaitIfNeeded(wokenEarly: Bool) {
        guard let cont = backoffWakeContinuation else { return }
        backoffWakeContinuation = nil
        cont.resume()
    }

    public static func isForbiddenPlaintextWANURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("ws://") else { return false }
        let hostSlice = String(lower.dropFirst("ws://".count))
            .split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        let cleanHost: String
        if hostSlice.hasPrefix("[") {
            cleanHost = String(hostSlice.prefix(while: { $0 != "]" }) + "]")
        } else {
            cleanHost = hostSlice.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostSlice
        }
        let allowedLoopbacks: Set<String> = ["127.0.0.1", "localhost", "[::1]", "::1"]
        return !allowedLoopbacks.contains(cleanHost)
    }

    internal static func composeEnvelopeJSON(type: String, reqId: String, ts: Int64, payloadJSON: String) -> String {
        let cleanPayload = payloadJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let safePayload = cleanPayload.isEmpty ? "{}" : cleanPayload
        let escapedType = escapeJSONString(type)
        let escapedReqId = escapeJSONString(reqId)
        return "{\"v\":\(ProtocolConstants.version),\"type\":\"\(escapedType)\",\"reqId\":\"\(escapedReqId)\",\"ts\":\(ts),\"payload\":\(safePayload)}"
    }

    internal static func encodeJSONDictionary(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func escapeJSONString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    internal static func jsonInt(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber {
            // Reject JSON booleans masquerading as NSNumber (0/1)
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        return nil
    }

    internal static func jsonInt64(_ raw: Any?) -> Int64? {
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.int64Value
        }
        return nil
    }
}
