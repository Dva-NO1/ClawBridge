import Foundation
import ClawBridgeProtocol
#if canImport(UIKit)
import UIKit
#endif

// MARK: - OutboundRequestLedger (500-Entry Ring-Buffer Idempotency & Zero-Mutation-Replay Guarantee)

/// Persists outbound side-effecting request metadata in an App Group ring buffer (cap 500) so:
/// 1. Duplicate `reqId` or duplicate `semanticKey` (e.g. `approval:<approvalId>`) submissions are intercepted BEFORE touching the wire.
/// 2. On force-quit / cold launch or mid-flight network drop, in-flight mutations transition to `.uncertainAfterCrash`
///    and are NEVER auto-replayed (preventing duplicate `approval.respond`, `chat.send`, `project.create`, or `upload.complete`).
/// 3. Incoming `approval.list` snapshots reconcile uncertain approvals against real bridge truth.
public final class OutboundRequestLedger: @unchecked Sendable {
    public static let defaultMaxEntries = 500
    public static let defaultUncertainTimeoutMs: Int64 = 120_000

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxEntries: Int
    private let uncertainTimeoutMs: Int64
    private var orderedReqIds: [String] = []
    private var entriesByReqId: [String: OutboundLedgerEntry] = [:]

    public init(
        fileURL: URL? = nil,
        maxEntries: Int = OutboundRequestLedger.defaultMaxEntries,
        uncertainTimeoutMs: Int64 = OutboundRequestLedger.defaultUncertainTimeoutMs,
        reconcileCrashOnInit: Bool = true,
        nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(16, maxEntries)
        self.uncertainTimeoutMs = max(5_000, uncertainTimeoutMs)
        loadFromDiskLocked()
        if reconcileCrashOnInit {
            var mutated = false
            for reqId in orderedReqIds {
                if var entry = entriesByReqId[reqId], entry.state == .inFlight {
                    entry.state = .uncertainAfterCrash
                    entry.updatedAtMs = nowMs
                    entriesByReqId[reqId] = entry
                    mutated = true
                } else if var entry = entriesByReqId[reqId],
                          entry.state == .uncertainAfterCrash,
                          (nowMs - entry.createdAtMs) >= self.uncertainTimeoutMs {
                    entry.state = .expiredOrTimedOut
                    entry.updatedAtMs = nowMs
                    entriesByReqId[reqId] = entry
                    mutated = true
                }
            }
            if mutated {
                persistToDiskLocked()
            }
        }
    }

    public static func defaultStorageURL() -> URL? {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ConnectionPreferencesStore.appGroupSuiteName) {
            return container.appendingPathComponent("outbound_request_ledger_v1.json")
        }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("clawbridge_outbound_request_ledger_v1.json")
    }

    /// Checks idempotency before sending on the wire.
    /// Returns `.success(())` if safe to transmit, or `.failure(reason)` if blocked as a duplicate.
    public func registerSendAttempt(
        reqId: String,
        type: String,
        policy: OutboundIdempotencyPolicy,
        nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()
    ) -> Result<Void, ProtocolMessageError> {
        guard case .nonReplayableMutation(let semanticKey) = policy else {
            return .success(())
        }

        lock.lock()
        defer { lock.unlock() }

        if let existing = entriesByReqId[reqId] {
            switch existing.state {
            case .inFlight, .acked, .uncertainAfterCrash:
                return .failure("duplicate_req_id:\(existing.state.rawValue)")
            case .failedDesktopOffline, .failedError, .expiredOrTimedOut:
                break
            }
        }

        if let key = semanticKey, !key.isEmpty {
            if let prior = orderedReqIds.reversed().compactMap({ entriesByReqId[$0] }).first(where: { $0.semanticKey == key }) {
                switch prior.state {
                case .inFlight:
                    return .failure("semantic_in_flight:\(key)")
                case .acked:
                    return .failure("semantic_already_acked:\(key)")
                case .uncertainAfterCrash:
                    return .failure("semantic_awaiting_reconcile:\(key)")
                case .failedDesktopOffline, .failedError, .expiredOrTimedOut:
                    break
                }
            }
        }

        let entry = OutboundLedgerEntry(
            reqId: reqId,
            type: type,
            semanticKey: semanticKey,
            state: .inFlight,
            createdAtMs: nowMs,
            updatedAtMs: nowMs
        )
        upsertLocked(entry)
        persistToDiskLocked()
        return .success(())
    }

    public func revertFailedImmediateSend(reqId: String, nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entriesByReqId[reqId], entry.state == .inFlight else { return }
        entry.state = .failedError
        entry.updatedAtMs = nowMs
        entriesByReqId[reqId] = entry
        persistToDiskLocked()
    }

    /// Updates ledger entries when acks or `desktop_offline` arrive from Relay/Bridge.
    public func reconcileInboundFrame(
        type: String,
        reqId: String,
        rawText: String,
        nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()
    ) {
        lock.lock()
        defer { lock.unlock() }

        var dirty = false

        if type == ProtocolMessageType.desktopOffline.rawValue {
            if var entry = entriesByReqId[reqId], entry.state == .inFlight {
                entry.state = .failedDesktopOffline
                entry.updatedAtMs = nowMs
                entriesByReqId[reqId] = entry
                dirty = true
            }
            if dirty { persistToDiskLocked() }
            return
        }

        let parsedDict: [String: Any]? = {
            guard let data = rawText.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return root["payload"] as? [String: Any]
        }()

        switch type {
        case ProtocolMessageType.approvalAck.rawValue:
            let ok = (parsedDict?["ok"] as? Bool) ?? false
            let approvalId = (parsedDict?["approvalId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetKey = approvalId.flatMap { $0.isEmpty ? nil : "approval:\($0)" }

            for id in orderedReqIds {
                guard var entry = entriesByReqId[id] else { continue }
                if id == reqId || (targetKey != nil && entry.semanticKey == targetKey) {
                    // Notice: ok == false (e.g. code == "pin_required") marks .failedError so PIN-verified retry is permitted!
                    entry.state = ok ? .acked : .failedError
                    entry.updatedAtMs = nowMs
                    entriesByReqId[id] = entry
                    dirty = true
                }
            }

        case ProtocolMessageType.approvalList.rawValue:
            if let approvals = parsedDict?["approvals"] as? [[String: Any]] {
                var activeUnexpiredKeys = Set<String>()
                var expiredServerKeys = Set<String>()
                for item in approvals {
                    guard let aid = item["approvalId"] as? String, !aid.isEmpty else { continue }
                    let key = "approval:\(aid)"
                    let expiresAt = WANRelayTransport.jsonInt64(item["expiresAt"])
                    if let expiresAt, nowMs >= expiresAt {
                        expiredServerKeys.insert(key)
                    } else {
                        activeUnexpiredKeys.insert(key)
                    }
                }

                for id in orderedReqIds {
                    guard var entry = entriesByReqId[id], entry.state == .uncertainAfterCrash else {
                        continue
                    }
                    if let sem = entry.semanticKey, sem.hasPrefix("approval:") {
                        if expiredServerKeys.contains(sem) {
                            entry.state = .expiredOrTimedOut
                        } else if activeUnexpiredKeys.contains(sem) {
                            // Still pending & unexpired on bridge -> unlock so user can explicitly approve/reject
                            entry.state = .failedError
                        } else if (nowMs - entry.createdAtMs) >= uncertainTimeoutMs {
                            entry.state = .expiredOrTimedOut
                        } else {
                            // Absent from bridge's pending list -> bridge already completed/resolved it!
                            entry.state = .acked
                        }
                        entry.updatedAtMs = nowMs
                        entriesByReqId[id] = entry
                        dirty = true
                    } else if (nowMs - entry.createdAtMs) >= uncertainTimeoutMs {
                        // Sweep non-approval uncertain mutations (chat.send / quick.command / project.create / upload.complete) past timeout
                        entry.state = .expiredOrTimedOut
                        entry.updatedAtMs = nowMs
                        entriesByReqId[id] = entry
                        dirty = true
                    }
                }
            }

        case ProtocolMessageType.chatAck.rawValue,
             ProtocolMessageType.projectCreateAck.rawValue,
             ProtocolMessageType.sessionModelAck.rawValue,
             ProtocolMessageType.projectsConfigData.rawValue,
             ProtocolMessageType.uploadAck.rawValue:
            let ok = (parsedDict?["ok"] as? Bool) ?? true
            if var entry = entriesByReqId[reqId] {
                entry.state = ok ? .acked : .failedError
                entry.updatedAtMs = nowMs
                entriesByReqId[reqId] = entry
                dirty = true
            }
            if type == ProtocolMessageType.uploadAck.rawValue,
               let uploadId = parsedDict?["uploadId"] as? String, !uploadId.isEmpty {
                let semKey = "upload_complete:\(uploadId)"
                for id in orderedReqIds {
                    if var entry = entriesByReqId[id], entry.semanticKey == semKey {
                        entry.state = ok ? .acked : .failedError
                        entry.updatedAtMs = nowMs
                        entriesByReqId[id] = entry
                        dirty = true
                    }
                }
            }

        default:
            break
        }

        if dirty {
            persistToDiskLocked()
        }
    }

    /// Invoked when the active socket drops unexpectedly so in-flight unacknowledged mutations transition
    /// to `.uncertainAfterCrash` and are NEVER automatically retransmitted on reconnect.
    public func markInFlightUncertainOnDisconnect(nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()) {
        lock.lock()
        defer { lock.unlock() }
        var dirty = false
        for id in orderedReqIds {
            guard var entry = entriesByReqId[id], entry.state == .inFlight else { continue }
            entry.state = .uncertainAfterCrash
            entry.updatedAtMs = nowMs
            entriesByReqId[id] = entry
            dirty = true
        }
        if dirty {
            persistToDiskLocked()
        }
    }

    public var hasInFlightMutations: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entriesByReqId.values.contains { $0.state == .inFlight }
    }

    public func entry(forReqId reqId: String) -> OutboundLedgerEntry? {
        lock.lock()
        defer { lock.unlock() }
        return entriesByReqId[reqId]
    }

    public func allEntriesSnapshot() -> [OutboundLedgerEntry] {
        lock.lock()
        defer { lock.unlock() }
        return orderedReqIds.compactMap { entriesByReqId[$0] }
    }

    private func upsertLocked(_ entry: OutboundLedgerEntry) {
        if entriesByReqId[entry.reqId] == nil {
            orderedReqIds.append(entry.reqId)
        }
        entriesByReqId[entry.reqId] = entry
        while orderedReqIds.count > maxEntries {
            let evicted = orderedReqIds.removeFirst()
            entriesByReqId.removeValue(forKey: evicted)
        }
    }

    private func loadFromDiskLocked() {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([OutboundLedgerEntry].self, from: data) else {
            return
        }
        orderedReqIds.removeAll(keepingCapacity: true)
        entriesByReqId.removeAll(keepingCapacity: true)
        for item in decoded.suffix(maxEntries) {
            orderedReqIds.append(item.reqId)
            entriesByReqId[item.reqId] = item
        }
    }

    private func persistToDiskLocked() {
        guard let url = fileURL else { return }
        let snapshot = orderedReqIds.compactMap { entriesByReqId[$0] }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Pluggable Background Task Assertion Driver (UIKit beginBackgroundTask + Testable Mock)

public struct BackgroundTaskTicket: Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
}

public protocol BackgroundTaskAssertionDriverProtocol: Sendable {
    func beginTask(name: String, onExpiration: @escaping @Sendable () -> Void) -> BackgroundTaskTicket?
    func endTask(_ ticket: BackgroundTaskTicket)
    func remainingBackgroundSeconds() -> TimeInterval
}

/// Extension-safe no-op background assertion driver for targets compiled with `-application-extension` (`APPLICATION_EXTENSION_API_ONLY = YES`).
public struct NoOpBackgroundTaskAssertionDriver: BackgroundTaskAssertionDriverProtocol {
    public init() {}

    public func beginTask(name: String, onExpiration: @escaping @Sendable () -> Void) -> BackgroundTaskTicket? {
        nil
    }

    public func endTask(_ ticket: BackgroundTaskTicket) {}

    public func remainingBackgroundSeconds() -> TimeInterval {
        0
    }
}

@available(iOSApplicationExtension, unavailable, message: "Use NoOpBackgroundTaskAssertionDriver in App Extensions; UIApplication.shared is main-app only.")
public final class SystemBackgroundTaskAssertionDriver: BackgroundTaskAssertionDriverProtocol, Sendable {
    public init() {}

    public func beginTask(name: String, onExpiration: @escaping @Sendable () -> Void) -> BackgroundTaskTicket? {
        #if canImport(UIKit) && !os(watchOS)
        let idBox: UIBackgroundTaskIdentifier
        if Thread.isMainThread {
            idBox = MainActor.assumeIsolated {
                UIApplication.shared.beginBackgroundTask(withName: name) {
                    onExpiration()
                }
            }
        } else {
            idBox = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    UIApplication.shared.beginBackgroundTask(withName: name) {
                        onExpiration()
                    }
                }
            }
        }
        guard idBox != .invalid else { return nil }
        return BackgroundTaskTicket(rawValue: idBox.rawValue)
        #else
        return BackgroundTaskTicket(rawValue: 1)
        #endif
    }

    public func endTask(_ ticket: BackgroundTaskTicket) {
        #if canImport(UIKit) && !os(watchOS)
        let identifier = UIBackgroundTaskIdentifier(rawValue: ticket.rawValue)
        guard identifier != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(identifier)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    UIApplication.shared.endBackgroundTask(identifier)
                }
            }
        }
        #endif
    }

    public func remainingBackgroundSeconds() -> TimeInterval {
        #if canImport(UIKit) && !os(watchOS)
        if Thread.isMainThread {
            let rem = MainActor.assumeIsolated { UIApplication.shared.backgroundTimeRemaining }
            return rem.isFinite ? rem : 28.0
        }
        return 28.0
        #else
        return 28.0
        #endif
    }
}

@available(iOSApplicationExtension, unavailable, message: "Use NoOpBackgroundTaskAssertionDriver in App Extensions; UIApplication.shared is main-app only.")
public typealias UIKitBackgroundTaskAdapter = SystemBackgroundTaskAssertionDriver

// MARK: - 6-State iOS Connection Lifecycle & Fast Zombie Recovery FSM

public actor IOSConnectionLifecycleManager {
    /// Relay sweeps idle sockets at 90s; reconnect immediately (0ms) without zombie ping wait if suspended >= 75s on WAN.
    public static let wanImmediateReconnectSuspendThresholdMs: Int64 = 75_000
    /// LanServer sweeps idle sockets at 35s+25s; reconnect immediately (0ms) if suspended >= 45s on LAN.
    public static let lanImmediateReconnectSuspendThresholdMs: Int64 = 45_000
    /// Tight foreground half-open zombie probe timeout (1,200ms).
    public static let foregroundZombieProbeTimeoutMs: UInt64 = 1_200
    /// Max background drain window (reserves 3s safety margin before OS watchdog).
    public static let maxGracefulDrainSeconds: TimeInterval = 25.0

    public private(set) var state: IOSConnectionLifecycleState = .foregroundActive
    private let bgDriver: BackgroundTaskAssertionDriverProtocol
    private let nowMsProvider: @Sendable () -> Int64
    private var activeBgTicket: BackgroundTaskTicket?
    private var drainTask: Task<Void, Never>?

    public init(
        bgDriver: BackgroundTaskAssertionDriverProtocol,
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.bgDriver = bgDriver
        self.nowMsProvider = nowMsProvider
    }

    @available(iOSApplicationExtension, unavailable, message: "Pass an explicit bgDriver such as NoOpBackgroundTaskAssertionDriver() in App Extensions.")
    public init(
        nowMsProvider: @escaping @Sendable () -> Int64 = { DeviceIdentityHelper.currentTimestampMs() }
    ) {
        self.bgDriver = SystemBackgroundTaskAssertionDriver()
        self.nowMsProvider = nowMsProvider
    }

    /// Transitions to `.foregroundInactive` (e.g. Face ID sheet, Control Center pull-down).
    /// CRITICAL iOS Rule: NEVER tear down the WebSocket on `.inactive` so Face ID high-risk approvals stay live!
    public func enterInactive() {
        if case .foregroundActive = state {
            state = .foregroundInactive
        }
    }

    /// Transitions to `.backgroundDraining` -> `.backgroundSuspended(sinceMs:)`.
    /// Holds `beginBackgroundTask` ONLY while `hasPendingWork()` is true (up to 25s with 3s watchdog safety margin).
    public func enterBackground(
        hasPendingWork: @escaping @Sendable () -> Bool,
        onReadyToSuspend: @escaping @Sendable () async -> Void
    ) async {
        drainTask?.cancel()
        endActiveTicketIfNeeded()
        state = .backgroundDraining

        let ticket = bgDriver.beginTask(name: "ClawBridgeNet.GracefulDrain") { [weak self] in
            guard let self else { return }
            Task {
                await self.forceFinishDrainOnExpiration(onReadyToSuspend: onReadyToSuspend)
            }
        }
        activeBgTicket = ticket

        let osRemaining = bgDriver.remainingBackgroundSeconds()
        let safeBudget = max(0.05, min(Self.maxGracefulDrainSeconds, osRemaining - 3.0))
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(safeBudget * 1_000_000_000)

        let task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && hasPendingWork() {
                if DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    break
                }
                try? await Task.sleep(nanoseconds: 40_000_000) // 40ms poll while draining in-flight ack/chunk
            }
            guard !Task.isCancelled else { return }
            await self.completeBackgroundSuspend(onReadyToSuspend: onReadyToSuspend)
        }
        drainTask = task
        await task.value
    }

    /// Computes how `<100ms` foreground resume should act based on how long the app was suspended.
    public func beginForegroundRecovery(activeMode: ConnectionMode) -> (wasSuspended: Bool, forceImmediateReconnect: Bool, suspendedDurationMs: Int64) {
        drainTask?.cancel()
        drainTask = nil
        endActiveTicketIfNeeded()

        let now = nowMsProvider()
        var suspendedDuration: Int64 = 0
        var wasSuspended = false

        switch state {
        case .backgroundSuspended(let sinceMs):
            wasSuspended = true
            suspendedDuration = max(0, now - sinceMs)
        case .backgroundDraining, .backgroundTaskAwake:
            wasSuspended = true
            suspendedDuration = 0
        case .foregroundInactive, .foregroundActive, .foregroundProbingOrRecovering:
            wasSuspended = false
        }

        state = .foregroundProbingOrRecovering
        let threshold = (activeMode == .lan)
            ? Self.lanImmediateReconnectSuspendThresholdMs
            : Self.wanImmediateReconnectSuspendThresholdMs
        let forceReconnect = wasSuspended && suspendedDuration >= threshold
        return (wasSuspended, forceReconnect, suspendedDuration)
    }

    public func markForegroundActive() {
        state = .foregroundActive
    }

    public func markBackgroundTaskAwake(trigger: ConnectionRecoveryTrigger) {
        state = .backgroundTaskAwake(trigger: trigger)
    }

    public func markBackgroundTaskCompleted() {
        state = .backgroundSuspended(sinceMs: nowMsProvider())
    }

    private func completeBackgroundSuspend(onReadyToSuspend: @Sendable () async -> Void) async {
        guard case .backgroundDraining = state else { return }
        await onReadyToSuspend()
        state = .backgroundSuspended(sinceMs: nowMsProvider())
        endActiveTicketIfNeeded()
    }

    private func forceFinishDrainOnExpiration(onReadyToSuspend: @Sendable () async -> Void) async {
        drainTask?.cancel()
        drainTask = nil
        if case .backgroundDraining = state {
            await onReadyToSuspend()
            state = .backgroundSuspended(sinceMs: nowMsProvider())
        }
        endActiveTicketIfNeeded()
    }

    private func endActiveTicketIfNeeded() {
        if let ticket = activeBgTicket {
            activeBgTicket = nil
            bgDriver.endTask(ticket)
        }
    }
}
