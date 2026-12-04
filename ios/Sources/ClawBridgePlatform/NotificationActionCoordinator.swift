import Foundation
import ClawBridgeProtocol

#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Notification Category & Action Identifiers (P3)

public enum ClawBridgeNotificationIdentifiers {
    public static let categoryApprovalLow = "CLAWBRIDGE_APPROVAL_LOW"
    public static let categoryApprovalHigh = "CLAWBRIDGE_APPROVAL_HIGH"
    public static let categoryTaskEvent = "CLAWBRIDGE_TASK_EVENT"

    public static let actionApproveLow = "APPROVE_LOW"
    public static let actionRejectOpen = "REJECT_OPEN"
    public static let actionApproveHigh = "APPROVE_HIGH"
    public static let actionRejectHigh = "REJECT_HIGH"
    public static let actionDefaultTap = "com.apple.UNNotificationDefaultActionIdentifier"
    public static let actionDismiss = "com.apple.UNNotificationDismissActionIdentifier"
}

// MARK: - Do-Not-Disturb Window Evaluator (Supports Same-Day & Cross-Midnight e.g. 23:30 -> 07:00)

public enum DNDWindowEvaluator {
    public static func parseMinutesSinceMidnight(_ hhmm: String) -> Int? {
        let parts = hhmm.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else {
            return nil
        }
        return hour * 60 + minute
    }

    public static func isInDndWindow(
        preferences: PlatformNotificationPreferences,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard preferences.dndEnabled,
              let startMin = parseMinutesSinceMidnight(preferences.dndStart),
              let endMin = parseMinutesSinceMidnight(preferences.dndEnd)
        else {
            return false
        }
        let comps = calendar.dateComponents([.hour, .minute], from: now)
        let curMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if startMin <= endMin {
            // Exact 1:1 closed-interval parity with Android `NotificationCenter.kt:330` (`curMin in startMin..endMin`)
            return curMin >= startMin && curMin <= endMin
        } else {
            // Exact 1:1 cross-midnight closed-interval parity with Android `NotificationCenter.kt:333` (`curMin >= startMin || curMin <= endMin`)
            return curMin >= startMin || curMin <= endMin
        }
    }
}

// MARK: - Prepared Local Notification Descriptor & Delivery Abstraction

public struct PreparedLocalNotification: Codable, Sendable, Equatable {
    public let identifier: String
    public let notifyId: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let categoryIdentifier: String
    public let threadIdentifier: String
    public let isSilentForDnd: Bool
    public let relevanceScore: Double
    public let sessionId: String
    public let source: String
    public let approvalId: String?
    public let effectiveRiskLevel: RiskLevel?
    public let deepLinkURLString: String?
    public let eventTsMs: Int64

    public var userInfoDictionary: [String: String] {
        var dict: [String: String] = [
            "notifyId": notifyId,
            "sessionId": sessionId,
            "source": source,
            "categoryIdentifier": categoryIdentifier,
        ]
        if let approvalId, !approvalId.isEmpty {
            dict["approvalId"] = approvalId
        }
        if let effectiveRiskLevel {
            dict["riskLevel"] = effectiveRiskLevel.rawValue
        }
        if let deepLinkURLString, !deepLinkURLString.isEmpty {
            dict["deepLink"] = deepLinkURLString
        }
        return dict
    }
}

public protocol LocalNotificationPosting: Sendable {
    func post(_ notification: PreparedLocalNotification) async throws
    func removeDeliveredNotification(identifier: String) async
}

public struct SystemUserNotificationPoster: LocalNotificationPosting {
    public init() {}

    public func post(_ notification: PreparedLocalNotification) async throws {
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = notification.title
        if !notification.subtitle.isEmpty {
            content.subtitle = notification.subtitle
        }
        content.body = notification.body
        content.categoryIdentifier = notification.categoryIdentifier
        content.threadIdentifier = notification.threadIdentifier
        content.userInfo = notification.userInfoDictionary
        content.relevanceScore = notification.relevanceScore

        if notification.isSilentForDnd {
            content.sound = nil
            content.interruptionLevel = .passive
        } else {
            content.sound = .default
            content.interruptionLevel = (notification.categoryIdentifier == ClawBridgeNotificationIdentifiers.categoryTaskEvent)
                ? .active
                : .timeSensitive
        }

        let request = UNNotificationRequest(
            identifier: notification.identifier,
            content: content,
            trigger: nil
        )
        try await UNUserNotificationCenter.current().add(request)
        #endif
    }

    public func removeDeliveredNotification(identifier: String) async {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        #endif
    }
}

// MARK: - Low-Risk Background Approval Responder Contract

public enum LowRiskBackgroundApproveResult: Sendable, Equatable {
    case approved
    case bridgeRequiresPinEscalation
    case transportFailed(reason: String)
}

public protocol LowRiskApprovalBackgroundResponding: Sendable {
    /// Sends ONLY `ApprovalRespondPayload(approvalId: ..., sessionId: ..., decision: .approve, pinVerified: false)`.
    /// High-risk approvals NEVER call this protocol and MUST enter the Main App PIN/FaceID flow.
    func sendLowRiskApproval(approvalId: String, sessionId: String) async -> LowRiskBackgroundApproveResult
}

// MARK: - Notification Action Handling Outcome

public enum NotificationHandlingOutcome: Sendable, Equatable {
    case ignored
    case handledLowRiskApproveInBackground(approvalId: String)
    case openDeepLink(DeepLinkRoute)
    case failedInBackground(approvalId: String, reason: String)
}

// MARK: - Notification Content Formatter (Shared by Main App & NotificationServiceExtension)

public enum NotificationContentFormatter {
    public static func engineBadge(for rawSource: String) -> String {
        switch rawSource.lowercased() {
        case EngineSource.codex.rawValue:
            return "Codex"
        case EngineSource.dsh.rawValue:
            return "DSH"
        default:
            return "AGY"
        }
    }

    public static func defaultTitle(for rawCategory: String) -> String {
        switch rawCategory {
        case NotifyCategory.approvalPending.rawValue:
            return "待确认操作"
        case NotifyCategory.taskDone.rawValue:
            return "任务已完成"
        case NotifyCategory.taskError.rawValue:
            return "任务执行报错"
        default:
            return "ClawBridge 提醒"
        }
    }

    public static func cleanReplySummary(_ rawText: String, maxLength: Int = 110) -> String {
        let withoutCodeBlocks = rawText.replacingOccurrences(
            of: "```[\\s\\S]*?```",
            with: "[代码块]",
            options: .regularExpression
        )
        let singleSpaced = withoutCodeBlocks.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if singleSpaced.isEmpty {
            return "会话本轮任务已执行完毕，点击查看详情"
        }
        if singleSpaced.count <= maxLength {
            return singleSpaced
        }
        return String(singleSpaced.prefix(maxLength))
    }

    /// Strict Fail-Closed risk evaluation:
    /// Returns `.low` ONLY when `rawRisk == .low`, `approvalId` is non-empty, AND command preview/body is non-empty.
    /// Any missing, blank, or unknown input strictly evaluates to `.high`.
    public static func classifyEffectiveApprovalRisk(
        rawRisk: RiskLevel?,
        approvalId: String?,
        commandPreview: String?,
        fallbackBody: String
    ) -> RiskLevel {
        guard let approvalId = approvalId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !approvalId.isEmpty
        else {
            return .high
        }
        let cmd = (commandPreview?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? fallbackBody.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cmd.isEmpty, rawRisk == .low else {
            return .high
        }
        return .low
    }
}

// MARK: - NotificationActionCoordinator (1:1 Parity with Android NotificationCenter.kt + iOS Security Rules)

public actor NotificationActionCoordinator {
    public static let taskDoneCooldownMs: Int64 = 15_000
    public static let localDoneDebounceNs: UInt64 = 1_800_000_000 // 1.8s matching NotificationCenter.kt:149
    public static let burstSpacingMs: Int64 = 140
    public static let defaultLowRiskTimeoutSeconds: TimeInterval = 8.0

    private let sharedContainer: AppGroupSharedContainer
    private let poster: LocalNotificationPosting
    private let executionGranter: SystemBackgroundExecutionGranting
    private let lowRiskTimeoutSeconds: TimeInterval
    private let clockNowMs: @Sendable () -> Int64
    private let dateProvider: @Sendable () -> Date
    private let calendar: Calendar
    private let enableBurstSpacingDelay: Bool

    private var lowRiskResponder: LowRiskApprovalBackgroundResponding?
    private var deepLinkDispatcher: (@Sendable (DeepLinkRoute) async -> Void)?

    private var recentTaskDoneBySession: [String: Int64] = [:]
    private var observedSessionStatus: [String: String] = [:]
    private var pendingLocalDoneTasks: [String: Task<Void, Never>] = [:]
    private var inFlightLowRiskApprovals: Set<String> = []
    private var localSessionsSeeded = false
    private var lastPostAtMs: Int64 = 0

    /// Extension-safe initializer (never references `UIApplication.shared` or `DefaultSystemBackgroundExecutionGranter`).
    public init(
        extensionSafeContainer: AppGroupSharedContainer,
        poster: LocalNotificationPosting = SystemUserNotificationPoster(),
        lowRiskResponder: LowRiskApprovalBackgroundResponding? = nil,
        executionGranter: SystemBackgroundExecutionGranting = NoOpBackgroundExecutionGranter(),
        lowRiskTimeoutSeconds: TimeInterval = NotificationActionCoordinator.defaultLowRiskTimeoutSeconds,
        enableBurstSpacingDelay: Bool = true,
        clockNowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        dateProvider: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.sharedContainer = extensionSafeContainer
        self.poster = poster
        self.lowRiskResponder = lowRiskResponder
        self.executionGranter = executionGranter
        self.lowRiskTimeoutSeconds = max(0.02, lowRiskTimeoutSeconds)
        self.enableBurstSpacingDelay = enableBurstSpacingDelay
        self.clockNowMs = clockNowMs
        self.dateProvider = dateProvider
        self.calendar = calendar
    }

    @available(iOSApplicationExtension, unavailable)
    public init(
        sharedContainer: AppGroupSharedContainer = .shared,
        poster: LocalNotificationPosting = SystemUserNotificationPoster(),
        lowRiskResponder: LowRiskApprovalBackgroundResponding? = nil,
        executionGranter: SystemBackgroundExecutionGranting = DefaultSystemBackgroundExecutionGranter(),
        lowRiskTimeoutSeconds: TimeInterval = NotificationActionCoordinator.defaultLowRiskTimeoutSeconds,
        enableBurstSpacingDelay: Bool = true,
        clockNowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        dateProvider: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.sharedContainer = sharedContainer
        self.poster = poster
        self.lowRiskResponder = lowRiskResponder
        self.executionGranter = executionGranter
        self.lowRiskTimeoutSeconds = max(0.02, lowRiskTimeoutSeconds)
        self.enableBurstSpacingDelay = enableBurstSpacingDelay
        self.clockNowMs = clockNowMs
        self.dateProvider = dateProvider
        self.calendar = calendar
    }

    public func bindLowRiskResponder(_ responder: LowRiskApprovalBackgroundResponding) {
        self.lowRiskResponder = responder
    }

    public func bindDeepLinkDispatcher(_ dispatcher: @escaping @Sendable (DeepLinkRoute) async -> Void) {
        self.deepLinkDispatcher = dispatcher
    }

    // MARK: 1. Register UNNotificationCategories (Low-Risk vs High-Risk Strict Separation)

    public nonisolated func registerCategories() {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else { return }
        // Low-Risk: "批准" runs in background (`options: []`) with `pinVerified: false`;
        // "拒绝(进App)" opens Main App (`.foreground`) per Spec 5.2 P3 & Android NotificationCenter.kt:284-285.
        let approveLowAction = UNNotificationAction(
            identifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            title: "批准",
            options: []
        )
        let rejectOpenAction = UNNotificationAction(
            identifier: ClawBridgeNotificationIdentifiers.actionRejectOpen,
            title: "拒绝(进App)",
            options: [.foreground, .destructive]
        )
        let lowCategory = UNNotificationCategory(
            identifier: ClawBridgeNotificationIdentifiers.categoryApprovalLow,
            actions: [approveLowAction, rejectOpenAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        // High-Risk: BOTH actions force `.foreground` + `.authenticationRequired` to launch Main App into
        // PIN / (PIN-backed Face ID) gate! NEVER approve high-risk in background!
        let approveHighAction = UNNotificationAction(
            identifier: ClawBridgeNotificationIdentifiers.actionApproveHigh,
            title: "进App输PIN批准",
            options: [.foreground, .authenticationRequired]
        )
        let rejectHighAction = UNNotificationAction(
            identifier: ClawBridgeNotificationIdentifiers.actionRejectHigh,
            title: "进App拒绝",
            options: [.foreground, .authenticationRequired, .destructive]
        )
        let highCategory = UNNotificationCategory(
            identifier: ClawBridgeNotificationIdentifiers.categoryApprovalHigh,
            actions: [approveHighAction, rejectHighAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        let taskEventCategory = UNNotificationCategory(
            identifier: ClawBridgeNotificationIdentifiers.categoryTaskEvent,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([
            lowCategory,
            highCategory,
            taskEventCategory,
        ])
        #endif
    }

    // MARK: 2. Process Incoming `event.notify` (Strict FIFO, 500-item Dedup, 15s Cooldown, DND)

    @discardableResult
    public func processIncomingEventNotify(_ payload: EventNotifyPayload) async -> Bool {
        let notifyId = payload.notifyId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notifyId.isEmpty {
            let newlyInserted = await sharedContainer.seenNotifyIds.insertIfAbsent(notifyId)
            if !newlyInserted {
                return false
            }
        }

        // Prevent zombie approval cards/banners from resurrecting during WAN/LAN dual offline queue flush,
        // while ensuring unresolved approvals are always retained in the App Group pending queue (even during DND!).
        if payload.category == NotifyCategory.approvalPending.rawValue,
           let approvalId = payload.approvalId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !approvalId.isEmpty
        {
            if await sharedContainer.resolvedApprovalIds.contains(approvalId) {
                return false
            }
            if let pendingItem = payload.toPendingApprovalIfApplicable() {
                var existing = sharedContainer.loadPendingApprovalsSnapshot()
                existing.removeAll { $0.approvalId == pendingItem.approvalId }
                existing.insert(pendingItem, at: 0)
                if existing.count > 50 {
                    existing = Array(existing.prefix(50))
                }
                sharedContainer.savePendingApprovalsSnapshot(existing)
            }
        }

        let prefs = sharedContainer.loadNotificationPreferences()
        guard prefs.notificationsEnabled else {
            return false
        }

        if payload.category == NotifyCategory.taskDone.rawValue && !prefs.taskDoneNotifyEnabled {
            return false
        }

        let source = payload.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? EngineSource.antigravity.rawValue
            : payload.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionId = payload.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)

        // Cross-source per-session 15s `task.done` cooldown (prevents double-ping with local stream watcher)
        if payload.category == NotifyCategory.taskDone.rawValue && !sessionId.isEmpty {
            let sessKey = "\(source.lowercased()):\(sessionId)"
            let nowMs = clockNowMs()
            if let prevAt = recentTaskDoneBySession[sessKey], (nowMs - prevAt) < Self.taskDoneCooldownMs {
                return false
            }
            recentTaskDoneBySession[sessKey] = nowMs
        }

        // Slight 140ms spacing during rapid offline queue flush so banners stack in exact arrival order
        if enableBurstSpacingDelay {
            let nowBeforePost = clockNowMs()
            let elapsed = nowBeforePost - lastPostAtMs
            if lastPostAtMs > 0 && elapsed >= 0 && elapsed < Self.burstSpacingMs {
                let waitMs = UInt64(Self.burstSpacingMs - elapsed)
                try? await Task.sleep(nanoseconds: waitMs * 1_000_000)
            }
        }
        lastPostAtMs = clockNowMs()

        let prepared = buildPreparedNotification(from: payload, preferences: prefs, resolvedSource: source, resolvedSessionId: sessionId)
        do {
            try await poster.post(prepared)
            return true
        } catch {
            return false
        }
    }

    public func buildPreparedNotification(
        from payload: EventNotifyPayload,
        preferences: PlatformNotificationPreferences,
        resolvedSource: String? = nil,
        resolvedSessionId: String? = nil
    ) -> PreparedLocalNotification {
        let source = resolvedSource ?? (payload.source.isEmpty ? EngineSource.antigravity.rawValue : payload.source)
        let sessionId = resolvedSessionId ?? payload.sessionId
        let badge = NotificationContentFormatter.engineBadge(for: source)
        let project = payload.project.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = project.isEmpty ? badge : "\(project) · \(badge)"

        let cleanTitle = payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? NotificationContentFormatter.defaultTitle(for: payload.category)
            : payload.title
        let cleanBody = payload.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? cleanTitle
            : payload.body

        let isSilent = DNDWindowEvaluator.isInDndWindow(preferences: preferences, now: dateProvider(), calendar: calendar)
        let isApproval = payload.category == NotifyCategory.approvalPending.rawValue
        let approvalId = payload.approvalId?.trimmingCharacters(in: .whitespacesAndNewlines)

        let categoryId: String
        let effectiveRisk: RiskLevel?
        let defaultDeepLink: DeepLinkRoute?

        if isApproval {
            let risk = NotificationContentFormatter.classifyEffectiveApprovalRisk(
                rawRisk: payload.riskLevel,
                approvalId: approvalId,
                commandPreview: payload.commandPreview,
                fallbackBody: cleanBody
            )
            effectiveRisk = risk
            categoryId = (risk == .low)
                ? ClawBridgeNotificationIdentifiers.categoryApprovalLow
                : ClawBridgeNotificationIdentifiers.categoryApprovalHigh
            if let aid = approvalId, !aid.isEmpty {
                defaultDeepLink = .approvalPrompt(
                    approvalId: aid,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: risk,
                    requestedAction: .approveWithPin
                )
            } else if !sessionId.isEmpty {
                defaultDeepLink = .openSession(sessionId: sessionId, source: source)
            } else {
                defaultDeepLink = nil
            }
        } else {
            effectiveRisk = nil
            categoryId = ClawBridgeNotificationIdentifiers.categoryTaskEvent
            defaultDeepLink = sessionId.isEmpty ? nil : .openSession(sessionId: sessionId, source: source)
        }

        let relevance: Double = {
            switch payload.category {
            case NotifyCategory.approvalPending.rawValue: return 1.0
            case NotifyCategory.taskError.rawValue: return 0.85
            default: return 0.65
            }
        }()

        let reqIdentifier = payload.notifyId.isEmpty
            ? "cb-notif-\(UUID().uuidString.lowercased())"
            : "cb-notif-\(payload.notifyId)"
        let threadId = sessionId.isEmpty ? "clawbridge:\(source)" : "\(source):\(sessionId)"

        return PreparedLocalNotification(
            identifier: reqIdentifier,
            notifyId: payload.notifyId,
            title: cleanTitle,
            subtitle: subtitle,
            body: cleanBody,
            categoryIdentifier: categoryId,
            threadIdentifier: threadId,
            isSilentForDnd: isSilent,
            relevanceScore: relevance,
            sessionId: sessionId,
            source: source,
            approvalId: (approvalId?.isEmpty == false) ? approvalId : nil,
            effectiveRiskLevel: effectiveRisk,
            deepLinkURLString: defaultDeepLink?.toURL()?.absoluteString,
            eventTsMs: payload.ts
        )
    }

    // MARK: 3. Local Session Transition Watcher (Matches Android NotificationCenter.kt:102-184)

    private func isBusyStatus(_ status: String) -> Bool {
        status == SessionStatus.running.rawValue || status == SessionStatus.waitingApproval.rawValue
    }

    public func observeSessionListTransitions(_ sessions: [SessionSummary]) {
        guard !sessions.isEmpty else { return }
        if !localSessionsSeeded {
            for s in sessions {
                observedSessionStatus["\(s.source.lowercased()):\(s.id)"] = s.status
            }
            localSessionsSeeded = true
            return
        }

        for s in sessions {
            let key = "\(s.source.lowercased()):\(s.id)"
            let prev = observedSessionStatus.updateValue(s.status, forKey: key)
            if isBusyStatus(s.status) {
                recentTaskDoneBySession.removeValue(forKey: key)
                pendingLocalDoneTasks.removeValue(forKey: key)?.cancel()
            } else if let prev, isBusyStatus(prev), s.status == SessionStatus.done.rawValue {
                scheduleLocalTaskDoneNotification(session: s, fallbackSummary: s.preview)
            }
        }
    }

    public func observeActiveSessionDetail(
        session: SessionSummary,
        messages: [ChatMessage],
        isLoadingOrCached: Bool
    ) {
        guard !isLoadingOrCached else { return }
        let key = "\(session.source.lowercased()):\(session.id)"
        let lastMsg = messages.last
        let effectivelyRunning = isBusyStatus(session.status)
            || lastMsg?.status == ChatMessageStatus.streaming.rawValue
            || (lastMsg?.role == ChatRole.user.rawValue && (lastMsg?.id.hasPrefix("local-") == true))

        let prev = observedSessionStatus[key]
        if effectivelyRunning {
            observedSessionStatus[key] = SessionStatus.running.rawValue
            recentTaskDoneBySession.removeValue(forKey: key)
            pendingLocalDoneTasks.removeValue(forKey: key)?.cancel()
        } else if let prev, isBusyStatus(prev), session.status == SessionStatus.done.rawValue {
            observedSessionStatus[key] = SessionStatus.done.rawValue
            let latestAgentReply = messages.last {
                $0.role == ChatRole.agent.rawValue && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }?.text
            scheduleLocalTaskDoneNotification(session: session, fallbackSummary: latestAgentReply ?? session.preview)
        }
    }

    private func scheduleLocalTaskDoneNotification(session: SessionSummary, fallbackSummary: String) {
        let key = "\(session.source.lowercased()):\(session.id)"
        pendingLocalDoneTasks.removeValue(forKey: key)?.cancel()
        pendingLocalDoneTasks[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.localDoneDebounceNs)
            guard !Task.isCancelled, let self else { return }
            await self.emitDebouncedLocalTaskDoneIfStillDone(
                key: key,
                session: session,
                fallbackSummary: fallbackSummary
            )
        }
    }

    private func emitDebouncedLocalTaskDoneIfStillDone(
        key: String,
        session: SessionSummary,
        fallbackSummary: String
    ) async {
        pendingLocalDoneTasks.removeValue(forKey: key)
        guard observedSessionStatus[key] == SessionStatus.done.rawValue else { return }

        let cleanSummary = NotificationContentFormatter.cleanReplySummary(fallbackSummary)
        let badge = NotificationContentFormatter.engineBadge(for: session.source)
        let proj = session.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? badge : session.project
        let nowMs = clockNowMs()

        let synthetic = EventNotifyPayload(
            notifyId: "local-done-\(key)-\(nowMs)",
            seq: nil,
            category: NotifyCategory.taskDone.rawValue,
            title: "任务已完成 · \(proj) (\(badge))",
            body: session.title.isEmpty ? cleanSummary : "「\(session.title)」：\(cleanSummary)",
            sessionId: session.id,
            source: session.source,
            project: proj,
            riskLevel: nil,
            approvalId: nil,
            commandPreview: nil,
            ts: nowMs
        )
        _ = await processIncomingEventNotify(synthetic)
    }

    // MARK: 4. Handle Interactive Notification Response (Strict High-Risk PIN Gate Enforcement)

    public func handleNotificationResponse(
        notificationIdentifier: String,
        actionIdentifier: String,
        userInfo: [AnyHashable: Any]
    ) async -> NotificationHandlingOutcome {
        if actionIdentifier == ClawBridgeNotificationIdentifiers.actionDismiss {
            return .ignored
        }

        let sessionId = (userInfo["sessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSource = (userInfo["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = rawSource.isEmpty ? EngineSource.antigravity.rawValue : rawSource
        let approvalId = (userInfo["approvalId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawRisk = (userInfo["riskLevel"] as? String)?.lowercased()
        // Fail-Closed: only explicit "low" is treated as low-risk; missing/high/unknown -> .high
        let risk: RiskLevel = (rawRisk == RiskLevel.low.rawValue) ? .low : .high

        switch actionIdentifier {
        case ClawBridgeNotificationIdentifiers.actionApproveLow:
            guard !approvalId.isEmpty else { return .ignored }
            // Hard Security Assertion: Even if an attacker or malformed payload invokes `APPROVE_LOW`
            // on a non-low item, we NEVER execute it in background — escalate immediately to Main App PIN gate!
            guard risk == .low else {
                let route = DeepLinkRoute.approvalPrompt(
                    approvalId: approvalId,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: .high,
                    requestedAction: .approveWithPin
                )
                await deepLinkDispatcher?(route)
                return .openDeepLink(route)
            }

            if await sharedContainer.resolvedApprovalIds.contains(approvalId) || inFlightLowRiskApprovals.contains(approvalId) {
                await poster.removeDeliveredNotification(identifier: notificationIdentifier)
                return .handledLowRiskApproveInBackground(approvalId: approvalId)
            }

            guard let responder = lowRiskResponder else {
                let fallbackRoute = DeepLinkRoute.approvalPrompt(
                    approvalId: approvalId,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: .low,
                    requestedAction: .approveWithPin
                )
                await deepLinkDispatcher?(fallbackRoute)
                return .openDeepLink(fallbackRoute)
            }

            inFlightLowRiskApprovals.insert(approvalId)
            let bgTicket = executionGranter.beginTask(name: "ClawBridgeLowRiskApprove") {}
            defer {
                inFlightLowRiskApprovals.remove(approvalId)
                executionGranter.endTask(identifier: bgTicket)
            }

            let timeoutNs = UInt64(lowRiskTimeoutSeconds * 1_000_000_000)
            let result = await Self.executeLowRiskWithTimeout(
                responder: responder,
                approvalId: approvalId,
                sessionId: sessionId,
                timeoutNanoseconds: timeoutNs
            )
            switch result {
            case .approved:
                _ = await sharedContainer.resolvedApprovalIds.insertIfAbsent(approvalId)
                await poster.removeDeliveredNotification(identifier: notificationIdentifier)
                return .handledLowRiskApproveInBackground(approvalId: approvalId)

            case .bridgeRequiresPinEscalation:
                // Bridge returned `code == "pin_required"` -> escalate to Main App PIN dialog without marking resolved!
                let pinRoute = DeepLinkRoute.approvalPrompt(
                    approvalId: approvalId,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: .high,
                    requestedAction: .approveWithPin
                )
                await deepLinkDispatcher?(pinRoute)
                return .openDeepLink(pinRoute)

            case let .transportFailed(reason):
                return .failedInBackground(approvalId: approvalId, reason: reason)
            }

        case ClawBridgeNotificationIdentifiers.actionApproveHigh:
            guard !approvalId.isEmpty else {
                return await routeToSessionIfPresent(sessionId: sessionId, source: source)
            }
            let route = DeepLinkRoute.approvalPrompt(
                approvalId: approvalId,
                sessionId: sessionId,
                source: source,
                riskLevel: .high,
                requestedAction: .approveWithPin
            )
            await deepLinkDispatcher?(route)
            return .openDeepLink(route)

        case ClawBridgeNotificationIdentifiers.actionRejectOpen,
             ClawBridgeNotificationIdentifiers.actionRejectHigh:
            guard !approvalId.isEmpty else {
                return await routeToSessionIfPresent(sessionId: sessionId, source: source)
            }
            let route = DeepLinkRoute.approvalPrompt(
                approvalId: approvalId,
                sessionId: sessionId,
                source: source,
                riskLevel: risk,
                requestedAction: .reject
            )
            await deepLinkDispatcher?(route)
            return .openDeepLink(route)

        default:
            // Default notification tap
            if let deepLinkStr = userInfo["deepLink"] as? String,
               let url = URL(string: deepLinkStr),
               let parsed = DeepLinkRoute.parse(url)
            {
                await deepLinkDispatcher?(parsed)
                return .openDeepLink(parsed)
            }
            if !approvalId.isEmpty {
                let route = DeepLinkRoute.approvalPrompt(
                    approvalId: approvalId,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: risk,
                    requestedAction: .approveWithPin
                )
                await deepLinkDispatcher?(route)
                return .openDeepLink(route)
            }
            return await routeToSessionIfPresent(sessionId: sessionId, source: source)
        }
    }

    private static func executeLowRiskWithTimeout(
        responder: LowRiskApprovalBackgroundResponding,
        approvalId: String,
        sessionId: String,
        timeoutNanoseconds: UInt64
    ) async -> LowRiskBackgroundApproveResult {
        await withTaskGroup(of: LowRiskBackgroundApproveResult.self) { group in
            group.addTask {
                await responder.sendLowRiskApproval(approvalId: approvalId, sessionId: sessionId)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return .transportFailed(reason: "后台低风险批准网络超时，请点击通知进入 App 重试")
            }
            let first = await group.next() ?? .transportFailed(reason: "后台低风险批准未完成")
            group.cancelAll()
            return first
        }
    }

    private func routeToSessionIfPresent(sessionId: String, source: String) async -> NotificationHandlingOutcome {
        guard !sessionId.isEmpty else { return .ignored }
        let route = DeepLinkRoute.openSession(sessionId: sessionId, source: source)
        await deepLinkDispatcher?(route)
        return .openDeepLink(route)
    }
}

public typealias NotificationBridge = NotificationActionCoordinator
