import Foundation
import Combine
import ClawBridgeProtocol
import ClawBridgeSecurity

/// Dual-Mode Connection Coordinator (`@MainActor ObservableObject` & `ConnectionTransportProtocol` facade).
///
/// Enforces all ClawBridge Networking & iOS Recovery Iron Rules:
/// 1. Single active transport at all times (`WANRelayTransport` OR `LANDirectTransport` — never both simultaneously;
///    switching closes the old socket with `1000` before opening the new socket).
/// 2. Complete isolation between WAN (`deviceToken` + `pairedBridgeId`) and LAN (`lanToken`) credentials in `KeychainVault`.
/// 3. Smart Wi-Fi / 5G·4G auto-roaming (`decideAutoNetworkAction`, 450ms handover debounce, ~3s outside-Wi-Fi fallback
///    to WAN with `autoProbeFailedNetworkKey` anti-loop memory, and per-network manual override).
/// 4. iOS background graceful drain (`beginBackgroundTask` <=25s), `.inactive` Face ID sheet protection, `<100ms`
///    foreground zombie socket detection & fast reconnect, and `OutboundRequestLedger` idempotency with ZERO replay of mutations.
@MainActor
public final class DualModeConnectionCoordinator: ObservableObject, ConnectionTransportProtocol {
    public static let handoverDebounceMs: UInt64 = 450
    public static let bannerHoldMs: Int64 = 4_000

    @Published public private(set) var uiState: ConnectionUiState

    public let preferences: ConnectionPreferencesStore
    public let vault: KeychainVault
    public let ledger: OutboundRequestLedger
    public let logger: SanitizedLocalLogger
    public let pathObserver: NetworkPathProviding
    public let lifecycleManager: IOSConnectionLifecycleManager
    public let wanTransport: WANRelayTransport
    public let lanTransport: LANDirectTransport

    private let nowMsProvider: @Sendable () -> Int64
    private let nonisolatedStateMirror: FastCoordinatorMirror
    private let stateStreamHub = TransportStreamHub<ConnectionUiState>(bufferLimit: 64)
    private let frameStreamHub = TransportStreamHub<InboundProtocolFrame>(bufferLimit: 512)
    private let recoveryStreamHub = TransportStreamHub<ConnectionRecoveryEvent>(bufferLimit: 32)

    private var started = false
    private var activeMode: ConnectionMode
    private var lastPhysicalNet: PhysicalNetworkSnapshot
    private var manualOverrideNetworkKey: String?
    private var autoProbeFailedNetworkKey: String?
    private var activeSwitchIsAutoWifiProbe = false
    private var transientHint: String?
    private var transientHintUntilMs: Int64 = 0
    private var externalPendingDrainCheck: (@Sendable () -> Bool)?

    private nonisolated let taskBag = CoordinatorTaskBag()
    private let configuredDebounceMs: UInt64

    public init(
        preferences: ConnectionPreferencesStore = ConnectionPreferencesStore(),
        vault: KeychainVault = KeychainVault(),
        ledger: OutboundRequestLedger? = nil,
        logger: SanitizedLocalLogger? = nil,
        pathObserver: NetworkPathProviding = NetworkPathObserver(),
        wsFactory: WebSocketClientFactoryProtocol = URLSessionWebSocketClientFactory(),
        lanDiscoveryDriver: LANDiscoveryAndProbeDriverProtocol = SystemLANDiscoveryAndProbeDriver(),
        bgDriver: BackgroundTaskAssertionDriverProtocol,
        handoverDebounceMs: UInt64 = DualModeConnectionCoordinator.handoverDebounceMs,
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.configuredDebounceMs = handoverDebounceMs
        self.preferences = preferences
        self.vault = vault
        let resolvedLedger = ledger ?? OutboundRequestLedger(
            fileURL: OutboundRequestLedger.defaultStorageURL(),
            reconcileCrashOnInit: true,
            nowMs: nowMsProvider()
        )
        self.ledger = resolvedLedger
        let resolvedLogger = logger ?? SanitizedLocalLogger(secretProvider: { [vault] in
            vault.activeRedactionSecrets()
        })
        self.logger = resolvedLogger
        self.pathObserver = pathObserver
        self.nowMsProvider = nowMsProvider
        self.lifecycleManager = IOSConnectionLifecycleManager(bgDriver: bgDriver, nowMsProvider: nowMsProvider)

        let wan = WANRelayTransport(
            preferences: preferences,
            vault: vault,
            ledger: resolvedLedger,
            logger: resolvedLogger,
            wsFactory: wsFactory,
            pathProvider: pathObserver,
            nowMsProvider: nowMsProvider
        )
        let lan = LANDirectTransport(
            preferences: preferences,
            vault: vault,
            ledger: resolvedLedger,
            logger: resolvedLogger,
            wsFactory: wsFactory,
            discoveryDriver: lanDiscoveryDriver,
            pathProvider: pathObserver,
            nowMsProvider: nowMsProvider
        )
        self.wanTransport = wan
        self.lanTransport = lan

        let savedMode = preferences.connectionMode
        self.activeMode = savedMode
        let initialNet = pathObserver.currentSnapshot()
        self.lastPhysicalNet = initialNet

        let baseState = (savedMode == .lan) ? lan.currentUiState : wan.currentUiState
        let initialUi = Self.computeDecoratedState(
            base: baseState,
            mode: savedMode,
            lastNet: initialNet,
            autoSwitchEnabled: preferences.autoNetworkSwitch,
            manualOverrideKey: nil,
            transientHint: nil,
            transientHintUntilMs: 0,
            nowMs: nowMsProvider()
        )
        self.uiState = initialUi
        self.nonisolatedStateMirror = FastCoordinatorMirror(
            initialState: initialUi,
            initialMode: savedMode,
            wan: wan,
            lan: lan
        )

        attachInternalStreams()
    }

    @available(iOSApplicationExtension, unavailable, message: "Pass an explicit bgDriver such as NoOpBackgroundTaskAssertionDriver() in App Extensions.")
    public convenience init(
        preferences: ConnectionPreferencesStore = ConnectionPreferencesStore(),
        vault: KeychainVault = KeychainVault(),
        ledger: OutboundRequestLedger? = nil,
        logger: SanitizedLocalLogger? = nil,
        pathObserver: NetworkPathProviding = NetworkPathObserver(),
        wsFactory: WebSocketClientFactoryProtocol = URLSessionWebSocketClientFactory(),
        lanDiscoveryDriver: LANDiscoveryAndProbeDriverProtocol = SystemLANDiscoveryAndProbeDriver(),
        handoverDebounceMs: UInt64 = DualModeConnectionCoordinator.handoverDebounceMs,
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.init(
            preferences: preferences,
            vault: vault,
            ledger: ledger,
            logger: logger,
            pathObserver: pathObserver,
            wsFactory: wsFactory,
            lanDiscoveryDriver: lanDiscoveryDriver,
            bgDriver: SystemBackgroundTaskAssertionDriver(),
            handoverDebounceMs: handoverDebounceMs,
            nowMsProvider: nowMsProvider
        )
    }

    deinit {
        taskBag.cancelAll()
    }

    // MARK: - Nonisolated Streams & Synchronous Send (ConnectionTransportProtocol)

    public nonisolated var currentUiState: ConnectionUiState {
        nonisolatedStateMirror.currentState
    }

    public nonisolated var uiStateStream: AsyncStream<ConnectionUiState> {
        stateStreamHub.makeStream(initialValue: nonisolatedStateMirror.currentState)
    }

    public nonisolated var incomingFrames: AsyncStream<InboundProtocolFrame> {
        frameStreamHub.makeStream()
    }

    public nonisolated var recoveryEvents: AsyncStream<ConnectionRecoveryEvent> {
        recoveryStreamHub.makeStream()
    }

    @discardableResult
    public nonisolated func sendRawEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) -> Bool {
        switch nonisolatedStateMirror.currentMode {
        case .lan:
            return lanTransport.sendRawEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        case .wan:
            return wanTransport.sendRawEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        }
    }

    @discardableResult
    public nonisolated func sendEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) async -> SendEnvelopeOutcome {
        switch nonisolatedStateMirror.currentMode {
        case .lan:
            return await lanTransport.sendEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        case .wan:
            return await wanTransport.sendEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        }
    }

    // MARK: - MainActor Public Controls (1:1 Bound by ClawBridgeUI & ClawBridgeCore)

    public func start() {
        enqueueTransition { [weak self] in
            await self?.awaitStart()
        }
    }

    public func awaitStart() async {
        pathObserver.start()
        if started {
            if activeMode == .lan {
                await lanTransport.start()
            } else {
                await wanTransport.start()
            }
            return
        }
        started = true

        let hadPreviousSession = preferences.loadActiveOpenSession() != nil
            || !ledger.allEntriesSnapshot().isEmpty
        let initialTrigger: ConnectionRecoveryTrigger = hadPreviousSession ? .coldLaunchAfterKill : .initialConnect
        await wanTransport.setNextRecoveryTrigger(initialTrigger)
        await lanTransport.setNextRecoveryTrigger(initialTrigger)

        let savedMode = preferences.connectionMode
        let autoEnabled = preferences.autoNetworkSwitch
        let net = pathObserver.currentSnapshot()
        lastPhysicalNet = net

        let isWanReady = preferences.isRelayConfigured || vault.wanSnapshot().isPaired
        let decision = decideAutoNetworkAction(
            net: net,
            currentMode: savedMode,
            autoNetworkSwitchEnabled: autoEnabled,
            isWanConfiguredOrPaired: isWanReady,
            manualOverrideNetworkKey: nil,
            autoProbeFailedNetworkKey: nil
        )

        switch decision {
        case .switchToLanAutoProbe(let hint):
            await performInternalModeSwitch(targetMode: .lan, isAutoWifiProbe: true, bannerHint: hint)
        case .switchToWan(let hint):
            await performInternalModeSwitch(targetMode: .wan, isAutoWifiProbe: false, bannerHint: hint)
        case .keepCurrent:
            setActiveModeInternal(savedMode)
            if savedMode == .lan {
                await wanTransport.stop(reason: "single_mode_init_lan")
                refreshDecoratedState()
                if autoEnabled && net.kind.isLocalLanCapable {
                    activeSwitchIsAutoWifiProbe = true
                    await lanTransport.startAutoProbe()
                } else {
                    await lanTransport.start()
                }
            } else {
                await lanTransport.stop(reason: "single_mode_init_wan")
                refreshDecoratedState()
                await wanTransport.start()
            }
        }
    }

    public func stop() {
        stop(reason: "stopped")
    }

    public func stop(reason: String) {
        enqueueTransition { [weak self] in
            await self?.awaitStop(reason: reason)
        }
    }

    public func awaitStop(reason: String = "stopped") async {
        started = false
        taskBag.cancelDebounce()
        activeSwitchIsAutoWifiProbe = false
        pathObserver.stop()
        await lanTransport.stop(reason: reason)
        await wanTransport.stop(reason: reason)
        refreshDecoratedState()
    }

    /// Explicit user tap on the >=56pt top dual-mode switch bar.
    /// Pins `targetMode` on the current `networkKey` and automatically resumes smart switching next time the network changes.
    public func switchMode(_ targetMode: ConnectionMode) {
        enqueueTransition { [weak self] in
            await self?.awaitSwitchMode(targetMode)
        }
    }

    public func awaitSwitchMode(_ targetMode: ConnectionMode) async {
        let net = pathObserver.currentSnapshot()
        lastPhysicalNet = net
        if preferences.autoNetworkSwitch && net.networkKey != "init" && net.networkKey != "none" {
            manualOverrideNetworkKey = net.networkKey
        }
        if targetMode == .lan {
            autoProbeFailedNetworkKey = nil
        }
        activeSwitchIsAutoWifiProbe = false
        let hint = (targetMode == .lan)
            ? "已手动切换至内网直连，正在发现局域网电脑..."
            : "已手动切换至外网中继，正在重连..."
        await performInternalModeSwitch(targetMode: targetMode, isAutoWifiProbe: false, bannerHint: hint)
    }

    public func toggleOrResumeAutoNetworkSwitch() {
        enqueueTransition { [weak self] in
            await self?.awaitToggleOrResumeAutoNetworkSwitch()
        }
    }

    public func awaitToggleOrResumeAutoNetworkSwitch() async {
        let curAuto = preferences.autoNetworkSwitch
        let pausedOnThisNet = curAuto
            && manualOverrideNetworkKey != nil
            && manualOverrideNetworkKey == lastPhysicalNet.networkKey

        if !curAuto || pausedOnThisNet {
            manualOverrideNetworkKey = nil
            autoProbeFailedNetworkKey = nil
            preferences.autoNetworkSwitch = true
            setTransientBanner("已开启智能随网切换（Wi-Fi 优先内网 / 5G·4G 自动外网）")
            await evaluateNetworkAndMaybeSwitch(forceCheck: true)
        } else {
            activeSwitchIsAutoWifiProbe = false
            preferences.autoNetworkSwitch = false
            setTransientBanner("已关闭智能随网切换，保持当前手动模式")
            refreshDecoratedState()
        }
    }

    public func setAutoNetworkSwitchEnabled(_ enabled: Bool) {
        enqueueTransition { [weak self] in
            await self?.awaitSetAutoNetworkSwitchEnabled(enabled)
        }
    }

    public func awaitSetAutoNetworkSwitchEnabled(_ enabled: Bool) async {
        manualOverrideNetworkKey = nil
        autoProbeFailedNetworkKey = nil
        if !enabled {
            activeSwitchIsAutoWifiProbe = false
        }
        preferences.autoNetworkSwitch = enabled
        if enabled {
            setTransientBanner("已开启智能随网切换")
            await evaluateNetworkAndMaybeSwitch(forceCheck: true)
        } else {
            refreshDecoratedState()
        }
    }

    public func connectLanManualHost(_ rawHostPort: String) {
        enqueueTransition { [weak self] in
            await self?.awaitConnectLanManualHost(rawHostPort)
        }
    }

    public func awaitConnectLanManualHost(_ rawHostPort: String) async {
        lastPhysicalNet = pathObserver.currentSnapshot()
        autoProbeFailedNetworkKey = nil
        activeSwitchIsAutoWifiProbe = false
        if activeMode != .lan {
            preferences.connectionMode = .lan
            setActiveModeInternal(.lan)
            await wanTransport.stop(reason: "manual_lan_connect")
        }
        await lanTransport.connectWithManualHost(rawHostPort)
        refreshDecoratedState()
    }

    public func getLanPairingSnapshot() -> LANPairingSnapshot {
        preferences.lanSnapshot(vault: vault)
    }

    public func unpairLanOnly() {
        enqueueTransition { [weak self] in
            guard let self else { return }
            await self.lanTransport.unpairAndReset()
            self.refreshDecoratedState()
        }
    }

    public func unpairWanOnly() {
        enqueueTransition { [weak self] in
            guard let self else { return }
            await self.wanTransport.unpairAndReset()
            self.refreshDecoratedState()
        }
    }

    public func unpairAndReset() {
        if activeMode == .lan {
            unpairLanOnly()
        } else {
            unpairWanOnly()
        }
    }

    public func reconnectNow() {
        enqueueTransition { [weak self] in
            guard let self else { return }
            if self.activeMode == .lan {
                await self.lanTransport.reconnectNow()
            } else {
                await self.wanTransport.reconnectNow()
            }
        }
    }

    public func sendPingNow() {
        Task { [weak self] in
            guard let self else { return }
            if self.activeMode == .lan {
                await self.lanTransport.sendPingNow()
            } else {
                await self.wanTransport.sendPingNow()
            }
        }
    }

    public func submitPairingCode(_ code: String) {
        enqueueTransition { [weak self] in
            guard let self else { return }
            if self.activeMode == .lan {
                await self.lanTransport.submitPairingCode(code)
            } else {
                await self.wanTransport.submitPairingCode(code)
            }
        }
    }

    public func applyNewRelayConfig(url: String, trustSelfSigned: Bool) {
        enqueueTransition { [weak self] in
            guard let self else { return }
            await self.wanTransport.applyNewRelayConfig(newUrl: url, trustSelfSigned: trustSelfSigned)
            self.refreshDecoratedState()
        }
    }

    public func recordActiveOpenSession(sessionId: String?, source: String?) {
        preferences.saveActiveOpenSession(sessionId: sessionId, source: source)
    }

    public func bindExternalPendingDrainCheck(_ checker: @escaping @Sendable () -> Bool) {
        externalPendingDrainCheck = checker
    }

    // MARK: - iOS Foreground / Background Lifecycle & Short Background Refresh

    public func onScenePhaseChanged(_ phase: IOSAppLifecyclePhase) {
        switch phase {
        case .inactive:
            Task { [lifecycleManager] in
                await lifecycleManager.enterInactive()
            }
        case .background:
            let extraCheck = externalPendingDrainCheck
            let ledgerRef = ledger
            Task { [weak self] in
                guard let self else { return }
                await self.lifecycleManager.enterBackground(
                    hasPendingWork: {
                        ledgerRef.hasInFlightMutations || (extraCheck?() ?? false)
                    },
                    onReadyToSuspend: { [wan = self.wanTransport, lan = self.lanTransport] in
                        await wan.suspendForBackground()
                        await lan.suspendForBackground()
                    }
                )
            }
        case .active:
            onForegroundResume()
        }
    }

    public func onForegroundResume() {
        enqueueTransition { [weak self] in
            await self?.performForegroundInstantResume()
        }
    }

    /// Executes `<100ms` physical path re-check, mode handover (if user moved Wi-Fi <-> 5G while phone was locked),
    /// and zombie socket probe / `0ms` fast reconnect.
    public func performForegroundInstantResume() async {
        let modeSnap = activeMode
        let recoveryInfo = await lifecycleManager.beginForegroundRecovery(activeMode: modeSnap)

        if !started {
            await awaitStart()
            await lifecycleManager.markForegroundActive()
            return
        }

        let prevKey = lastPhysicalNet.networkKey
        let curNet = pathObserver.currentSnapshot()
        let keyChangedWhileBackgrounded = (prevKey != "init" && prevKey != curNet.networkKey)

        if preferences.autoNetworkSwitch {
            await evaluateNetworkAndMaybeSwitch(forceCheck: false)
        }

        // If evaluateNetworkAndMaybeSwitch did NOT already switch modes, resume the active transport immediately
        if activeMode == modeSnap {
            let forceImmediate = recoveryInfo.forceImmediateReconnect || keyChangedWhileBackgrounded
            if activeMode == .lan {
                await lanTransport.resumeFromForeground(forceImmediateReconnect: forceImmediate, trigger: .foregroundResume)
            } else {
                await wanTransport.resumeFromForeground(forceImmediateReconnect: forceImmediate, trigger: .foregroundResume)
            }
        }

        await lifecycleManager.markForegroundActive()
    }

    /// Used by `BGTaskCoordinator` during `ScenePhase.background` to drain in-flight chunks/acks cleanly before suspend.
    public nonisolated func flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: TimeInterval = 25.0) async -> Bool {
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.05, min(25.0, timeoutSeconds)) * 1_000_000_000)
        while ledger.hasInFlightMutations {
            if DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                break
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let completed = !ledger.hasInFlightMutations
        await wanTransport.suspendForBackground()
        await lanTransport.suspendForBackground()
        return completed
    }

    /// Used by `BGTaskCoordinator` (`BGAppRefreshTask` / `BGProcessingTask`) or low-risk notification action
    /// to establish a transient connection, drain Relay's 200-item FIFO `offlineQueue`, run an optional action, and close cleanly.
    public func performShortBackgroundSync(
        trigger: ConnectionRecoveryTrigger = .backgroundRefresh,
        budgetSeconds: TimeInterval = 20.0,
        actionAfterAuth: (@Sendable () async -> Void)? = nil
    ) async -> Bool {
        await lifecycleManager.markBackgroundTaskAwake(trigger: trigger)
        defer {
            Task { [lifecycleManager] in
                await lifecycleManager.markBackgroundTaskCompleted()
            }
        }

        let targetIsLan = (activeMode == .lan && pathObserver.currentSnapshot().kind.isLocalLanCapable)
        if targetIsLan {
            await lanTransport.setNextRecoveryTrigger(trigger)
            await lanTransport.start()
        } else {
            await wanTransport.setNextRecoveryTrigger(trigger)
            await wanTransport.start()
        }

        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(max(1.0, budgetSeconds - 2.0) * 1_000_000_000)
        var authenticated = false
        while DispatchTime.now().uptimeNanoseconds < deadlineNs {
            let st = targetIsLan ? lanTransport.currentUiState : wanTransport.currentUiState
            if st.socketStatus == .connected && st.paired {
                authenticated = true
                break
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }

        if authenticated {
            if let actionAfterAuth {
                await actionAfterAuth()
            }
            // Allow 1.2s quiet window for Relay offlineQueue (up to 200 FIFO notifications) to finish streaming
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }

        if !started {
            if targetIsLan {
                await lanTransport.stop(reason: "bg_refresh_done")
            } else {
                await wanTransport.stop(reason: "bg_refresh_done")
            }
        } else {
            await wanTransport.suspendForBackground()
            await lanTransport.suspendForBackground()
        }
        return authenticated
    }

    // MARK: - Internal Mode Handover & Auto-Roaming Evaluation

    private func performInternalModeSwitch(
        targetMode: ConnectionMode,
        isAutoWifiProbe: Bool,
        bannerHint: String?
    ) async {
        preferences.connectionMode = targetMode
        setActiveModeInternal(targetMode)
        activeSwitchIsAutoWifiProbe = isAutoWifiProbe
        if let hint = bannerHint, !hint.isEmpty {
            setTransientBanner(hint)
        }

        if targetMode == .lan {
            // Single-active-socket rule: stop WAN (Close 1000) BEFORE starting LAN
            await wanTransport.stop(reason: "switched_to_lan")
            await lanTransport.setNextRecoveryTrigger(.modeHandover)
            let snap = preferences.lanSnapshot(vault: vault)
            publishDecorated(
                base: ConnectionUiState(
                    connectionMode: .lan,
                    socketStatus: .connecting,
                    relayUrl: preferences.relayUrl,
                    paired: snap.isPaired,
                    lanKnownIp: snap.knownIp,
                    lanManualHost: snap.manualHostOverride,
                    lanPairedDeviceName: snap.bridgeDeviceName,
                    modeSwitchingHint: bannerHint
                )
            )
            if isAutoWifiProbe {
                await lanTransport.startAutoProbe()
            } else {
                await lanTransport.start()
            }
        } else {
            // Single-active-socket rule: stop LAN (Close 1000) BEFORE starting WAN
            await lanTransport.stop(reason: "switched_to_wan")
            await wanTransport.setNextRecoveryTrigger(.modeHandover)
            let wanCred = vault.wanSnapshot()
            publishDecorated(
                base: ConnectionUiState(
                    connectionMode: .wan,
                    socketStatus: .connecting,
                    relayUrl: preferences.relayUrl,
                    paired: wanCred.isPaired,
                    modeSwitchingHint: bannerHint
                )
            )
            await wanTransport.start()
        }
    }

    internal func evaluateNetworkAndMaybeSwitch(forceCheck: Bool) async {
        let prevKey = lastPhysicalNet.networkKey
        let net = pathObserver.currentSnapshot()
        lastPhysicalNet = net
        let keyChanged = (prevKey != "init" && prevKey != net.networkKey)

        if keyChanged {
            if let manualKey = manualOverrideNetworkKey, manualKey != net.networkKey {
                manualOverrideNetworkKey = nil
            }
            if let failedKey = autoProbeFailedNetworkKey, failedKey != net.networkKey {
                autoProbeFailedNetworkKey = nil
            }
        }

        let autoEnabled = preferences.autoNetworkSwitch
        let isWanReady = preferences.isRelayConfigured || vault.wanSnapshot().isPaired

        let decision = decideAutoNetworkAction(
            net: net,
            currentMode: activeMode,
            autoNetworkSwitchEnabled: autoEnabled,
            isWanConfiguredOrPaired: isWanReady,
            manualOverrideNetworkKey: manualOverrideNetworkKey,
            autoProbeFailedNetworkKey: autoProbeFailedNetworkKey
        )

        switch decision {
        case .switchToLanAutoProbe(let hint):
            await performInternalModeSwitch(targetMode: .lan, isAutoWifiProbe: true, bannerHint: hint)

        case .switchToWan(let hint):
            await performInternalModeSwitch(targetMode: .wan, isAutoWifiProbe: false, bannerHint: hint)

        case .keepCurrent:
            if activeMode == .lan {
                if autoEnabled && net.kind.isLocalLanCapable && (keyChanged || forceCheck) && autoProbeFailedNetworkKey != net.networkKey {
                    activeSwitchIsAutoWifiProbe = true
                    await lanTransport.startAutoProbe()
                } else {
                    await lanTransport.notifyNetworkChanged(forceReconnect: keyChanged)
                }
            } else {
                await wanTransport.notifyNetworkChanged(forceReconnect: keyChanged)
            }
            refreshDecoratedState()
        }
    }

    private func scheduleDebouncedNetworkEvaluation() {
        taskBag.cancelDebounce()
        let waitNs = configuredDebounceMs * 1_000_000
        taskBag.setDebounce(Task { [weak self] in
            if waitNs > 0 {
                try? await Task.sleep(nanoseconds: waitNs)
            }
            guard let self, !Task.isCancelled, self.started else { return }
            self.enqueueTransition { [weak self] in
                guard let self, self.started else { return }
                await self.evaluateNetworkAndMaybeSwitch(forceCheck: false)
            }
        })
    }

    /// Awaits completion of any queued mode transitions (used by deterministic chaos/flapping tests).
    public func awaitPendingTransitions() async {
        if let debounce = taskBag.currentDebounce() {
            _ = await debounce.value
        }
        if let queued = taskBag.currentTransition() {
            _ = await queued.value
        }
    }

    public var autoProbeFailedNetworkKeySnapshot: String? {
        autoProbeFailedNetworkKey
    }

    // MARK: - Internal Stream Subscriptions & State Decoration

    private func attachInternalStreams() {
        taskBag.addListener(Task { [weak self, wan = wanTransport] in
            for await wanState in wan.uiStateStream {
                guard let self, !Task.isCancelled else { break }
                if self.activeMode == .wan {
                    self.publishDecorated(base: wanState)
                }
            }
        })

        taskBag.addListener(Task { [weak self, lan = lanTransport] in
            for await lanState in lan.uiStateStream {
                guard let self, !Task.isCancelled else { break }
                guard self.activeMode == .lan else { continue }

                if self.activeSwitchIsAutoWifiProbe {
                    if lanState.socketStatus == .connected {
                        self.activeSwitchIsAutoWifiProbe = false
                        self.setTransientBanner("已通过 Wi-Fi 自动直连内网电脑")
                    } else if lanState.socketStatus == .error && lanState.lanDiscoveryFailed {
                        self.activeSwitchIsAutoWifiProbe = false
                        let isWanReady = self.preferences.isRelayConfigured || self.vault.wanSnapshot().isPaired
                        if self.preferences.autoNetworkSwitch && isWanReady {
                            let failedKey = self.lastPhysicalNet.networkKey
                            self.autoProbeFailedNetworkKey = failedKey
                            self.enqueueTransition { [weak self] in
                                guard let self, self.started else { return }
                                await self.performInternalModeSwitch(
                                    targetMode: .wan,
                                    isAutoWifiProbe: false,
                                    bannerHint: "当前 Wi-Fi 未发现电脑，已自动回退外网中继"
                                )
                            }
                            continue
                        }
                    }
                }
                self.publishDecorated(base: lanState)
            }
        })

        taskBag.addListener(Task { [weak self, wan = wanTransport] in
            for await frame in wan.incomingFrames {
                guard let self, !Task.isCancelled else { break }
                if self.activeMode == .wan {
                    self.frameStreamHub.broadcast(frame)
                }
            }
        })

        taskBag.addListener(Task { [weak self, lan = lanTransport] in
            for await frame in lan.incomingFrames {
                guard let self, !Task.isCancelled else { break }
                if self.activeMode == .lan {
                    self.frameStreamHub.broadcast(frame)
                }
            }
        })

        taskBag.addListener(Task { [weak self, wan = wanTransport] in
            for await rec in wan.recoveryEvents {
                guard let self, !Task.isCancelled else { break }
                if self.activeMode == .wan {
                    self.recoveryStreamHub.broadcast(rec)
                }
            }
        })

        taskBag.addListener(Task { [weak self, lan = lanTransport] in
            for await rec in lan.recoveryEvents {
                guard let self, !Task.isCancelled else { break }
                if self.activeMode == .lan {
                    self.recoveryStreamHub.broadcast(rec)
                }
            }
        })

        taskBag.addListener(Task { [weak self, observer = pathObserver] in
            for await netSnap in observer.snapshots {
                guard let self, !Task.isCancelled else { break }
                if netSnap.networkKey != self.lastPhysicalNet.networkKey {
                    if self.started {
                        self.scheduleDebouncedNetworkEvaluation()
                    } else {
                        self.lastPhysicalNet = netSnap
                        self.refreshDecoratedState()
                    }
                }
            }
        })
    }

    private func enqueueTransition(_ operation: @escaping @MainActor () async -> Void) {
        let prev = taskBag.currentTransition()
        let next = Task { @MainActor in
            _ = await prev?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
        taskBag.setTransition(next)
    }

    private func setActiveModeInternal(_ mode: ConnectionMode) {
        activeMode = mode
        nonisolatedStateMirror.updateMode(mode)
    }

    private func setTransientBanner(_ text: String, durationMs: Int64 = DualModeConnectionCoordinator.bannerHoldMs) {
        let until = nowMsProvider() + durationMs
        transientHint = text
        transientHintUntilMs = until
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(100, durationMs + 60)) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.nowMsProvider() >= self.transientHintUntilMs {
                self.transientHint = nil
                self.refreshDecoratedState()
            }
        }
    }

    private func refreshDecoratedState() {
        let raw = (activeMode == .lan) ? lanTransport.currentUiState : wanTransport.currentUiState
        publishDecorated(base: raw)
    }

    private func publishDecorated(base: ConnectionUiState) {
        let decorated = Self.computeDecoratedState(
            base: base,
            mode: activeMode,
            lastNet: lastPhysicalNet,
            autoSwitchEnabled: preferences.autoNetworkSwitch,
            manualOverrideKey: manualOverrideNetworkKey,
            transientHint: transientHint,
            transientHintUntilMs: transientHintUntilMs,
            nowMs: nowMsProvider()
        )
        if uiState != decorated {
            uiState = decorated
        }
        nonisolatedStateMirror.updateState(decorated)
        stateStreamHub.broadcast(decorated)
    }

    private static func computeDecoratedState(
        base: ConnectionUiState,
        mode: ConnectionMode,
        lastNet: PhysicalNetworkSnapshot,
        autoSwitchEnabled: Bool,
        manualOverrideKey: String?,
        transientHint: String?,
        transientHintUntilMs: Int64,
        nowMs: Int64
    ) -> ConnectionUiState {
        var next = base
        next.connectionMode = mode
        next.physicalNetworkKind = lastNet.kind
        if lastNet.networkKey != "init" {
            next.networkTypeLabel = (mode == .lan)
                ? LANDirectTransport.formatLANNetworkLabel(lastNet.kind)
                : lastNet.displayLabel
        }
        next.autoNetworkSwitch = autoSwitchEnabled
        next.autoSwitchPausedOnCurrentNet = autoSwitchEnabled
            && manualOverrideKey != nil
            && manualOverrideKey == lastNet.networkKey
        if let hint = transientHint, nowMs < transientHintUntilMs {
            next.modeSwitchingHint = hint
        }
        return next
    }
}

/// Thread-safe mirror allowing `nonisolated` synchronous reads on `DualModeConnectionCoordinator`.
private final class FastCoordinatorMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var state: ConnectionUiState
    private var mode: ConnectionMode
    let wan: WANRelayTransport
    let lan: LANDirectTransport

    init(
        initialState: ConnectionUiState,
        initialMode: ConnectionMode,
        wan: WANRelayTransport,
        lan: LANDirectTransport
    ) {
        self.state = initialState
        self.mode = initialMode
        self.wan = wan
        self.lan = lan
    }

    var currentState: ConnectionUiState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    var currentMode: ConnectionMode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }

    func updateState(_ newState: ConnectionUiState) {
        lock.lock()
        state = newState
        lock.unlock()
    }

    func updateMode(_ newMode: ConnectionMode) {
        lock.lock()
        mode = newMode
        lock.unlock()
    }
}

/// Thread-safe task container so `nonisolated deinit` cancels active tasks cleanly under Xcode 16 / Swift 6 strict concurrency.
private final class CoordinatorTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [Task<Void, Never>] = []
    private var debounceTask: Task<Void, Never>?
    private var transitionTask: Task<Void, Never>?

    func addListener(_ task: Task<Void, Never>) {
        lock.lock()
        listeners.append(task)
        lock.unlock()
    }

    func setDebounce(_ task: Task<Void, Never>) {
        lock.lock()
        debounceTask?.cancel()
        debounceTask = task
        lock.unlock()
    }

    func cancelDebounce() {
        lock.lock()
        let prev = debounceTask
        debounceTask = nil
        lock.unlock()
        prev?.cancel()
    }

    func currentDebounce() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return debounceTask
    }

    func currentTransition() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return transitionTask
    }

    func setTransition(_ task: Task<Void, Never>) {
        lock.lock()
        transitionTask = task
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let allListeners = listeners
        listeners.removeAll()
        let deb = debounceTask
        debounceTask = nil
        let trans = transitionTask
        transitionTask = nil
        lock.unlock()

        for task in allListeners {
            task.cancel()
        }
        deb?.cancel()
        trans?.cancel()
    }
}
