import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

// MARK: - 1:1 Session List Presentation Engine (Aligned with Android SessionListPresentation.kt)

public enum UISessionViewMode: String, CaseIterable, Sendable {
    case time = "TIME"
    case project = "PROJECT"
}

public enum UISessionStatusFilter: String, CaseIterable, Sendable {
    case all = "ALL"
    case running = "RUNNING"
    case waiting = "WAITING"
    case done = "DONE"
}

public enum UISessionHeaderKind: Sendable, Equatable {
    case pinned
    case running
    case time
}

public struct UISessionDisplayModel: Identifiable, Sendable, Equatable {
    public var id: String { "\(raw.source):\(raw.id)" }
    public let raw: UISessionSummary
    public let displayTitle: String
    public let previewText: String
    public let projectLabel: String
    public let modelTag: String
    public let originalIdHint: String
    public let searchCorpusLower: String
}

public enum UISessionListEntry: Identifiable, Sendable, Equatable {
    case sectionHeader(key: String, title: String, count: Int, kind: UISessionHeaderKind)
    case projectHeader(key: String, projectName: String, count: Int, hasActive: Bool, expanded: Bool)
    case sessionRow(key: String, model: UISessionDisplayModel, isPinned: Bool, showProjectInline: Bool, showBottomDivider: Bool)

    public var id: String {
        switch self {
        case .sectionHeader(let key, _, _, _): return key
        case .projectHeader(let key, _, _, _, _): return key
        case .sessionRow(let key, _, _, _, _): return key
        }
    }
}

public enum UISessionListBuilder {
    private static let genericPlaceholderProjects: Set<String> = [
        "未分组对话", "未分组项目", "默认项目", "默认工作区", "Codex", "Codex CLI", "Antigravity", "DSH", "DeepSeek Harness",
    ]

    public static func cleanCompactText(_ raw: String) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var s = raw.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let range = s.range(of: #"^(#+\s+|[-*>+]+\s+|\*{1,3}|_{1,2})"#, options: .regularExpression) {
            s.removeSubrange(range)
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    public static func isMeaningfulProject(_ project: String) -> Bool {
        let p = project.trimmingCharacters(in: .whitespacesAndNewlines)
        return !p.isEmpty && !genericPlaceholderProjects.contains(p)
    }

    public static func buildDisplayModel(_ item: UISessionSummary) -> UISessionDisplayModel {
        let rawTitleClean = cleanCompactText(item.title)
        var rawPreview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)

        var extractedModel = ""
        if let bracketRange = rawPreview.range(of: #"^\[([A-Za-z0-9._:/-]+)\]\s*"#, options: .regularExpression) {
            let prefix = String(rawPreview[bracketRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            extractedModel = String(prefix.dropFirst().dropLast())
            rawPreview.removeSubrange(bracketRange)
        }

        let cleanPreview = cleanCompactText(rawPreview)
        let rawModel = !item.currentModelLabel.isEmpty
            ? item.currentModelLabel
            : (!item.currentModelId.isEmpty ? item.currentModelId : extractedModel)
        let modelTag = rawModel
            .replacingOccurrences(of: " (Medium)", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " (High)", with: " High", options: .caseInsensitive)
            .replacingOccurrences(of: " (Low)", with: " Low", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let projectLabel = item.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "未分组项目"
            : item.project.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortId = String(item.id.prefix(8))

        let isGenericId = rawTitleClean.isEmpty
            || rawTitleClean.range(of: #"^(Codex|DSH|Antigravity)\s*会话\s*(session-)?[0-9a-fA-F-]*$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || rawTitleClean == "未命名会话"
            || rawTitleClean.range(of: #"^[0-9a-fA-F-]{6,}$"#, options: .regularExpression) != nil

        let previewMeaningful = !cleanPreview.isEmpty
            && cleanPreview != "Codex 会话"
            && cleanPreview != "Codex 会话记录"
            && cleanPreview != "DSH 会话就绪"
            && cleanPreview.range(of: #"^共\s*\d+\s*步$"#, options: .regularExpression) == nil

        let displayTitle: String
        let originalIdHint: String
        var previewConsumed = false

        if isGenericId {
            originalIdHint = "#\(shortId)"
            if previewMeaningful {
                previewConsumed = true
                displayTitle = cleanPreview.count <= 22 ? cleanPreview : "\(cleanPreview.prefix(22))…"
            } else if isMeaningfulProject(projectLabel) {
                let engine = item.source == "codex" ? "Codex" : (item.source == "dsh" ? "DSH" : "Antigravity")
                displayTitle = "\(projectLabel) · \(engine) 对话"
            } else {
                let prefix = item.source == "codex" ? "Codex 对话" : (item.source == "dsh" ? "DSH 对话" : "未命名对话")
                displayTitle = "\(prefix) · \(shortId)"
            }
        } else {
            originalIdHint = ""
            displayTitle = rawTitleClean
        }

        let basePreview: String
        if previewConsumed {
            let promoted = displayTitle.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            basePreview = cleanPreview.hasPrefix(promoted)
                ? String(cleanPreview.dropFirst(promoted.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ：:，,。；;-—"))
                : ""
        } else if previewMeaningful && cleanPreview.lowercased() != displayTitle.lowercased() {
            basePreview = cleanPreview
        } else {
            var meta: [String] = []
            if item.stepCount > 0 { meta.append("\(item.stepCount) 步") }
            if item.subagentCount > 0 { meta.append("子代理 \(item.subagentCount)") }
            basePreview = meta.joined(separator: " · ")
        }

        var finalPreview = basePreview
        if !originalIdHint.isEmpty {
            finalPreview = finalPreview.isEmpty ? originalIdHint : "\(finalPreview) · \(originalIdHint)"
        }

        var corpus = "\(item.title) \(displayTitle) \(item.project) \(item.workspacePath) \(item.preview) \(modelTag) \(item.currentModelId) \(item.currentModelLabel) \(item.id) \(item.source)"
        if item.source == "antigravity" { corpus += " agy" }
        if item.source == "dsh" { corpus += " deepseek" }

        return UISessionDisplayModel(
            raw: item,
            displayTitle: displayTitle,
            previewText: finalPreview,
            projectLabel: projectLabel,
            modelTag: modelTag,
            originalIdHint: originalIdHint,
            searchCorpusLower: corpus.lowercased()
        )
    }

    public static func matchesFilters(
        model: UISessionDisplayModel,
        sourceFilter: String,
        statusFilter: UISessionStatusFilter,
        query: String
    ) -> Bool {
        if sourceFilter != "all" && model.raw.source != sourceFilter {
            return false
        }
        let st = model.raw.status
        switch statusFilter {
        case .all: break
        case .running: if st != "running" { return false }
        case .waiting: if st != "waiting_approval" { return false }
        case .done: if st == "running" || st == "waiting_approval" { return false }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        return tokens.allSatisfy { model.searchCorpusLower.contains($0) }
    }

    private static func priorityRank(_ status: String) -> Int {
        switch status {
        case "running": return 0
        case "waiting_approval": return 1
        case "error": return 2
        default: return 3
        }
    }

    private static func compareActiveFirst(_ a: UISessionDisplayModel, _ b: UISessionDisplayModel) -> Bool {
        let pa = priorityRank(a.raw.status)
        let pb = priorityRank(b.raw.status)
        if pa != pb { return pa < pb }
        return a.raw.updatedAt > b.raw.updatedAt
    }

    public static func formatCompactTime(_ tsMs: Int64, nowMs: Int64) -> String {
        guard tsMs > 0 else { return "" }
        let cal = Calendar.current
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowMs) / 1000.0)
        let startOfToday = Int64(cal.startOfDay(for: nowDate).timeIntervalSince1970 * 1000.0)
        let startOfYesterday = startOfToday - 24 * 3600 * 1000

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        let targetDate = Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
        if tsMs >= startOfToday {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: targetDate)
        } else if tsMs >= startOfYesterday {
            return "昨天"
        } else {
            formatter.dateFormat = "MM-dd"
            return formatter.string(from: targetDate)
        }
    }

    public static func buildEntries(
        filtered: [UISessionDisplayModel],
        pinnedIds: Set<String>,
        viewMode: UISessionViewMode,
        expandedProjects: [String: Bool],
        searchActive: Bool,
        nowMs: Int64
    ) -> [UISessionListEntry] {
        guard !filtered.isEmpty else { return [] }
        var entries: [UISessionListEntry] = []

        let pinned = filtered.filter { pinnedIds.contains($0.raw.id) }.sorted(by: compareActiveFirst)
        let unpinned = filtered.filter { !pinnedIds.contains($0.raw.id) }

        if !pinned.isEmpty {
            entries.append(.sectionHeader(key: "hdr-pinned", title: "置顶", count: pinned.count, kind: .pinned))
            for (idx, m) in pinned.enumerated() {
                entries.append(.sessionRow(
                    key: "pin-\(m.raw.source)-\(m.raw.id)",
                    model: m,
                    isPinned: true,
                    showProjectInline: true,
                    showBottomDivider: idx < pinned.count - 1 || viewMode == .project
                ))
            }
        }

        if viewMode == .time {
            let active = unpinned.filter { $0.raw.status == "running" }.sorted { $0.raw.updatedAt > $1.raw.updatedAt }
            let rest = unpinned.filter { $0.raw.status != "running" }.sorted { $0.raw.updatedAt > $1.raw.updatedAt }

            if !active.isEmpty {
                entries.append(.sectionHeader(key: "hdr-running", title: "进行中", count: active.count, kind: .running))
                for (idx, m) in active.enumerated() {
                    entries.append(.sessionRow(
                        key: "run-\(m.raw.source)-\(m.raw.id)",
                        model: m,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: idx < active.count - 1
                    ))
                }
            }

            let cal = Calendar.current
            let startOfToday = Int64(cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(nowMs) / 1000.0)).timeIntervalSince1970 * 1000.0)
            let startOfYesterday = startOfToday - 24 * 3600 * 1000

            let buckets: [(id: String, label: String, items: [UISessionDisplayModel])] = [
                ("TODAY", "今天", rest.filter { $0.raw.updatedAt >= startOfToday }),
                ("YESTERDAY", "昨天", rest.filter { $0.raw.updatedAt >= startOfYesterday && $0.raw.updatedAt < startOfToday }),
                ("EARLIER", "更早", rest.filter { $0.raw.updatedAt < startOfYesterday }),
            ]
            for b in buckets where !b.items.isEmpty {
                entries.append(.sectionHeader(key: "hdr-time-\(b.id)", title: b.label, count: b.items.count, kind: .time))
                for (idx, m) in b.items.enumerated() {
                    entries.append(.sessionRow(
                        key: "t-\(b.id)-\(m.raw.source)-\(m.raw.id)",
                        model: m,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: idx < b.items.count - 1
                    ))
                }
            }
        } else {
            // PROJECT view: single-session projects render inline without wasting a collapsible header row!
            let grouped = Dictionary(grouping: unpinned, by: \.projectLabel)
                .map { (proj, list) -> (proj: String, items: [UISessionDisplayModel], hasRunning: Bool, hasWaiting: Bool, latestTs: Int64) in
                    let sorted = list.sorted(by: compareActiveFirst)
                    return (
                        proj: proj,
                        items: sorted,
                        hasRunning: sorted.contains { $0.raw.status == "running" },
                        hasWaiting: sorted.contains { $0.raw.status == "waiting_approval" },
                        latestTs: sorted.map(\.raw.updatedAt).max() ?? 0
                    )
                }
                .sorted { a, b in
                    if a.hasRunning != b.hasRunning { return a.hasRunning && !b.hasRunning }
                    if a.hasWaiting != b.hasWaiting { return a.hasWaiting && !b.hasWaiting }
                    return a.latestTs > b.latestTs
                }

            var multiGroupIndex = 0
            for (gIdx, bucket) in grouped.enumerated() {
                if bucket.items.count == 1, let single = bucket.items.first {
                    entries.append(.sessionRow(
                        key: "p1-\(single.raw.source)-\(single.raw.id)",
                        model: single,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: gIdx < grouped.count - 1
                    ))
                } else {
                    let defaultExpanded = searchActive || bucket.hasRunning || bucket.hasWaiting || multiGroupIndex < 3
                    let isExpanded = expandedProjects[bucket.proj] ?? defaultExpanded
                    multiGroupIndex += 1

                    entries.append(.projectHeader(
                        key: "hdr-proj-\(bucket.proj)",
                        projectName: bucket.proj,
                        count: bucket.items.count,
                        hasActive: bucket.hasRunning || bucket.hasWaiting,
                        expanded: isExpanded
                    ))
                    if isExpanded {
                        for (idx, m) in bucket.items.enumerated() {
                            entries.append(.sessionRow(
                                key: "pm-\(bucket.proj)-\(m.raw.source)-\(m.raw.id)",
                                model: m,
                                isPinned: false,
                                showProjectInline: false,
                                showBottomDivider: idx < bucket.items.count - 1
                            ))
                        }
                    }
                }
            }
        }
        return entries
    }
}

// MARK: - Tab 2: Sessions Center View

public struct SessionsCenterView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject public var viewModel: ClawBridgeUIViewModel

    @State private var searchQuery: String = ""
    @State private var sourceFilter: String = "all"
    @State private var statusFilter: UISessionStatusFilter = .all
    @State private var viewMode: UISessionViewMode = .time
    @State private var expandedProjects: [String: Bool] = [:]
    @State private var showCreateProjectSheet: Bool = false

    public init(viewModel: ClawBridgeUIViewModel) {
        self.viewModel = viewModel
    }

    private var effectiveProjectsRoot: String {
        if !viewModel.workspaceConfig.projectsRootDir.isEmpty {
            return viewModel.workspaceConfig.projectsRootDir
        }
        if !viewModel.appSettings.projectsRootDir.isEmpty {
            return viewModel.appSettings.projectsRootDir
        }
        if !viewModel.workspaceConfig.defaultDesktopDir.isEmpty {
            return viewModel.workspaceConfig.defaultDesktopDir
        }
        return "C:\\Users\\<用户>\\Desktop (C盘桌面)"
    }

    private var shortRootDisplay: String {
        let clean = effectiveProjectsRoot.trimmingCharacters(in: CharacterSet(charactersIn: "\\/"))
        let leaf = clean.components(separatedBy: CharacterSet(charactersIn: "\\/")).last ?? clean
        if clean.localizedCaseInsensitiveContains("Desktop") && clean.localizedCaseInsensitiveContains("Users") {
            return "C盘桌面 (\(leaf))"
        }
        return leaf.isEmpty ? clean : leaf
    }

    public var body: some View {
        let conn = viewModel.connState
        let isLanMode = conn.connectionMode == .lan
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let displayModels = viewModel.sessions.map(UISessionListBuilder.buildDisplayModel)
        let agyTotal = viewModel.sessions.filter { $0.source == "antigravity" }.count
        let codexTotal = viewModel.sessions.filter { $0.source == "codex" }.count
        let dshTotal = viewModel.sessions.filter { $0.source == "dsh" }.count

        let sourceScoped = sourceFilter == "all"
            ? displayModels
            : displayModels.filter { $0.raw.source == sourceFilter }
        let runningCount = sourceScoped.filter { $0.raw.status == "running" }.count
        let waitingCount = sourceScoped.filter { $0.raw.status == "waiting_approval" }.count
        let doneCount = sourceScoped.filter { $0.raw.status != "running" && $0.raw.status != "waiting_approval" }.count

        let filtered = displayModels.filter {
            UISessionListBuilder.matchesFilters(
                model: $0,
                sourceFilter: sourceFilter,
                statusFilter: statusFilter,
                query: searchQuery
            )
        }
        let entries = UISessionListBuilder.buildEntries(
            filtered: filtered,
            pinnedIds: viewModel.appSettings.pinnedSessionIds,
            viewMode: viewMode,
            expandedProjects: expandedProjects,
            searchActive: !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            nowMs: nowMs
        )
        let hasActiveFilters = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sourceFilter != "all"
            || statusFilter != .all

        VStack(spacing: 0) {
            // Connection status / LAN fallback strip
            if isLanMode && conn.socketStatus == .error {
                LanMismatchAndDiscoveryCard(
                    connState: conn,
                    onRetryDiscover: { viewModel.onPingOrReconnectHandler() },
                    onManualConnect: { host in viewModel.onConnectManualLanHandler(host) },
                    onSwitchToWan: { viewModel.onSwitchModeHandler(.wan) }
                )
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 8)
            } else if isLanMode && !conn.paired {
                LanPairingGuideCard(
                    connState: conn,
                    onSubmitLanPairCode: { code in viewModel.onSubmitPairCodeHandler(code) },
                    onManualConnect: { host in viewModel.onConnectManualLanHandler(host) }
                )
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 8)
            } else if !viewModel.desktopOnline {
                Text(
                    (isLanMode && conn.socketStatus == .connecting)
                        ? (conn.modeSwitchingHint ?? "正在扫描并连接局域网电脑...")
                        : (!conn.paired ? "尚未配对桌面桥，请先在首页输入 6 位配对码。" : "桌面桥当前离线：以下为最近同步缓存列表，写操作已锁定。")
                )
                .font(.system(size: 12))
                .foregroundStyle(palette.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(palette.warningBg)
                Divider().overlay(palette.warningBorder)
            }

            // Row 0: Workspace Root Hint + Gradient "新建项目" CTA
            HStack(spacing: 8) {
                Button {
                    viewModel.selectedTab = 2
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("工作区：\(shortRootDisplay)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    viewModel.onClearProjectErrorHandler()
                    if viewModel.antigravityModels.isEmpty || viewModel.codexModels.isEmpty || viewModel.dshModels.isEmpty {
                        viewModel.onRefreshModelsHandler(true)
                    }
                    showCreateProjectSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 13, weight: .semibold))
                        Text("新建项目")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(viewModel.desktopOnline ? palette.onPrimary : palette.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                viewModel.desktopOnline
                                    ? AnyShapeStyle(palette.primaryGradient)
                                    : AnyShapeStyle(palette.surfaceElevated)
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn_new_project")
            }
            .padding(.horizontal, ClawDimens.screenPadding)
            .padding(.top, 8)
            .padding(.bottom, 2)

            // Row 1: Instant Search Bar + Segmented View Mode (时间 | 项目)
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)

                    TextField("搜索标题、项目、模型或内容...", text: $searchQuery)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textPrimary)
                        .accessibilityIdentifier("session_search_input")

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("session_search_clear")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

                HStack(spacing: 2) {
                    viewModeTab(label: "时间", mode: .time, identifier: "view_mode_time")
                    viewModeTab(label: "项目", mode: .project, identifier: "view_mode_project")
                }
                .padding(2)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
            }
            .padding(.horizontal, ClawDimens.screenPadding)
            .padding(.vertical, 8)

            // Row 2: Source Filter Capsules (全部 / Antigravity / Codex / DSH)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ClawCompactFilterPill(
                        label: "全部 (\(viewModel.sessions.count))",
                        selected: sourceFilter == "all",
                        identifier: "filter_source_all"
                    ) { sourceFilter = "all" }
                    ClawCompactFilterPill(
                        label: "Antigravity (\(agyTotal))",
                        selected: sourceFilter == "antigravity",
                        identifier: "filter_source_agy"
                    ) { sourceFilter = "antigravity" }
                    ClawCompactFilterPill(
                        label: "Codex (\(codexTotal))",
                        selected: sourceFilter == "codex",
                        identifier: "filter_source_codex"
                    ) { sourceFilter = "codex" }
                    ClawCompactFilterPill(
                        label: "DSH (\(dshTotal))",
                        selected: sourceFilter == "dsh",
                        identifier: "filter_source_dsh"
                    ) { sourceFilter = "dsh" }
                }
                .padding(.horizontal, ClawDimens.screenPadding)
            }

            // Row 3: Status Filter Capsules (全部状态 / 进行中 / 待确认 / 已完成)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ClawCompactFilterPill(
                        label: "全部状态",
                        selected: statusFilter == .all,
                        subtle: true,
                        identifier: "filter_status_all"
                    ) { statusFilter = .all }
                    ClawCompactFilterPill(
                        label: runningCount > 0 ? "进行中 \(runningCount)" : "进行中",
                        selected: statusFilter == .running,
                        dotColor: runningCount > 0 ? palette.success : nil,
                        subtle: true,
                        identifier: "filter_status_running"
                    ) { statusFilter = .running }
                    ClawCompactFilterPill(
                        label: waitingCount > 0 ? "待确认 \(waitingCount)" : "待确认",
                        selected: statusFilter == .waiting,
                        dotColor: waitingCount > 0 ? palette.warning : nil,
                        subtle: true,
                        identifier: "filter_status_waiting"
                    ) { statusFilter = .waiting }
                    ClawCompactFilterPill(
                        label: "已完成 \(doneCount)",
                        selected: statusFilter == .done,
                        subtle: true,
                        identifier: "filter_status_done"
                    ) { statusFilter = .done }
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 6)
            }

            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack {
                    Text("匹配 \(filtered.count) / \(viewModel.sessions.count) 个会话")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Button("重置筛选") {
                        searchQuery = ""
                        sourceFilter = "all"
                        statusFilter = .all
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 5)
                .background(palette.surface.opacity(0.6))
            }

            Divider().overlay(palette.border)

            // Sessions Lazy List or Empty State
            if entries.isEmpty {
                VStack(spacing: 10) {
                    Text(hasActiveFilters ? "未找到匹配的会话" : "暂无会话数据")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(
                        hasActiveFilters
                            ? "试试换个关键词（支持标题、项目、模型或预览内容），或清除当前筛选条件"
                            : "请确认桌面桥在线后点击刷新同步会话"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textMuted)
                    .multilineTextAlignment(.center)

                    Button {
                        if hasActiveFilters {
                            searchQuery = ""
                            sourceFilter = "all"
                            statusFilter = .all
                        } else {
                            viewModel.onRefreshSessionsHandler()
                        }
                    } label: {
                        Text(hasActiveFilters ? "清空搜索与筛选" : "刷新会话列表")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .sectionHeader(_, let title, let count, let kind):
                                sectionHeaderRow(title: title, count: count, kind: kind)
                            case .projectHeader(_, let projectName, let count, let hasActive, let expanded):
                                collapsibleProjectHeaderRow(
                                    projectName: projectName,
                                    count: count,
                                    hasActive: hasActive,
                                    expanded: expanded
                                ) {
                                    expandedProjects[projectName] = !expanded
                                }
                            case .sessionRow(_, let model, let isPinned, let showProjInline, let showDivider):
                                CompactSessionRowView(
                                    model: model,
                                    isPinned: isPinned,
                                    draftText: viewModel.sessionDrafts[model.raw.id] ?? "",
                                    showProjectInline: showProjInline,
                                    showBottomDivider: showDivider,
                                    nowMs: nowMs,
                                    onTap: { viewModel.onOpenSessionHandler(model.raw) },
                                    onTogglePin: { viewModel.onTogglePinSessionHandler(model.raw.id) }
                                )
                            }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 20)
                }
                .accessibilityIdentifier("sessions_lazy_list")
            }
        }
        .onChange(of: viewModel.projectCreation.lastCreatedSessionId) { newId in
            if !viewModel.projectCreation.creating,
               viewModel.projectCreation.error == nil,
               let newId, !newId.isEmpty {
                showCreateProjectSheet = false
            }
        }
        .sheet(isPresented: $showCreateProjectSheet) {
            CreateProjectSheet(
                desktopOnline: viewModel.desktopOnline,
                effectiveProjectsRoot: effectiveProjectsRoot,
                projectCreation: viewModel.projectCreation,
                antigravityModels: viewModel.antigravityModels,
                codexModels: viewModel.codexModels,
                dshModels: viewModel.dshModels,
                onOpenSettings: {
                    showCreateProjectSheet = false
                    viewModel.selectedTab = 2
                },
                onConfirmCreate: { name, src, modelId, modelLabel, prompt in
                    viewModel.onCreateProjectHandler(name, src, modelId, modelLabel, prompt)
                },
                onDismiss: {
                    viewModel.onClearProjectErrorHandler()
                    showCreateProjectSheet = false
                }
            )
            .environment(\.clawPalette, palette)
        }
    }

    @ViewBuilder
    private func viewModeTab(label: String, mode: UISessionViewMode, identifier: String) -> some View {
        let selected = viewMode == mode
        Button {
            viewMode = mode
        } label: {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.onPrimary : palette.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? palette.primary : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func sectionHeaderRow(title: String, count: Int, kind: UISessionHeaderKind) -> some View {
        HStack(spacing: 6) {
            switch kind {
            case .pinned:
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.accent)
            case .running:
                ClawPulsingDot(color: palette.success, size: 7)
            case .time:
                EmptyView()
            }
            Text("\(title) · \(count)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(kind == .running ? palette.success : palette.textMuted)
            Spacer()
        }
        .padding(.horizontal, ClawDimens.screenPadding)
        .padding(.vertical, 6)
        .background(palette.canvas)
    }

    @ViewBuilder
    private func collapsibleProjectHeaderRow(
        projectName: String,
        count: Int,
        hasActive: Bool,
        expanded: Bool,
        onToggle: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(hasActive ? palette.accent : palette.textMuted)
                    Text(projectName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(palette.surfaceElevated))
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 8)
                .background(palette.surface.opacity(0.55))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("project_group_\(projectName)")

            Divider().overlay(palette.border.opacity(0.5))
        }
    }
}

public struct CompactSessionRowView: View {
    @Environment(\.clawPalette) private var palette
    public let model: UISessionDisplayModel
    public let isPinned: Bool
    public let draftText: String
    public let showProjectInline: Bool
    public let showBottomDivider: Bool
    public let nowMs: Int64
    public let onTap: () -> Void
    public let onTogglePin: () -> Void

    public var body: some View {
        let item = model.raw
        let isRunning = item.status == "running"
        let isWaiting = item.status == "waiting_approval"
        let isError = item.status == "error"

        let rowBg: Color = {
            if isRunning { return palette.runningRowBg }
            if isWaiting { return palette.warningBg }
            return .clear
        }()
        let stripeColor: Color = {
            if isRunning { return palette.success }
            if isWaiting { return palette.warning }
            if isError { return palette.error }
            return .clear
        }()

        let showProjChip = showProjectInline
            && UISessionListBuilder.isMeaningfulProject(model.projectLabel)
            && !model.displayTitle.localizedCaseInsensitiveContains(model.projectLabel)

        let previewLine: String = {
            var out = model.previewText
            if showProjChip && !out.localizedCaseInsensitiveContains(model.projectLabel) {
                out = out.isEmpty ? model.projectLabel : "\(out) · \(model.projectLabel)"
            }
            return out
        }()
        let cleanDraft = draftText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(spacing: 0) {
            Button(action: onTap) {
                ZStack(alignment: .leading) {
                    if stripeColor != .clear {
                        Rectangle()
                            .fill(stripeColor)
                            .frame(width: 3, height: 42)
                    }

                    HStack(spacing: 10) {
                        ClawSourceBadge(source: item.source, compact: true)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                }
                                Text(model.displayTitle)
                                    .font(.system(size: 14.5, weight: (isRunning || isWaiting) ? .semibold : .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                            }

                            HStack(spacing: 5) {
                                if !model.modelTag.isEmpty {
                                    Text(model.modelTag)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 112)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(palette.surfaceElevated))
                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(palette.borderStrong, lineWidth: 0.5))
                                }

                                if !cleanDraft.isEmpty {
                                    Text("[草稿] \(cleanDraft)")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.warning)
                                        .lineLimit(1)
                                } else if !previewLine.isEmpty {
                                    Text(previewLine)
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer(minLength: 4)

                        VStack(alignment: .trailing, spacing: 5) {
                            Text(UISessionListBuilder.formatCompactTime(item.updatedAt, nowMs: nowMs))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textMuted)
                                .lineLimit(1)

                            if isRunning {
                                HStack(spacing: 4) {
                                    ClawPulsingDot(color: palette.success, size: 7)
                                    Text("进行中")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.success)
                                }
                            } else if isWaiting {
                                HStack(spacing: 4) {
                                    Circle().fill(palette.warning).frame(width: 7, height: 7)
                                    Text("待确认")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.warning)
                                }
                            } else if isError {
                                HStack(spacing: 4) {
                                    Circle().fill(palette.error).frame(width: 7, height: 7)
                                    Text("异常")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.error)
                                }
                            } else {
                                Circle()
                                    .fill(palette.textMuted.opacity(0.45))
                                    .frame(width: 6, height: 6)
                            }
                        }
                    }
                    .padding(.horizontal, ClawDimens.screenPadding)
                    .padding(.vertical, 10)
                }
                .background(rowBg)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    onTogglePin()
                } label: {
                    Label(isPinned ? "取消置顶" : "置顶会话", systemImage: isPinned ? "pin.slash" : "pin.fill")
                }
                Button {
                    onTap()
                } label: {
                    Label("打开会话", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .accessibilityIdentifier("session_row_\(item.source)_\(item.id)")

            if showBottomDivider {
                Divider()
                    .overlay(palette.border.opacity(0.7))
                    .padding(.leading, 66)
                    .padding(.trailing, ClawDimens.screenPadding)
            }
        }
    }
}

// MARK: - Create Project Sheet (3-Engine + Windows Reserved Name Validation)

public struct CreateProjectSheet: View {
    @Environment(\.clawPalette) private var palette
    public let desktopOnline: Bool
    public let effectiveProjectsRoot: String
    public let projectCreation: UIProjectCreationSnapshot
    public let antigravityModels: [UIModelOption]
    public let codexModels: [UIModelOption]
    public let dshModels: [UIModelOption]
    public let onOpenSettings: () -> Void
    public let onConfirmCreate: (String, String, String, String, String) -> Void
    public let onDismiss: () -> Void

    @State private var folderName: String = ""
    @State private var selectedSource: String = "antigravity"
    @State private var selectedModelId: String = ""
    @State private var selectedModelLabel: String = ""
    @State private var initialPrompt: String = ""
    @State private var localValidationError: String?

    private static let windowsReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    private var activeModelList: [UIModelOption] {
        switch selectedSource {
        case "codex": return codexModels
        case "dsh": return dshModels
        default: return antigravityModels
        }
    }

    private var cleanFolder: String {
        folderName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    private var previewFullPath: String {
        let base = effectiveProjectsRoot.trimmingCharacters(in: CharacterSet(charactersIn: "\\/"))
        let sep = base.contains("/") ? "/" : "\\"
        return cleanFolder.isEmpty ? "\(base)\(sep)<新文件夹名>" : "\(base)\(sep)\(cleanFolder)"
    }

    private func validateFolderName(_ name: String) -> String? {
        if name.isEmpty { return "请输入项目文件夹名称" }
        if name == "." || name == ".." { return "文件夹名称不合法" }
        if name.count > 80 { return "文件夹名称不能超过 80 个字符" }
        if name.range(of: #"[<>:"/\\|?*\x00-\x1F]"#, options: .regularExpression) != nil {
            return "文件夹名不能包含 \\ / : * ? \" < > | 等特殊符号"
        }
        let stem = name.split(separator: ".").first.map(String.init)?.uppercased() ?? name.uppercased()
        if Self.windowsReservedNames.contains(stem) {
            return "「\(name)」是 Windows 系统保留设备名，请更换其他项目名"
        }
        return nil
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("在电脑新建 Project")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .disabled(projectCreation.creating)
                }

                // Engine Switcher: Antigravity | Codex | DSH
                HStack(spacing: 8) {
                    ForEach([("antigravity", "Antigravity"), ("codex", "Codex"), ("dsh", "DSH")], id: \.0) { srcKey, srcTitle in
                        let active = selectedSource == srcKey
                        Button {
                            selectedSource = srcKey
                            selectedModelId = ""
                            selectedModelLabel = ""
                        } label: {
                            Text(srcTitle)
                                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? palette.onPrimary : palette.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                        .fill(active ? palette.primary : palette.surfaceElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                        .strokeBorder(active ? palette.primary : palette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(projectCreation.creating)
                        .accessibilityIdentifier("new_proj_source_\(srcKey)")
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("自定义项目文件夹名")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                    TextField("例如：校园跑腿小程序 / ai-agent-demo", text: Binding(
                        get: { folderName },
                        set: {
                            folderName = String($0.prefix(80))
                            localValidationError = nil
                        }
                    ))
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.borderStrong, lineWidth: 1))
                    .disabled(projectCreation.creating)
                    .accessibilityIdentifier("new_proj_name_input")
                }

                // Live Desktop Path Preview
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("电脑创建路径（默认 C 盘桌面）")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                        Button("去设置更改目录", action: onOpenSettings)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .buttonStyle(.plain)
                            .disabled(projectCreation.creating)
                    }
                    Text(previewFullPath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.canvas))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))

                // Optional Initial Model Pills
                if !activeModelList.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("初始任务模型（可选）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ClawCompactFilterPill(
                                    label: "默认模型",
                                    selected: selectedModelId.isEmpty
                                ) {
                                    selectedModelId = ""
                                    selectedModelLabel = ""
                                }
                                ForEach(activeModelList.prefix(10)) { m in
                                    ClawCompactFilterPill(
                                        label: m.label,
                                        selected: selectedModelId == m.modelId
                                    ) {
                                        selectedModelId = m.modelId
                                        selectedModelLabel = m.label
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("首条开发指令（可选，留空仅创建空项目）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                    TextField("例如：初始化一个现代化的 SwiftUI / Vue3 项目结构...", text: $initialPrompt, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                        .disabled(projectCreation.creating)
                        .accessibilityIdentifier("new_proj_prompt_input")
                }

                if let displayError = localValidationError ?? projectCreation.error, !displayError.isEmpty {
                    Text(displayError)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.errorBg))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.errorBorder, lineWidth: 1))
                }

                if !desktopOnline {
                    Text("提示：桌面桥当前离线，请先恢复连接后再新建项目。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                }

                HStack(spacing: 8) {
                    Button(action: onDismiss) {
                        Text("取消")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(projectCreation.creating)

                    Button {
                        if let err = validateFolderName(cleanFolder) {
                            localValidationError = err
                        } else {
                            localValidationError = nil
                            onConfirmCreate(
                                cleanFolder,
                                selectedSource,
                                selectedModelId,
                                selectedModelLabel,
                                initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if projectCreation.creating {
                                ProgressView().tint(palette.onPrimary)
                                Text("正在电脑创建...")
                                    .font(.system(size: 13, weight: .semibold))
                            } else {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .bold))
                                Text("创建并进入对话")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .foregroundStyle(desktopOnline ? palette.onPrimary : palette.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                .fill(desktopOnline ? palette.primary : palette.surfaceElevated)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!desktopOnline || projectCreation.creating)
                    .accessibilityIdentifier("new_proj_confirm_btn")
                }
            }
            .padding(16)
        }
        .background(palette.surface.ignoresSafeArea())
        .accessibilityIdentifier("create_project_dialog")
    }
}
