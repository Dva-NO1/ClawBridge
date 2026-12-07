import Foundation
import ClawBridgeProtocol

// MARK: - Read-Only Widget Snapshot Model & Builder (Replaces Android Persistent Foreground Status Notification)

public struct ClawBridgeWidgetPresentation: Codable, Sendable, Equatable {
    public let modeBadge: String
    public let modeSymbolName: String
    public let statusHeadline: String
    public let isDesktopOnline: Bool
    public let pendingTotalCount: Int
    public let pendingHighRiskCount: Int
    public let codexSummary: String
    public let dshSummary: String
    public let geminiSummary: String
    public let claudeSummary: String
    public let isQuotaStale: Bool
    public let widgetTapURL: URL

    public init(
        modeBadge: String,
        modeSymbolName: String,
        statusHeadline: String,
        isDesktopOnline: Bool,
        pendingTotalCount: Int,
        pendingHighRiskCount: Int,
        codexSummary: String,
        dshSummary: String,
        geminiSummary: String,
        claudeSummary: String,
        isQuotaStale: Bool,
        widgetTapURL: URL
    ) {
        self.modeBadge = modeBadge
        self.modeSymbolName = modeSymbolName
        self.statusHeadline = statusHeadline
        self.isDesktopOnline = isDesktopOnline
        self.pendingTotalCount = pendingTotalCount
        self.pendingHighRiskCount = pendingHighRiskCount
        self.codexSummary = codexSummary
        self.dshSummary = dshSummary
        self.geminiSummary = geminiSummary
        self.claudeSummary = claudeSummary
        self.isQuotaStale = isQuotaStale
        self.widgetTapURL = widgetTapURL
    }

    public var approvalBadgeText: String {
        if pendingTotalCount == 0 {
            return "无待办审批"
        }
        if pendingHighRiskCount > 0 {
            return "待审批 \(pendingTotalCount) (高危\(pendingHighRiskCount)·进App输PIN)"
        }
        return "待审批 \(pendingTotalCount)"
    }
}

public enum WidgetStatusSummaryBuilder {
    /// Builds a strictly read-only widget view model from App Group snapshots.
    /// Security Rule: High-risk or pending approvals ONLY link to `clawbridge://approvals` to open Main App
    /// into the PIN / (PIN-backed Face ID) gate — NEVER executes approvals without PIN!
    public static func build(
        from container: AppGroupSharedContainer,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async -> ClawBridgeWidgetPresentation {
        let conn = container.loadConnectionSummarySnapshot() ?? WidgetConnectionSummarySnapshot()
        let rawApprovals = container.loadPendingApprovalsSnapshot()
        var unresolved: [PendingApproval] = []
        for item in rawApprovals {
            if !(await container.resolvedApprovalIds.contains(item.approvalId)) {
                unresolved.append(item)
            }
        }

        let totalPending = unresolved.count
        let highPending = unresolved.filter { $0.riskLevel == .high }.count
        let quota = container.loadQuotaSnapshot()
        let stale = quota?.isQuotaStale(nowMs: nowMs) ?? true

        let codexText: String = {
            guard let codex = quota?.codexOpenAi, codex.available else { return "Codex --" }
            let pct = codex.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            return "Codex \(pct)"
        }()

        let dshText: String = {
            guard let dsh = quota?.dshQuota, dsh.available else { return "DSH --" }
            if dsh.pausedBySafetyGate {
                return "DSH 待批保护"
            }
            return "DSH \(dsh.cnyBalance ?? "--")"
        }()

        let geminiText: String = {
            guard let gemini = quota?.gemini else { return "Gemini --" }
            let pct = gemini.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            return "Gemini \(pct)"
        }()

        let claudeText: String = {
            guard let claude = quota?.claudeGpt else { return "Claude --" }
            let pct = claude.window5h.map { "\($0.remainingPercent)%" } ?? "--"
            return "Claude \(pct)"
        }()

        // Tap destination: if there are pending approvals, deep-link to `clawbridge://approvals`
        // so Main App opens the PIN/FaceID gate; otherwise open the home dashboard (`clawbridge://approvals` or root).
        let targetRoute: DeepLinkRoute = .openApprovalsDashboard
        let tapURL = targetRoute.toURL() ?? URL(string: "clawbridge://approvals")!

        return ClawBridgeWidgetPresentation(
            modeBadge: conn.connectionMode.displayLabel,
            modeSymbolName: (conn.connectionMode == .lan) ? "wifi" : "globe",
            statusHeadline: conn.statusHeadline,
            isDesktopOnline: conn.isConnected && conn.isPaired && conn.desktopOnline,
            pendingTotalCount: totalPending,
            pendingHighRiskCount: highPending,
            codexSummary: codexText,
            dshSummary: dshText,
            geminiSummary: geminiText,
            claudeSummary: claudeText,
            isQuotaStale: stale,
            widgetTapURL: tapURL
        )
    }
}
