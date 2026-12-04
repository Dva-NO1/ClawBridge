import Foundation
import ClawBridgeProtocol

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - AppIntents Runtime Bridge Contract (P6)

public enum IntentQuickCommandDeliveryResult: Sendable, Equatable {
    case delivered(sessionTitle: String, message: String)
    case blockedRequiresPinInApp(deepLink: DeepLinkRoute, reason: String)
    case noActiveSessionAvailable
    case transportOffline(reason: String)
}

public protocol AppIntentsRuntimeBridging: Sendable {
    func fetchFreshQuotaIfPossible(timeoutSeconds: TimeInterval) async -> QuotaDataPayload?
    func fetchFreshApprovalsIfPossible(timeoutSeconds: TimeInterval) async -> [PendingApproval]?
    func sendQuickCommandFromShortcut(
        sessionId: String,
        source: String,
        commandKey: QuickCommandKey,
        modelId: String?
    ) async -> Result<String, Error>
    func routeDeepLinkToForegroundApp(_ route: DeepLinkRoute) async
}

public final class AppIntentsBridgeRegistry: @unchecked Sendable {
    public static let shared = AppIntentsBridgeRegistry()

    private let lock = NSLock()
    private var bridge: AppIntentsRuntimeBridging?
    private var container: AppGroupSharedContainer = .shared

    private init() {}

    public func configure(
        bridge: AppIntentsRuntimeBridging?,
        sharedContainer: AppGroupSharedContainer = .shared
    ) {
        lock.lock()
        self.bridge = bridge
        self.container = sharedContainer
        lock.unlock()
    }

    public func current() -> (bridge: AppIntentsRuntimeBridging?, container: AppGroupSharedContainer) {
        lock.lock()
        defer { lock.unlock() }
        return (bridge, container)
    }
}

// MARK: - Testable Pure Intent Execution Engine

public struct AppIntentsExecutionEngine: Sendable {
    private let sharedContainer: AppGroupSharedContainer
    private let runtimeBridge: AppIntentsRuntimeBridging?
    private let clockNowMs: @Sendable () -> Int64

    public init(
        sharedContainer: AppGroupSharedContainer = .shared,
        runtimeBridge: AppIntentsRuntimeBridging? = nil,
        clockNowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.sharedContainer = sharedContainer
        self.runtimeBridge = runtimeBridge
        self.clockNowMs = clockNowMs
    }

    // MARK: 1. Query Remaining Quota Summary (4 Pools + >15m Stale Warning)

    public func executeQueryQuota() async -> String {
        let liveQuota = await runtimeBridge?.fetchFreshQuotaIfPossible(timeoutSeconds: 4.0)
        if let liveQuota {
            sharedContainer.saveQuotaSnapshot(liveQuota)
        }

        guard let quota = liveQuota ?? sharedContainer.loadQuotaSnapshot(), quota.available else {
            return "暂无可用的 ClawBridge 配额数据，请先打开 ClawBridge 连接桌面桥同步。"
        }

        let nowMs = clockNowMs()
        let isStale = quota.isQuotaStale(nowMs: nowMs)
        var lines: [String] = []
        let headerTier = quota.tierCode.isEmpty ? quota.planName : "\(quota.planName) (\(quota.tierCode))"
        lines.append("ClawBridge 剩余配额摘要 [\(headerTier)]")

        if isStale {
            lines.append("提示：配额缓存已超过 15 分钟未更新，打开 App 可刷新实时数据。")
        }

        if let codex = quota.codexOpenAi, codex.available {
            let w5h = codex.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            let w7d = codex.window7d.map { "\($0.remainingPercent)%" } ?? "--"
            lines.append("• Codex (\(codex.planName))：5h 剩余 \(w5h) | 7d 剩余 \(w7d) | 重置券 \(codex.resetCreditsCount) 张")
        }

        if let dsh = quota.dshQuota, dsh.available {
            let cny = dsh.cnyBalance ?? "--"
            let bonus = dsh.bonusBalance.map { "（赠金 \($0)）" } ?? ""
            let gateTag = dsh.pausedBySafetyGate ? " [安全门待批保护中]" : ""
            lines.append("• DSH 账户余额：\(cny)\(bonus)\(gateTag)")
        }

        if let gemini = quota.gemini {
            let w5h = gemini.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            let w7d = gemini.window7d.map { "\($0.remainingPercent)%" } ?? "--"
            lines.append("• Antigravity Gemini：5h 剩余 \(w5h) | 7d 剩余 \(w7d)")
        }

        if let claudeGpt = quota.claudeGpt {
            let w5h = claudeGpt.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            let w7d = claudeGpt.window7d.map { "\($0.remainingPercent)%" } ?? "--"
            lines.append("• Claude / GPT 附赠池：5h 剩余 \(w5h) | 7d 剩余 \(w7d)")
        }

        if lines.count <= 1 {
            lines.append("当前已连接，但尚未读取到具体引擎额度明细。")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: 2. List Pending Approvals (Strictly Read-Only — NEVER Approves High-Risk Without App PIN!)

    public func executeListPendingApprovals() async -> (summaryText: String, pendingItems: [PendingApproval]) {
        if let fresh = await runtimeBridge?.fetchFreshApprovalsIfPossible(timeoutSeconds: 4.0) {
            sharedContainer.savePendingApprovalsSnapshot(fresh)
        }

        let cached = sharedContainer.loadPendingApprovalsSnapshot()
        var unresolved: [PendingApproval] = []
        for item in cached {
            if !(await sharedContainer.resolvedApprovalIds.contains(item.approvalId)) {
                unresolved.append(item)
            }
        }

        if unresolved.isEmpty {
            return ("当前没有待确认的审批操作。", [])
        }

        let highCount = unresolved.filter { $0.riskLevel == .high }.count
        let lowCount = unresolved.count - highCount

        var lines: [String] = [
            "共有 \(unresolved.count) 项待审批操作（高风险 \(highCount) 项需进 App 输 PIN，低风险 \(lowCount) 项）："
        ]
        for (idx, item) in unresolved.prefix(5).enumerated() {
            let badge = NotificationContentFormatter.engineBadge(for: item.source)
            let riskLabel = (item.riskLevel == .high) ? "高风险·需进App输PIN" : "低风险"
            let preview = String(item.commandPreview.prefix(60))
            lines.append("\(idx + 1). [\(badge)·\(riskLabel)] \(item.project)：\(preview)")
        }
        if highCount > 0 {
            lines.append("安全提示：高风险操作禁止在快捷指令内直接放行，请打开 ClawBridge 验证安全 PIN（或已设 PIN 后的 Face ID）完成审批。")
        }

        return (lines.joined(separator: "\n"), unresolved)
    }

    // MARK: 3. Send Quick Command to Most Recent Active Session (Enforces `requirePinForSend` Gate!)

    public func executeSendQuickCommand(_ commandKey: QuickCommandKey) async -> IntentQuickCommandDeliveryResult {
        let sessions = sharedContainer.loadRecentSessionsSnapshot()
        guard let targetSession = sessions.sorted(by: { $0.updatedAt > $1.updatedAt }).first else {
            return .noActiveSessionAvailable
        }

        let prefs = sharedContainer.loadNotificationPreferences()
        // Security Gate: If user enabled `requirePinForSend`, Shortcuts MUST NOT bypass PIN in background!
        if prefs.requirePinForSend {
            let route = DeepLinkRoute.quickCommandGate(
                sessionId: targetSession.id,
                source: targetSession.source,
                commandKey: commandKey
            )
            await runtimeBridge?.routeDeepLinkToForegroundApp(route)
            return .blockedRequiresPinInApp(
                deepLink: route,
                reason: "您已开启「发送指令前强制输 PIN」，请进入 ClawBridge 完成 PIN 验证后发送。"
            )
        }

        guard let runtimeBridge else {
            return .transportOffline(reason: "ClawBridge 当前未在后台建立活动连接，请打开 App 后重试。")
        }

        let modelId = targetSession.currentModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let response = await runtimeBridge.sendQuickCommandFromShortcut(
            sessionId: targetSession.id,
            source: targetSession.source,
            commandKey: commandKey,
            modelId: modelId.isEmpty ? nil : modelId
        )

        switch response {
        case let .success(ackMsg):
            let cleanAck = ackMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "快捷指令已送达桌面会话「\(targetSession.title)」"
                : ackMsg
            return .delivered(sessionTitle: targetSession.title, message: cleanAck)
        case let .failure(error):
            return .transportOffline(reason: "发送失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - Apple `AppIntents` Conformances (Siri / Shortcuts / Action Button / Lock Screen)

#if canImport(AppIntents)
@available(iOS 16.0, macOS 13.0, *)
public enum ShortcutQuickCommandOption: String, AppEnum, CaseIterable, Sendable {
    case continueTask = "continue"
    case startPlan = "start_plan"
    case reportProgress = "report_progress"

    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "快捷指令类型")
    }

    public static var caseDisplayRepresentations: [ShortcutQuickCommandOption: DisplayRepresentation] {
        [
            .continueTask: DisplayRepresentation(
                title: "继续执行下一步",
                subtitle: "向桌面会话发送“继续执行下一步，完成后简要告知结果。”"
            ),
            .startPlan: DisplayRepresentation(
                title: "按计划开始开工",
                subtitle: "向桌面会话发送“按计划开始开工执行，遇到高风险操作前请先请求确认。”"
            ),
            .reportProgress: DisplayRepresentation(
                title: "先汇报当前进度",
                subtitle: "向桌面会话发送“请先简要汇报当前已完成进度、正在执行的任务与下一步计划。”"
            ),
        ]
    }

    public var protocolKey: QuickCommandKey {
        switch self {
        case .continueTask: return .continue
        case .startPlan: return .startPlan
        case .reportProgress: return .reportProgress
        }
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct QueryRemainingQuotaIntent: AppIntent {
    public static var title: LocalizedStringResource = "查询 ClawBridge 剩余配额"
    public static var description = IntentDescription("播报并展示 Codex、DSH、Antigravity Gemini 与 Claude/GPT 四池剩余额度。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = AppIntentsBridgeRegistry.shared.current()
        let engine = AppIntentsExecutionEngine(sharedContainer: ctx.container, runtimeBridge: ctx.bridge)
        let summary = await engine.executeQueryQuota()
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ListPendingApprovalsIntent: AppIntent {
    public static var title: LocalizedStringResource = "查看待审批操作"
    public static var description = IntentDescription("只读查看当前待确认的桌面 Agent 审批卡片（高风险操作需进入 App 验证 PIN）。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = AppIntentsBridgeRegistry.shared.current()
        let engine = AppIntentsExecutionEngine(sharedContainer: ctx.container, runtimeBridge: ctx.bridge)
        let (summary, _) = await engine.executeListPendingApprovals()
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct SendQuickCommandIntent: AppIntent {
    public static var title: LocalizedStringResource = "向最近活跃会话发送快捷指令"
    public static var description = IntentDescription("向最近活跃的 ClawBridge 桌面会话发送“继续”、“按计划开工”或“汇报进度”快捷指令。")
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "快捷指令", default: .reportProgress)
    public var command: ShortcutQuickCommandOption

    public init() {}

    public init(command: ShortcutQuickCommandOption) {
        self.command = command
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = AppIntentsBridgeRegistry.shared.current()
        let engine = AppIntentsExecutionEngine(sharedContainer: ctx.container, runtimeBridge: ctx.bridge)
        let result = await engine.executeSendQuickCommand(command.protocolKey)

        switch result {
        case let .delivered(_, message):
            return .result(dialog: IntentDialog(stringLiteral: message))
        case let .blockedRequiresPinInApp(_, reason):
            return .result(dialog: IntentDialog(stringLiteral: reason))
        case .noActiveSessionAvailable:
            return .result(dialog: "未找到最近活跃会话，请先打开 ClawBridge 同步会话列表。")
        case let .transportOffline(reason):
            return .result(dialog: IntentDialog(stringLiteral: reason))
        }
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ClawBridgeShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QueryRemainingQuotaIntent(),
            phrases: [
                "用 \(.applicationName) 查询剩余配额",
                "查看 \(.applicationName) 额度",
            ],
            shortTitle: "查询剩余配额",
            systemImageName: "chart.bar.fill"
        )
        AppShortcut(
            intent: ListPendingApprovalsIntent(),
            phrases: [
                "用 \(.applicationName) 查看待审批操作",
                "查看 \(.applicationName) 待确认事项",
            ],
            shortTitle: "查看待审批",
            systemImageName: "checkmark.shield.fill"
        )
        AppShortcut(
            intent: SendQuickCommandIntent(),
            phrases: [
                "用 \(.applicationName) 向最近会话发送快捷指令",
                "让 \(.applicationName) 汇报当前进度",
            ],
            shortTitle: "发送快捷指令",
            systemImageName: "paperplane.fill"
        )
    }
}
#endif
