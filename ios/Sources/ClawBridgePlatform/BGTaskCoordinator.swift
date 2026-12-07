import Foundation
import ClawBridgeProtocol

#if canImport(BackgroundTasks) && os(iOS)
import BackgroundTasks
#endif

#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// MARK: - Background Sync & Drain Contracts (P1 & P2)

public struct BackgroundPullSummary: Codable, Sendable, Equatable {
    public let flushedNotifyEvents: [EventNotifyPayload]
    public let refreshedApprovals: [PendingApproval]?
    public let refreshedQuota: QuotaDataPayload?
    public let durationMs: Int64

    public init(
        flushedNotifyEvents: [EventNotifyPayload] = [],
        refreshedApprovals: [PendingApproval]? = nil,
        refreshedQuota: QuotaDataPayload? = nil,
        durationMs: Int64 = 0
    ) {
        self.flushedNotifyEvents = flushedNotifyEvents
        self.refreshedApprovals = refreshedApprovals
        self.refreshedQuota = refreshedQuota
        self.durationMs = durationMs
    }
}

public enum RemoteNotificationFetchOutcome: String, Sendable, Equatable {
    case newData
    case noData
    case failed

    #if canImport(UIKit) && os(iOS)
    public var uiBackgroundFetchResult: UIBackgroundFetchResult {
        switch self {
        case .newData: return .newData
        case .noData: return .noData
        case .failed: return .failed
        }
    }
    #endif
}

/// Strictly read-only sync & graceful in-flight drain contract injected by the Main App (`ClawBridgeNet` + `ClawBridgeCore`).
/// Iron Rule (Alignment Spec 3.4 #7): Reconnect / background wake MUST NEVER replay non-idempotent write frames
/// (`approval.respond`, `chat.send`, `quick.command`, `project.create`, `upload.complete`).
public protocol BackgroundSyncPerforming: Sendable {
    /// Finishes already-transmitting frames within the ~25s `beginBackgroundTask` window and cleanly suspends the socket.
    func flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: TimeInterval) async -> Bool

    /// Connects briefly in background to drain Relay's FIFO `offlineQueue` (up to 200 `event.notify` frames)
    /// and optionally fetches read-only `approval.list.get` + `quota.get` snapshots.
    func performTransientOfflineQueuePull(
        maxEvents: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> BackgroundPullSummary

    /// Triggered immediately (<100ms) on `ScenePhase == .active` / `willEnterForegroundNotification`:
    /// probes half-open sockets, reconnects if needed, and issues ONLY read-only sync frames:
    /// `ping`, `client.mode`, `quota.get`, `session.list.get`, `model.list.get`, `approval.list.get`,
    /// `projects.config.get`, `symbol.manifest.get`, plus active `session.open` & `metrics.get`.
    func performForegroundInstantResume() async
}

// MARK: - Testable Scheduled BGTask Controller Protocol (`expirationHandler` Watchdog Safety)

public protocol BGScheduledTaskControlling: AnyObject {
    var expirationHandler: (() -> Void)? { get set }
    func setTaskCompleted(success: Bool)
}

#if canImport(BackgroundTasks) && os(iOS)
private final class SystemBGTaskAdapter: BGScheduledTaskControlling {
    private let underlyingTask: BGTask

    init(_ task: BGTask) {
        self.underlyingTask = task
    }

    var expirationHandler: (() -> Void)? {
        get { underlyingTask.expirationHandler }
        set { underlyingTask.expirationHandler = newValue }
    }

    func setTaskCompleted(success: Bool) {
        underlyingTask.setTaskCompleted(success: success)
    }
}
#endif

// MARK: - Testable & Extension-Safe System Background Task & Scheduler Abstractions

public protocol SystemBackgroundExecutionGranting: Sendable {
    func beginTask(name: String, expirationHandler: @escaping @Sendable () -> Void) -> Int
    func endTask(identifier: Int)
}

/// Extension-safe no-op execution granter for contexts compiled with `APPLICATION_EXTENSION_API_ONLY = YES`.
public struct NoOpBackgroundExecutionGranter: SystemBackgroundExecutionGranting {
    public init() {}

    public func beginTask(name: String, expirationHandler: @escaping @Sendable () -> Void) -> Int {
        1
    }

    public func endTask(identifier: Int) {}
}

@available(iOSApplicationExtension, unavailable)
public struct DefaultSystemBackgroundExecutionGranter: SystemBackgroundExecutionGranting {
    public init() {}

    public func beginTask(name: String, expirationHandler: @escaping @Sendable () -> Void) -> Int {
        #if canImport(UIKit) && os(iOS)
        let id: UIBackgroundTaskIdentifier
        if Thread.isMainThread {
            id = MainActor.assumeIsolated {
                UIApplication.shared.beginBackgroundTask(withName: name) {
                    expirationHandler()
                }
            }
        } else {
            id = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    UIApplication.shared.beginBackgroundTask(withName: name) {
                        expirationHandler()
                    }
                }
            }
        }
        return id.rawValue
        #else
        return 1
        #endif
    }

    public func endTask(identifier: Int) {
        #if canImport(UIKit) && os(iOS)
        let bgId = UIBackgroundTaskIdentifier(rawValue: identifier)
        guard bgId != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(bgId)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    UIApplication.shared.endBackgroundTask(bgId)
                }
            }
        }
        #endif
    }
}

public protocol SystemBGTaskSchedulerBridging: Sendable {
    func registerTasks(
        onRefresh: @escaping @Sendable (BGScheduledTaskControlling) -> Void,
        onProcessingSync: @escaping @Sendable (BGScheduledTaskControlling) -> Void
    ) -> Bool
    func submitRefreshRequest(identifier: String, earliestBeginDate: Date)
    func submitProcessingSyncRequest(identifier: String, earliestBeginDate: Date)
}

public struct NoOpBGTaskSchedulerBridge: SystemBGTaskSchedulerBridging {
    public init() {}

    public func registerTasks(
        onRefresh: @escaping @Sendable (BGScheduledTaskControlling) -> Void,
        onProcessingSync: @escaping @Sendable (BGScheduledTaskControlling) -> Void
    ) -> Bool {
        true
    }

    public func submitRefreshRequest(identifier: String, earliestBeginDate: Date) {}

    public func submitProcessingSyncRequest(identifier: String, earliestBeginDate: Date) {}
}

@available(iOSApplicationExtension, unavailable)
public struct MainAppBGTaskSchedulerBridge: SystemBGTaskSchedulerBridging {
    public init() {}

    public func registerTasks(
        onRefresh: @escaping @Sendable (BGScheduledTaskControlling) -> Void,
        onProcessingSync: @escaping @Sendable (BGScheduledTaskControlling) -> Void
    ) -> Bool {
        #if canImport(BackgroundTasks) && os(iOS)
        let refreshRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BGTaskCoordinator.refreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            onRefresh(SystemBGTaskAdapter(refreshTask))
        }

        let syncRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BGTaskCoordinator.syncTaskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            onProcessingSync(SystemBGTaskAdapter(processingTask))
        }

        return refreshRegistered && syncRegistered
        #else
        return true
        #endif
    }

    public func submitRefreshRequest(identifier: String, earliestBeginDate: Date) {
        #if canImport(BackgroundTasks) && os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliestBeginDate
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    public func submitProcessingSyncRequest(identifier: String, earliestBeginDate: Date) {
        #if canImport(BackgroundTasks) && os(iOS)
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = earliestBeginDate
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}

// MARK: - BGTaskCoordinator (Replaces Android RelayForegroundService + KeepalivePulseReceiver + BootReceiver)

public final class BGTaskCoordinator: @unchecked Sendable {
    public static let refreshTaskIdentifier = AppGroupConstants.refreshTaskIdentifier
    public static let syncTaskIdentifier = AppGroupConstants.syncTaskIdentifier
    public static let maxRelayOfflineQueueBatch = 200
    public static let gracefulDrainTimeoutSeconds: TimeInterval = 25.0
    public static let appRefreshPullTimeoutSeconds: TimeInterval = 22.0
    public static let processingPullTimeoutSeconds: TimeInterval = 45.0

    /// Exact `Info.plist -> BGTaskSchedulerPermittedIdentifiers` array required by iOS.
    public static let permittedTaskIdentifiers: [String] = [
        refreshTaskIdentifier,
        syncTaskIdentifier,
    ]

    /// App Store Guideline 2.5.4 compliant background modes (strictly NO `audio`, `location`, or `voip` keepalive abuse).
    public static let compliantBackgroundModes: [String] = [
        "fetch",
        "processing",
        "remote-notification",
    ]

    /// Read-only frame whitelist allowed during automatic background/foreground recovery (Spec 3.4 #7).
    public static let allowedAutoRecoveryFrameTypes: Set<ProtocolMessageType> = [
        .ping,
        .clientMode,
        .quotaGet,
        .sessionListGet,
        .modelListGet,
        .approvalListGet,
        .projectsConfigGet,
        .sessionOpen,
        .metricsGet,
        .symbolManifestGet,
    ]

    /// Non-idempotent write frames strictly forbidden from automatic replay on reconnect/resume.
    public static let forbiddenAutoReplayWriteTypes: Set<ProtocolMessageType> = [
        .approvalRespond,
        .chatSend,
        .quickCommand,
        .projectCreate,
        .uploadComplete,
    ]

    private let sharedContainer: AppGroupSharedContainer
    private let notificationCoordinator: NotificationActionCoordinator
    private let executionGranter: SystemBackgroundExecutionGranting
    private let schedulerBridge: SystemBGTaskSchedulerBridging
    private let lock = NSLock()

    private var syncPerformer: BackgroundSyncPerforming?
    private var shareBatchConsumer: (@Sendable ([StagedShareBatch]) async -> Void)?
    private var activeBackgroundDrainTaskId: Int?
    private var activeDrainSwiftTask: Task<Bool, Never>?
    private var isRegisteredWithSystemScheduler = false
    private(set) public var scheduledRefreshCount: Int = 0
    private(set) public var scheduledProcessingCount: Int = 0
    private(set) public var lastForegroundResumeAtMs: Int64 = 0

    /// Extension-safe & unit-testable designated initializer.
    public init(
        sharedContainer: AppGroupSharedContainer,
        notificationCoordinator: NotificationActionCoordinator,
        syncPerformer: BackgroundSyncPerforming? = nil,
        executionGranter: SystemBackgroundExecutionGranting,
        schedulerBridge: SystemBGTaskSchedulerBridging = NoOpBGTaskSchedulerBridge()
    ) {
        self.sharedContainer = sharedContainer
        self.notificationCoordinator = notificationCoordinator
        self.syncPerformer = syncPerformer
        self.executionGranter = executionGranter
        self.schedulerBridge = schedulerBridge
    }

    /// Main-App convenience initializer wiring real `UIApplication.shared` & `BGTaskScheduler.shared` bridges.
    @available(iOSApplicationExtension, unavailable)
    public convenience init(
        sharedContainer: AppGroupSharedContainer = .shared,
        notificationCoordinator: NotificationActionCoordinator,
        syncPerformer: BackgroundSyncPerforming? = nil
    ) {
        self.init(
            sharedContainer: sharedContainer,
            notificationCoordinator: notificationCoordinator,
            syncPerformer: syncPerformer,
            executionGranter: DefaultSystemBackgroundExecutionGranter(),
            schedulerBridge: MainAppBGTaskSchedulerBridge()
        )
    }

    public func bindRuntimeSyncPerformer(_ performer: BackgroundSyncPerforming) {
        lock.lock()
        self.syncPerformer = performer
        lock.unlock()
    }

    public func bindShareQueueConsumer(_ consumer: @escaping @Sendable ([StagedShareBatch]) async -> Void) {
        lock.lock()
        self.shareBatchConsumer = consumer
        lock.unlock()
    }

    public static func isFrameAllowedOnAutoRecovery(_ type: ProtocolMessageType) -> Bool {
        if forbiddenAutoReplayWriteTypes.contains(type) {
            return false
        }
        return allowedAutoRecoveryFrameTypes.contains(type)
    }

    // MARK: 1. System BGTaskScheduler Registration & Scheduling

    @discardableResult
    public func registerSystemTasks() -> Bool {
        lock.lock()
        if isRegisteredWithSystemScheduler {
            lock.unlock()
            return true
        }
        isRegisteredWithSystemScheduler = true
        lock.unlock()

        return schedulerBridge.registerTasks(
            onRefresh: { [weak self] controller in
                _ = self?.runScheduledTask(controller, isProcessingTask: false)
            },
            onProcessingSync: { [weak self] controller in
                _ = self?.runScheduledTask(controller, isProcessingTask: true)
            }
        )
    }

    public func scheduleNextRefresh(earliestDelaySeconds: TimeInterval = 15 * 60) {
        lock.lock()
        scheduledRefreshCount += 1
        lock.unlock()

        let earliest = Date(timeIntervalSinceNow: max(60, earliestDelaySeconds))
        schedulerBridge.submitRefreshRequest(identifier: Self.refreshTaskIdentifier, earliestBeginDate: earliest)
    }

    public func scheduleNextProcessingSync(earliestDelaySeconds: TimeInterval = 30 * 60) {
        lock.lock()
        scheduledProcessingCount += 1
        lock.unlock()

        let earliest = Date(timeIntervalSinceNow: max(300, earliestDelaySeconds))
        schedulerBridge.submitProcessingSyncRequest(identifier: Self.syncTaskIdentifier, earliestBeginDate: earliest)
    }

    // MARK: 2. Enter Background Graceful Drain (~25-30s Window)

    /// Invoked when `ScenePhase` transitions to `.background`.
    /// Requests `UIApplication.beginBackgroundTask` so in-flight `upload.chunk` / `approval.respond` frames finish cleanly,
    /// schedules `BGAppRefreshTask` + `BGProcessingTask`, and guarantees `endBackgroundTask` is called exactly once.
    @discardableResult
    public func handleSceneDidEnterBackground() async -> Bool {
        scheduleNextRefresh()
        scheduleNextProcessingSync()

        let performer: BackgroundSyncPerforming? = {
            lock.lock()
            defer { lock.unlock() }
            return syncPerformer
        }()

        guard let performer else { return true }

        let drainBox = OnceTaskEnder(granter: executionGranter)
        let workTask = Task<Bool, Never> {
            await performer.flushInFlightSafeOperationsBeforeSuspend(
                timeoutSeconds: Self.gracefulDrainTimeoutSeconds
            )
        }

        let grantId = executionGranter.beginTask(name: "ClawBridgePendingFlush") {
            workTask.cancel()
            drainBox.endIfNeeded()
        }
        drainBox.assign(identifier: grantId)

        lock.lock()
        activeBackgroundDrainTaskId = grantId
        activeDrainSwiftTask = workTask
        lock.unlock()

        let completedCleanly = await workTask.value
        drainBox.endIfNeeded()

        lock.lock()
        if activeBackgroundDrainTaskId == grantId {
            activeBackgroundDrainTaskId = nil
            activeDrainSwiftTask = nil
        }
        lock.unlock()

        return completedCleanly
    }

    // MARK: 3. Background Refresh / Offline Queue Drain Execution

    public func executeBackgroundPullCycle(isProcessingTask: Bool = false) async -> Bool {
        let performer: BackgroundSyncPerforming? = {
            lock.lock()
            defer { lock.unlock() }
            return syncPerformer
        }()

        guard let performer else { return false }
        let timeout = isProcessingTask ? Self.processingPullTimeoutSeconds : Self.appRefreshPullTimeoutSeconds

        do {
            let summary = try await performer.performTransientOfflineQueuePull(
                maxEvents: Self.maxRelayOfflineQueueBatch,
                timeoutSeconds: timeout
            )

            if let quota = summary.refreshedQuota {
                sharedContainer.saveQuotaSnapshot(quota)
            }
            if let approvals = summary.refreshedApprovals {
                var unresolved: [PendingApproval] = []
                for item in approvals {
                    let alreadyResolved = await sharedContainer.resolvedApprovalIds.contains(item.approvalId)
                    if !alreadyResolved {
                        unresolved.append(item)
                    }
                }
                sharedContainer.savePendingApprovalsSnapshot(unresolved)
            }

            // Deliver buffered offline notifications in strict FIFO arrival order (deduplicated by `seen_notify_ids`)
            for notifyPayload in summary.flushedNotifyEvents {
                _ = await notificationCoordinator.processIncomingEventNotify(notifyPayload)
            }

            return true
        } catch {
            return false
        }
    }

    /// Runs a `BGAppRefreshTask` or `BGProcessingTask` lifecycle with strict watchdog protection:
    /// - Re-schedules the next periodic task immediately;
    /// - Registers `expirationHandler` BEFORE awaiting network I/O so an immediate OS expiration
    ///   synchronously cancels `pullTask` and calls `setTaskCompleted(success: false)` at most once.
    @discardableResult
    public func runScheduledTask(
        _ controller: BGScheduledTaskControlling,
        isProcessingTask: Bool
    ) -> Task<Void, Never> {
        if isProcessingTask {
            scheduleNextProcessingSync()
        } else {
            scheduleNextRefresh()
        }

        let completionGate = OnceBGTaskCompletionGate(controller: controller)
        let pullTask = Task { [weak self] in
            guard let self, !Task.isCancelled else {
                completionGate.completeIfNeeded(success: false)
                return
            }
            let ok = await self.executeBackgroundPullCycle(isProcessingTask: isProcessingTask)
            if Task.isCancelled {
                completionGate.completeIfNeeded(success: false)
            } else {
                completionGate.completeIfNeeded(success: ok)
            }
        }

        controller.expirationHandler = {
            pullTask.cancel()
            completionGate.completeIfNeeded(success: false)
        }

        return pullTask
    }

    // MARK: 4. Foreground `<100ms` Instant Resume & ShareInbox Drain

    public func handleSceneDidBecomeActive() async {
        let (performer, consumer, pendingDrainTask, pendingDrainId): (
            BackgroundSyncPerforming?,
            (@Sendable ([StagedShareBatch]) async -> Void)?,
            Task<Bool, Never>?,
            Int?
        ) = {
            lock.lock()
            defer { lock.unlock() }
            lastForegroundResumeAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            let dt = activeDrainSwiftTask
            let did = activeBackgroundDrainTaskId
            activeDrainSwiftTask = nil
            activeBackgroundDrainTaskId = nil
            return (syncPerformer, shareBatchConsumer, dt, did)
        }()

        pendingDrainTask?.cancel()
        if let pendingDrainId {
            executionGranter.endTask(identifier: pendingDrainId)
        }

        if let performer {
            await performer.performForegroundInstantResume()
        }

        if let consumer {
            let pendingBatches = await sharedContainer.stagingQueue.dequeueAllPending()
            if !pendingBatches.isEmpty {
                await consumer(pendingBatches)
            }
        }
    }

    // MARK: 5. Optional Self-Hosted APNs Silent Push Hook (`didReceiveRemoteNotification`)

    public func handleRemoteNotification(userInfo: [AnyHashable: Any]) async -> RemoteNotificationFetchOutcome {
        // 1) If optional APNs gateway embedded an `event.notify` payload directly, process idempotently first
        if let directNotify = Self.extractDirectEventNotify(from: userInfo) {
            let posted = await notificationCoordinator.processIncomingEventNotify(directNotify)
            let pullOk = await executeBackgroundPullCycle(isProcessingTask: false)
            return (posted || pullOk) ? .newData : .noData
        }

        // 2) Standard silent push (`content-available: 1`): pull Relay's FIFO offlineQueue
        let ok = await executeBackgroundPullCycle(isProcessingTask: false)
        return ok ? .newData : .failed
    }

    internal static func extractDirectEventNotify(from userInfo: [AnyHashable: Any]) -> EventNotifyPayload? {
        if let payloadDict = userInfo["clawbridgeNotify"] as? [String: Any],
           JSONSerialization.isValidJSONObject(payloadDict),
           let data = try? JSONSerialization.data(withJSONObject: payloadDict),
           let decoded = try? JSONDecoder().decode(EventNotifyPayload.self, from: data)
        {
            return decoded
        }
        return nil
    }
}

public typealias BGTaskManager = BGTaskCoordinator

// MARK: - Internal Thread-Safe Background Task Ticket Ender

private final class OnceBGTaskCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private let controller: BGScheduledTaskControlling
    private var completed = false

    init(controller: BGScheduledTaskControlling) {
        self.controller = controller
    }

    func completeIfNeeded(success: Bool) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        lock.unlock()
        controller.setTaskCompleted(success: success)
    }
}

private final class OnceTaskEnder: @unchecked Sendable {
    private let lock = NSLock()
    private let granter: SystemBackgroundExecutionGranting
    private var identifier: Int?
    private var ended = false

    init(granter: SystemBackgroundExecutionGranting) {
        self.granter = granter
    }

    func assign(identifier: Int) {
        lock.lock()
        if ended {
            lock.unlock()
            granter.endTask(identifier: identifier)
            return
        }
        self.identifier = identifier
        lock.unlock()
    }

    func endIfNeeded() {
        lock.lock()
        guard !ended else {
            lock.unlock()
            return
        }
        ended = true
        let id = identifier
        identifier = nil
        lock.unlock()

        if let id {
            granter.endTask(identifier: id)
        }
    }
}
