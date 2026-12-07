import Foundation
import SwiftUI
import Combine
import ClawBridgeProtocol
import ClawBridgeSecurity
import ClawBridgeNet
import ClawBridgeCore
import ClawBridgePlatform
import ClawBridgeUI

#if canImport(UIKit) && os(iOS)
import UIKit
#endif

#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Approval Event Forwarding Adapter (MonitorStore -> ApprovalSecurityCoordinator)

@MainActor
final class ApprovalForwarderAdapter: ApprovalEventForwarding {
    weak var coordinator: ApprovalSecurityCoordinator?

    var pendingApprovals: [PendingApproval] {
        coordinator?.pendingApprovals ?? []
    }

    init(coordinator: ApprovalSecurityCoordinator) {
        self.coordinator = coordinator
    }

    func ingestApprovalListPayload(_ payload: ApprovalListPayload) {
        coordinator?.ingestApprovalListPayload(payload)
    }

    func ingestSingleApproval(_ rawItem: PendingApproval) {
        coordinator?.ingestSingleApproval(rawItem)
    }

    func ingestEventNotify(_ notify: EventNotifyPayload) {
        coordinator?.ingestEventNotify(notify)
    }

    func handleApprovalAck(_ ack: ApprovalAckPayload) {
        coordinator?.handleApprovalAck(ack)
    }
}

// MARK: - Background Sync & Low-Risk Notification Action Adapter (Modules B + C + D <-> Module F)

final class RuntimeBackgroundSyncAdapter: BackgroundSyncPerforming, LowRiskApprovalBackgroundResponding, @unchecked Sendable {
    private weak var container: ClawBridgeAppContainer?

    init(container: ClawBridgeAppContainer) {
        self.container = container
    }

    func flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: TimeInterval) async -> Bool {
        guard let coordinator = await MainActor.run(body: { self.container?.connectionCoordinator }) else {
            return true
        }
        return await coordinator.flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: timeoutSeconds)
    }

    func performTransientOfflineQueuePull(
        maxEvents: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> BackgroundPullSummary {
        let startMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard let (conn, monitor) = await MainActor.run(body: { () -> (DualModeConnectionCoordinator, MonitorStore)? in
            guard let c = self.container else { return nil }
            return (c.connectionCoordinator, c.monitorStore)
        }) else {
            return BackgroundPullSummary()
        }

        let framesStream = conn.incomingFrames
        let collector = FrameCollectorBox(maxEvents: max(1, min(200, maxEvents)))
        let listenTask = Task {
            let decoder = JSONDecoder()
            for await frame in framesStream {
                if Task.isCancelled { break }
                if frame.type == ProtocolMessageType.eventNotify.rawValue,
                   let notify = try? decoder.decode(EventNotifyPayload.self, from: frame.payloadData) {
                    collector.appendNotify(notify)
                } else if frame.type == ProtocolMessageType.approvalList.rawValue,
                          let list = try? decoder.decode(ApprovalListPayload.self, from: frame.payloadData) {
                    collector.setApprovals(list.approvals)
                } else if frame.type == ProtocolMessageType.quotaData.rawValue,
                          let quota = try? decoder.decode(QuotaDataPayload.self, from: frame.payloadData) {
                    collector.setQuota(quota)
                }
            }
        }
        defer { listenTask.cancel() }

        // Strictly read-only queries on background wake — NEVER replay non-idempotent mutations!
        _ = await conn.performShortBackgroundSync(
            trigger: .backgroundRefresh,
            budgetSeconds: timeoutSeconds
        ) {
            await MainActor.run {
                monitor.refreshApprovals()
                monitor.refreshQuota(force: false)
            }
        }

        let elapsed = max(0, Int64(Date().timeIntervalSince1970 * 1000) - startMs)
        return collector.snapshot(durationMs: elapsed)
    }

    func performForegroundInstantResume() async {
        guard let container = await MainActor.run(body: { self.container }) else { return }
        await MainActor.run {
            container.settingsStore.reloadFromUserDefaults()
        }
        await container.connectionCoordinator.performForegroundInstantResume()
        await MainActor.run {
            let st = container.connectionCoordinator.uiState
            if st.paired && st.desktopOnline {
                container.monitorStore.syncAllReadOnlyOnOnline()
            }
        }
    }

    func sendLowRiskApproval(approvalId: String, sessionId: String) async -> LowRiskBackgroundApproveResult {
        guard let conn = await MainActor.run(body: { self.container?.connectionCoordinator }) else {
            return .transportFailed(reason: "连接服务未初始化")
        }

        let ackBox = AckWaiterBox(targetApprovalId: approvalId)
        let framesStream = conn.incomingFrames
        let ackTask = Task {
            let decoder = JSONDecoder()
            for await frame in framesStream {
                if Task.isCancelled { break }
                if frame.type == ProtocolMessageType.approvalAck.rawValue,
                   let ack = try? decoder.decode(ApprovalAckPayload.self, from: frame.payloadData),
                   ack.approvalId == approvalId {
                    ackBox.record(ack)
                    break
                }
            }
        }
        defer { ackTask.cancel() }

        let alreadyReady = await MainActor.run {
            conn.uiState.socketStatus == .connected && conn.uiState.paired
        }

        if alreadyReady {
            let sent = await MainActor.run { () -> Bool in
                guard let sec = self.container?.approvalCoordinator else { return false }
                return sec.executeLowRiskQuickApproveFromBackground(approvalId: approvalId, sessionId: sessionId)
            }
            guard sent else {
                return .bridgeRequiresPinEscalation
            }
            return await ackBox.waitOutcome(maxWaitMs: 3_500)
        }

        let connected = await conn.performShortBackgroundSync(
            trigger: .backgroundRefresh,
            budgetSeconds: 7.0
        ) { [weak self] in
            let sent = await MainActor.run { () -> Bool in
                guard let sec = self?.container?.approvalCoordinator else { return false }
                return sec.executeLowRiskQuickApproveFromBackground(approvalId: approvalId, sessionId: sessionId)
            }
            if !sent {
                ackBox.markEscalationRequired()
            }
        }

        if ackBox.requiresEscalation {
            return .bridgeRequiresPinEscalation
        }
        guard connected else {
            return .transportFailed(reason: "后台短时重连超时，请点击通知进入 App 处理")
        }
        return await ackBox.waitOutcome(maxWaitMs: 2_500)
    }
}

private final class FrameCollectorBox: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEvents: Int
    private var notifies: [EventNotifyPayload] = []
    private var approvals: [PendingApproval]?
    private var quota: QuotaDataPayload?

    init(maxEvents: Int) {
        self.maxEvents = maxEvents
    }

    func appendNotify(_ item: EventNotifyPayload) {
        lock.lock()
        if notifies.count < maxEvents {
            notifies.append(item)
        }
        lock.unlock()
    }

    func setApprovals(_ items: [PendingApproval]) {
        lock.lock()
        approvals = items
        lock.unlock()
    }

    func setQuota(_ q: QuotaDataPayload) {
        lock.lock()
        quota = q
        lock.unlock()
    }

    func snapshot(durationMs: Int64) -> BackgroundPullSummary {
        lock.lock()
        defer { lock.unlock() }
        return BackgroundPullSummary(
            flushedNotifyEvents: notifies,
            refreshedApprovals: approvals,
            refreshedQuota: quota,
            durationMs: durationMs
        )
    }
}

private final class AckWaiterBox: @unchecked Sendable {
    private let lock = NSLock()
    private let targetApprovalId: String
    private var ack: ApprovalAckPayload?
    private var escalation = false

    init(targetApprovalId: String) {
        self.targetApprovalId = targetApprovalId
    }

    var requiresEscalation: Bool {
        lock.lock()
        defer { lock.unlock() }
        return escalation
    }

    func markEscalationRequired() {
        lock.lock()
        escalation = true
        lock.unlock()
    }

    func record(_ payload: ApprovalAckPayload) {
        lock.lock()
        ack = payload
        lock.unlock()
    }

    func waitOutcome(maxWaitMs: Int) async -> LowRiskBackgroundApproveResult {
        let loops = max(1, maxWaitMs / 60)
        for _ in 0..<loops {
            let snap: (ApprovalAckPayload?, Bool) = {
                lock.lock()
                defer { lock.unlock() }
                return (ack, escalation)
            }()
            if snap.1 {
                return .bridgeRequiresPinEscalation
            }
            if let received = snap.0 {
                if received.ok {
                    return .approved
                }
                if received.code == "pin_required" {
                    return .bridgeRequiresPinEscalation
                }
                return .transportFailed(reason: received.message ?? "桌面桥未批准该操作")
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        // Frame was transmitted on an authenticated socket without immediate error; treat as delivered if no negative ack arrived
        return .approved
    }
}

private final class AppSideChannelTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func store(_ next: Task<Void, Never>) {
        lock.lock()
        let prev = task
        task = next
        lock.unlock()
        prev?.cancel()
    }

    func cancel() {
        lock.lock()
        let prev = task
        task = nil
        lock.unlock()
        prev?.cancel()
    }
}

// MARK: - Main Application Runtime Container

@MainActor
public final class ClawBridgeAppContainer: ObservableObject {
    public static let shared = ClawBridgeAppContainer()

    public let sharedContainer: AppGroupSharedContainer
    public let vault: KeychainVault
    public let logger: SanitizedLocalLogger
    public let pinManager: PinSecurityManager
    public let biometricService: BiometricAuthService
    public let connectionPreferences: ConnectionPreferencesStore
    public let connectionCoordinator: DualModeConnectionCoordinator
    public let settingsStore: AppSettingsStore
    public let approvalCoordinator: ApprovalSecurityCoordinator
    public let monitorStore: MonitorStore
    public let notificationCoordinator: NotificationActionCoordinator
    public let bgTaskCoordinator: BGTaskCoordinator
    public let permissionDiagnostics: IOSPermissionDiagnostics
    public let uiViewModel: ClawBridgeUIViewModel
    public let runtimeBinder: ClawBridgeRuntimeBinder

    private let approvalForwarder: ApprovalForwarderAdapter
    private var syncAdapter: RuntimeBackgroundSyncAdapter?
    private let sideChannelTaskBag = AppSideChannelTaskBag()
    private var cancellables = Set<AnyCancellable>()
    #if canImport(UIKit) && os(iOS)
    private var sceneBackgroundDrainTicket: UIBackgroundTaskIdentifier = .invalid
    #endif

    public init() {
        let groupContainer = AppGroupSharedContainer.shared
        self.sharedContainer = groupContainer

        let keychainVault = KeychainVault()
        self.vault = keychainVault

        let sanitizedLogger = SanitizedLocalLogger(secretProvider: { [keychainVault] in
            keychainVault.activeRedactionSecrets()
        })
        self.logger = sanitizedLogger

        let pinMgr = PinSecurityManager(vault: keychainVault)
        self.pinManager = pinMgr

        let bioSvc = BiometricAuthService(pinManager: pinMgr)
        self.biometricService = bioSvc

        let connPrefs = ConnectionPreferencesStore()
        self.connectionPreferences = connPrefs

        let connCoord = DualModeConnectionCoordinator(
            preferences: connPrefs,
            vault: keychainVault,
            logger: sanitizedLogger
        )
        self.connectionCoordinator = connCoord

        let appSettings = AppSettingsStore()
        self.settingsStore = appSettings

        let securityDir = groupContainer.containerURL.appendingPathComponent("ClawBridgeSecurity", isDirectory: true)
        let resolvedRing = BoundedIdempotencyStore.resolvedApprovalsStore(in: securityDir)
        let seenNotifyRing = BoundedIdempotencyStore.seenNotificationsStore(in: securityDir)

        let jsonEncoder = JSONEncoder()
        let approvalCoord = ApprovalSecurityCoordinator(
            pinManager: pinMgr,
            biometricService: bioSvc,
            resolvedStore: resolvedRing,
            seenNotifyStore: seenNotifyRing,
            logger: sanitizedLogger
        ) { [weak connCoord] payload in
            guard let connCoord,
                  let data = try? jsonEncoder.encode(payload),
                  let jsonStr = String(data: data, encoding: .utf8) else {
                return false
            }
            return connCoord.sendRawEnvelope(
                type: ProtocolMessageType.approvalRespond.rawValue,
                payloadJSON: jsonStr,
                reqId: UUID().uuidString.lowercased(),
                policy: .nonReplayableMutation(semanticKey: "approval:\(payload.approvalId)")
            )
        }
        self.approvalCoordinator = approvalCoord

        let forwarder = ApprovalForwarderAdapter(coordinator: approvalCoord)
        self.approvalForwarder = forwarder

        let store = MonitorStore(
            transport: connCoord,
            settingsStore: appSettings,
            approvalSink: forwarder,
            sharedContainerURL: groupContainer.containerURL
        )
        self.monitorStore = store

        let notifCoord = NotificationActionCoordinator(sharedContainer: groupContainer)
        self.notificationCoordinator = notifCoord

        let bgCoord = BGTaskCoordinator(
            sharedContainer: groupContainer,
            notificationCoordinator: notifCoord
        )
        self.bgTaskCoordinator = bgCoord

        let permDiag = IOSPermissionDiagnostics(sharedContainer: groupContainer)
        self.permissionDiagnostics = permDiag

        let vm = ClawBridgeUIViewModel()
        self.uiViewModel = vm

        self.runtimeBinder = ClawBridgeRuntimeBinder(
            uiViewModel: vm,
            connectionCoordinator: connCoord,
            monitorStore: store,
            settingsStore: appSettings,
            vault: keychainVault,
            pinManager: pinMgr,
            biometricService: bioSvc,
            approvalCoordinator: approvalCoord,
            logger: sanitizedLogger,
            permissionDiagnostics: permDiag,
            sharedContainer: groupContainer
        )

        let adapter = RuntimeBackgroundSyncAdapter(container: self)
        self.syncAdapter = adapter

        bgCoord.registerSystemTasks()
        bgCoord.bindRuntimeSyncPerformer(adapter)
        bgCoord.bindShareQueueConsumer { [weak self] batches in
            await MainActor.run {
                self?.consumeStagedShareBatches(batches)
            }
        }

        notifCoord.registerCategories()
        Task {
            await notifCoord.bindLowRiskResponder(adapter)
            await notifCoord.bindDeepLinkDispatcher { [weak self] route in
                await MainActor.run {
                    self?.handleDeepLinkRoute(route)
                }
            }
        }

        wireInboundNotificationsAndSessionWatchers()
        groupContainer.syncHasPinSummary(pinMgr.hasPin)
    }

    deinit {
        sideChannelTaskBag.cancel()
    }

    public func startIfNeeded() {
        connectionCoordinator.start()
        Task { [weak self] in
            guard let self else { return }
            await self.permissionDiagnostics.refresh(hasPinConfigured: self.pinManager.hasPin)
            let pendingShares = await self.sharedContainer.stagingQueue.dequeueAllPending()
            if !pendingShares.isEmpty {
                self.consumeStagedShareBatches(pendingShares)
            }
        }
    }

    // MARK: - ScenePhase Foreground / Background Lifecycle (`beginBackgroundTask` + `<100ms` Resume)

    #if canImport(UIKit) && os(iOS)
    private func endSceneBackgroundDrainTicket() {
        guard sceneBackgroundDrainTicket != .invalid else { return }
        let ticket = sceneBackgroundDrainTicket
        sceneBackgroundDrainTicket = .invalid
        UIApplication.shared.endBackgroundTask(ticket)
    }
    #endif

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            #if canImport(UIKit) && os(iOS)
            endSceneBackgroundDrainTicket()
            #endif
            settingsStore.reloadFromUserDefaults()
            runtimeBinder.syncAppSettingsSnapshot()
            connectionCoordinator.onScenePhaseChanged(.active)
            Task { [weak self] in
                guard let self else { return }
                await self.bgTaskCoordinator.handleSceneDidBecomeActive()
                await self.permissionDiagnostics.refresh(hasPinConfigured: self.pinManager.hasPin)
            }

        case .inactive:
            // Preserve active socket during Face ID / Touch ID system sheet & Notification Center pull-down
            connectionCoordinator.onScenePhaseChanged(.inactive)

        case .background:
            // Request ~25-30s `UIApplication.shared.beginBackgroundTask` window to drain in-flight chunks/acks,
            // then suspend socket cleanly and schedule `BGAppRefreshTask` + `BGProcessingTask`
            #if canImport(UIKit) && os(iOS)
            endSceneBackgroundDrainTicket()
            sceneBackgroundDrainTicket = UIApplication.shared.beginBackgroundTask(withName: "ClawBridgeSceneBackgroundDrain") { [weak self] in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.endSceneBackgroundDrainTicket()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.endSceneBackgroundDrainTicket()
                    }
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.endSceneBackgroundDrainTicket() }
                self.connectionCoordinator.onScenePhaseChanged(.background)
                _ = await self.bgTaskCoordinator.handleSceneDidEnterBackground()
            }
            #else
            connectionCoordinator.onScenePhaseChanged(.background)
            Task { [weak self] in
                _ = await self?.bgTaskCoordinator.handleSceneDidEnterBackground()
            }
            #endif

        @unknown default:
            break
        }
    }

    // MARK: - DeepLink Routing (`clawbridge://session`, `clawbridge://approvals`, `clawbridge://approval`, `clawbridge://share-enqueue`)

    public func handleOpenURL(_ url: URL) {
        guard let route = DeepLinkRoute.parse(url) else { return }
        handleDeepLinkRoute(route)
    }

    public func handleDeepLinkRoute(_ route: DeepLinkRoute) {
        switch route {
        case let .openSession(sessionId, source):
            uiViewModel.selectedTab = 1
            monitorStore.openSessionById(sessionId, source: source)

        case .openApprovalsDashboard:
            monitorStore.closeActiveSession()
            uiViewModel.selectedTab = 0
            monitorStore.refreshApprovals()

        case let .approvalPrompt(approvalId, sessionId, source, riskLevel, requestedAction):
            let actionRaw = (requestedAction == .reject) ? "reject" : "approve"
            approvalCoordinator.handleNotificationDeepLink(
                approvalId: approvalId,
                riskLevelRaw: riskLevel.rawValue,
                requestedAction: actionRaw,
                sessionId: sessionId,
                source: source
            )

        case let .consumeShareQueue(batchId, targetSessionId, targetSource):
            Task { [weak self] in
                guard let self else { return }
                let batches: [StagedShareBatch]
                if let batchId, !batchId.isEmpty,
                   let single = await self.sharedContainer.stagingQueue.dequeueBatch(batchId: batchId) {
                    batches = [single]
                } else {
                    batches = await self.sharedContainer.stagingQueue.dequeueAllPending()
                }
                await MainActor.run {
                    self.consumeStagedShareBatches(
                        batches,
                        overrideSessionId: targetSessionId,
                        overrideSource: targetSource
                    )
                }
            }

        case let .quickCommandGate(sessionId, source, commandKey):
            uiViewModel.selectedTab = 1
            monitorStore.openSessionById(sessionId, source: source)
            let summary = "Siri / 快捷指令请求执行：\(commandKey.displayLabel)"
            approvalCoordinator.gateOutgoingSend(
                requirePinForSend: true,
                summary: summary
            ) { [weak self] in
                self?.monitorStore.sendQuickCommand(
                    sessionId: sessionId,
                    source: source,
                    commandKey: commandKey
                )
            }

        case .openSettings:
            monitorStore.closeActiveSession()
            uiViewModel.selectedTab = 2
        }
    }

    // MARK: - ShareExtension Queue Consumer (`<= 64 MB`, 256 KB Chunked Upload)

    private func consumeStagedShareBatches(
        _ batches: [StagedShareBatch],
        overrideSessionId: String? = nil,
        overrideSource: String? = nil
    ) {
        guard !batches.isEmpty else { return }
        for batch in batches {
            let sid = (overrideSessionId?.isEmpty == false ? overrideSessionId! : batch.targetSessionId)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let src = (overrideSource?.isEmpty == false ? overrideSource! : batch.targetSource)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSid = sid.isEmpty ? (monitorStore.sessions.first?.id ?? "") : sid
            let resolvedSrc = src.isEmpty ? (monitorStore.sessions.first?.source ?? EngineSource.antigravity.rawValue) : src
            guard !resolvedSid.isEmpty else { continue }

            uiViewModel.selectedTab = 1
            monitorStore.openSessionById(resolvedSid, source: resolvedSrc)

            let mustGate = batch.deliverToChat && settingsStore.settings.requirePinForSend
            let gateSummary = "分享投递 \(batch.attachments.count) 个附件至桌面会话"

            approvalCoordinator.gateOutgoingSend(
                requirePinForSend: mustGate,
                summary: gateSummary
            ) { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for (idx, item) in batch.attachments.enumerated() {
                        let fileURL = await self.sharedContainer.stagingQueue.resolveStagedFileURL(for: item)
                        let staged = StagedAttachmentUi(
                            fileURL: fileURL,
                            fileName: item.fileName,
                            mimeType: item.mimeType,
                            sizeBytes: item.sizeBytes,
                            isImage: item.isImage
                        )
                        let promptForThisItem = (idx == 0) ? batch.promptText : ""
                        let monitorStore = self.monitorStore
                        await monitorStore.uploadAttachmentToDesktop(
                            sessionId: resolvedSid,
                            source: resolvedSrc,
                            attachment: staged,
                            deliverToChat: batch.deliverToChat,
                            promptText: promptForThisItem
                        )
                    }
                }
            }
        }
    }

    // MARK: - Inbound Notification & Desktop-Offline Side Channel

    private func wireInboundNotificationsAndSessionWatchers() {
        let framesStream = connectionCoordinator.incomingFrames
        let notifCoord = notificationCoordinator
        let approvalCoord = approvalCoordinator

        let task = Task { @MainActor in
            let decoder = JSONDecoder()
            for await frame in framesStream {
                if Task.isCancelled { break }
                if frame.type == ProtocolMessageType.eventNotify.rawValue,
                   let notify = try? decoder.decode(EventNotifyPayload.self, from: frame.payloadData) {
                    Task {
                        _ = await notifCoord.processIncomingEventNotify(notify)
                    }
                } else if frame.type == ProtocolMessageType.desktopOffline.rawValue {
                    let offline = (try? decoder.decode(DesktopOfflinePayload.self, from: frame.payloadData))
                        ?? DesktopOfflinePayload(requestType: "", message: "桌面桥当前不在线")
                    approvalCoord.handleDesktopOffline(offline)
                }
            }
        }
        sideChannelTaskBag.store(task)

        monitorStore.$sessions
            .sink { [notifCoord] list in
                Task {
                    await notifCoord.observeSessionListTransitions(list)
                }
            }
            .store(in: &cancellables)

        monitorStore.$activeDetail
            .compactMap { $0 }
            .sink { [notifCoord] detail in
                Task {
                    await notifCoord.observeActiveSessionDetail(
                        session: detail.session,
                        messages: detail.messages,
                        isLoadingOrCached: detail.loading || detail.fromCache
                    )
                }
            }
            .store(in: &cancellables)
    }
}

// MARK: - UIKit Application & Notification Center Delegate (iOS)

#if canImport(UIKit) && os(iOS)
final class ClawBridgeAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        ClawBridgeAppContainer.shared.notificationCoordinator.registerCategories()
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let bgCoord = ClawBridgeAppContainer.shared.bgTaskCoordinator
        Task {
            let outcome = await bgCoord.handleRemoteNotification(userInfo: userInfo)
            completionHandler(outcome.uiBackgroundFetchResult)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let notifId = response.notification.request.identifier
        let actionId = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let coord = ClawBridgeAppContainer.shared.notificationCoordinator

        Task {
            _ = await coord.handleNotificationResponse(
                notificationIdentifier: notifId,
                actionIdentifier: actionId,
                userInfo: userInfo
            )
            completionHandler()
        }
    }
}
#endif

// MARK: - SwiftUI `@main` Entry Point

@main
public struct ClawBridgeApp: App {
    #if canImport(UIKit) && os(iOS)
    @UIApplicationDelegateAdaptor(ClawBridgeAppDelegate.self) private var appDelegate
    #endif

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var container = ClawBridgeAppContainer.shared
    @State private var blockedPackageShareURL: URL? = nil

    public init() {}

    public var body: some Scene {
        WindowGroup {
            ClawBridgeRootView(viewModel: container.uiViewModel)
                .onAppear {
                    container.startIfNeeded()
                }
                .onOpenURL { url in
                    container.handleOpenURL(url)
                }
                .onChange(of: scenePhase) { newPhase in
                    container.handleScenePhaseChange(newPhase)
                }
                .modifier(ArtifactExportPresentationModifier(
                    viewModel: container.uiViewModel,
                    blockedPackageShareURL: $blockedPackageShareURL
                ))
        }
    }
}

// MARK: - QuickLook / System ShareSheet / Explicit `.apk` & `.ipa` Restriction Presenter (Spec 5.2 P5)

private struct ExportSheetItem: Identifiable {
    enum Mode {
        case quickLook
        case shareSheet
    }

    let id = UUID()
    let url: URL
    let mode: Mode
}

private struct ArtifactExportPresentationModifier: ViewModifier {
    @ObservedObject var viewModel: ClawBridgeUIViewModel
    @Binding var blockedPackageShareURL: URL?

    @State private var activeSheet: ExportSheetItem? = nil
    @State private var blockedAlertMessage: String = ""
    @State private var showBlockedAlert: Bool = false
    @State private var pendingBlockedURL: URL? = nil

    func body(content: Content) -> some View {
        content
            .onReceive(viewModel.$activeFileExportModal) { modal in
                guard let modal else { return }
                if modal.isBlockedExecutable {
                    pendingBlockedURL = modal.url
                    blockedAlertMessage = modal.message
                    showBlockedAlert = true
                } else if modal.message == "share_sheet" {
                    activeSheet = ExportSheetItem(url: modal.url, mode: .shareSheet)
                } else {
                    activeSheet = ExportSheetItem(url: modal.url, mode: .quickLook)
                }
                viewModel.activeFileExportModal = nil
            }
            .alert("iOS 系统安装限制说明", isPresented: $showBlockedAlert) {
                Button("存储到「文件」或 AirDrop 导出") {
                    if let url = pendingBlockedURL {
                        activeSheet = ExportSheetItem(url: url, mode: .shareSheet)
                    }
                    pendingBlockedURL = nil
                }
                Button("知道了", role: .cancel) {
                    pendingBlockedURL = nil
                }
            } message: {
                Text(blockedAlertMessage)
            }
            .sheet(item: $activeSheet) { item in
                #if canImport(UIKit) && canImport(QuickLook) && os(iOS)
                switch item.mode {
                case .quickLook:
                    QuickLookPreviewSheet(fileURL: item.url)
                case .shareSheet:
                    ActivityShareSheet(activityItems: [item.url])
                }
                #else
                VStack(spacing: 12) {
                    Image(systemName: "doc.fill")
                        .font(.largeTitle)
                    Text(item.url.lastPathComponent)
                        .font(.headline)
                    Text(item.url.path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(24)
                #endif
            }
    }
}
