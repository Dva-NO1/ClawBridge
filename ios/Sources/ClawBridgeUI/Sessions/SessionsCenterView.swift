import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeCore

// MARK: - 1:1 Session List Presentation Adapter (Delegates 100% to ClawBridgeCore.SessionListPresentation)

public enum UISessionViewMode: String, CaseIterable, Sendable {
    case time = "TIME"
    case project = "PROJECT"

    fileprivate var coreValue: SessionViewMode {
        switch self {
        case .time: return .time
        case .project: return .project
        }
    }
}

public enum UISessionStatusFilter: String, CaseIterable, Sendable {
    case all = "ALL"
    case running = "RUNNING"
    case waiting = "WAITING"
    case done = "DONE"

    fileprivate var coreValue: SessionStatusFilter {
        switch self {
        case .all: return .all
        case .running: return .running
        case .waiting: return .waiting
        case .done: return .done
        }
    }
}

public enum UISessionHeaderKind: Sendable, Equatable {
    case pinned
    case running
    case time

    fileprivate init(coreKind: SessionHeaderKind) {
        switch coreKind {
        case .pinned: self = .pinned
        case .running: self = .running
        case .time: self = .time
        }
    }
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

    public init(
        raw: UISessionSummary,
        displayTitle: String,
        previewText: String,
        projectLabel: String,
        modelTag: String,
        originalIdHint: String,
        searchCorpusLower: String
    ) {
        self.raw = raw
        self.displayTitle = displayTitle
        self.previewText = previewText
        self.projectLabel = projectLabel
        self.modelTag = modelTag
        self.originalIdHint = originalIdHint
        self.searchCorpusLower = searchCorpusLower
    }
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

private extension UISessionSummary {
    func toProtocolSummary() -> SessionSummary {
        SessionSummary(
            id: id,
            source: source,
            title: title,
            project: project,
            workspacePath: workspacePath,
            preview: preview,
            status: status,
            stepCount: stepCount,
            subagentCount: subagentCount,
            runningSubagentCount: runningSubagentCount,
            updatedAt: updatedAt,
            currentModelId: currentModelId,
            currentModelLabel: currentModelLabel
        )
    }
}

private extension UISessionDisplayModel {
    func toCoreModel() -> SessionDisplayModel {
        SessionDisplayModel(
            raw: raw.toProtocolSummary(),
            displayTitle: displayTitle,
            previewText: previewText,
            projectLabel: projectLabel,
            modelTag: modelTag,
            originalIdHint: originalIdHint,
            isGenericIdTranslated: !originalIdHint.isEmpty,
            searchCorpusLower: searchCorpusLower
        )
    }
}

public enum UISessionListBuilder {
    public static func cleanCompactText(_ raw: String) -> String {
        SessionListPresentation.cleanCompactText(raw)
    }

    public static func isMeaningfulProject(_ project: String) -> Bool {
        SessionListPresentation.isMeaningfulProject(project)
    }

    public static func formatWorkspaceRootDisplay(_ effectiveProjectsRoot: String) -> String {
        SessionListPresentation.formatWorkspaceRootDisplay(effectiveProjectsRoot)
    }

    public static func buildDisplayModel(_ item: UISessionSummary) -> UISessionDisplayModel {
        let core = SessionListPresentation.buildSessionDisplayModel(item.toProtocolSummary())
        return UISessionDisplayModel(
            raw: item,
            displayTitle: core.displayTitle,
            previewText: core.previewText,
            projectLabel: core.projectLabel,
            modelTag: core.modelTag,
            originalIdHint: core.originalIdHint,
            searchCorpusLower: core.searchCorpusLower
        )
    }

    public static func formatRowSubtitle(
        model: UISessionDisplayModel,
        draftText: String,
        showProjectInline: Bool
    ) -> (text: String, isDraft: Bool) {
        SessionListPresentation.formatRowSubtitle(
            model: model.toCoreModel(),
            draftText: draftText,
            showProjectInline: showProjectInline
        )
    }

    public static func matchesFilters(
        model: UISessionDisplayModel,
        sourceFilter: String,
        statusFilter: UISessionStatusFilter,
        query: String
    ) -> Bool {
        SessionListPresentation.matchesSessionFilters(
            model: model.toCoreModel(),
            sourceFilter: sourceFilter,
            statusFilter: statusFilter.coreValue,
            query: query
        )
    }

    public static func formatCompactTime(_ tsMs: Int64, nowMs: Int64) -> String {
        SessionListPresentation.formatCompactSessionTime(tsMs: tsMs, nowMs: nowMs)
    }

    public static func computeDesktopSoftwareStats(
        from sessions: [UISessionSummary]
    ) -> (antigravity: DesktopSoftwareStat, codex: DesktopSoftwareStat, dsh: DesktopSoftwareStat) {
        SessionListPresentation.computeDesktopSoftwareStats(from: sessions.map { $0.toProtocolSummary() })
    }

    public static func projectClientSources(from models: [UISessionDisplayModel]) -> [String: [String]] {
        SessionListPresentation.projectClientSources(from: models.map { $0.toCoreModel() })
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
        let uiById = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let coreEntries = SessionListPresentation.buildSessionListEntries(
            filtered: filtered.map { $0.toCoreModel() },
            pinnedIds: pinnedIds,
            viewMode: viewMode.coreValue,
            expandedProjects: expandedProjects,
            searchActive: searchActive,
            nowMs: nowMs
        )
        return coreEntries.compactMap { entry in
            switch entry {
            case let .sectionHeader(key, title, count, kind):
                return .sectionHeader(
                    key: key,
                    title: title,
                    count: count,
                    kind: UISessionHeaderKind(coreKind: kind)
                )
            case let .collapsibleProjectHeader(key, projectName, count, hasActive, expanded):
                return .projectHeader(
                    key: key,
                    projectName: projectName,
                    count: count,
                    hasActive: hasActive,
                    expanded: expanded
                )
            case let .sessionRow(key, coreModel, isPinned, showProjectInline, showBottomDivider):
                guard let uiModel = uiById[coreModel.id] else { return nil }
                return .sessionRow(
                    key: key,
                    model: uiModel,
                    isPinned: isPinned,
                    showProjectInline: showProjectInline,
                    showBottomDivider: showBottomDivider
                )
            }
        }
    }
}

// MARK: - Tab 2: Sessions Center View (Android v2.3.5 Full Parity)

public struct SessionsCenterView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject public var viewModel: ClawBridgeUIViewModel

    @State private var searchQuery: String = ""
    @State private var sourceFilter: String = "all"
    @State private var statusFilter: UISessionStatusFilter = .all
    @State private var viewMode: UISessionViewMode = .time
    @State private var expandedProjects: [String: Bool] = [:]
    @State private var showCreateProjectSheet: Bool = false
    @State private var inspectingSession: UISessionDisplayModel? = nil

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

    public var body: some View {
        let conn = viewModel.connState
        let isLanMode = conn.connectionMode == .lan
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let displayModels = viewModel.sessions.map(UISessionListBuilder.buildDisplayModel)
        let softwareStats = UISessionListBuilder.computeDesktopSoftwareStats(from: viewModel.sessions)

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
        let projectSourcesByName = UISessionListBuilder.projectClientSources(from: filtered)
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

            // Row 0: Compact Workspace Root Strip + Quick "新建项目" CTA
            SessionsWorkspaceBar(
                effectiveProjectsRoot: effectiveProjectsRoot,
                canCreateOnline: viewModel.desktopOnline,
                onOpenSettings: { viewModel.selectedTab = 2 },
                onNewProjectClick: {
                    viewModel.onClearProjectErrorHandler()
                    if viewModel.antigravityModels.isEmpty || viewModel.codexModels.isEmpty || viewModel.dshModels.isEmpty {
                        viewModel.onRefreshModelsHandler(true)
                    }
                    showCreateProjectSheet = true
                }
            )

            // Tier 1 HERO: 3-Column Equal-Geometry Desktop Software Switcher (反重力 / Codex / DSH)
            DesktopSoftwareSelectorBlock(
                totalSessions: viewModel.sessions.count,
                agyStat: softwareStats.antigravity,
                codexStat: softwareStats.codex,
                dshStat: softwareStats.dsh,
                selectedSource: sourceFilter,
                onSelectSource: { sourceFilter = $0 }
            )

            // Row 2: Instant Search Bar + Segmented View Switcher (时间 | 项目)
            SessionsSearchAndViewBar(
                searchQuery: $searchQuery,
                viewMode: viewMode,
                onSelectViewMode: { viewMode = $0 }
            )

            // Tier 2 SECONDARY: Flat Borderless Inline Underline Status Tabs
            SessionsStatusFilterStrip(
                statusFilter: statusFilter,
                selectedSource: sourceFilter,
                runningCount: runningCount,
                waitingCount: waitingCount,
                doneCount: doneCount,
                onSelectStatus: { statusFilter = $0 }
            )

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

            // Sessions Lazy List or Empty State (Both support native pull-to-refresh)
            if entries.isEmpty {
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 10) {
                            Text(hasActiveFilters ? "未找到匹配的会话" : "暂无会话数据")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text(
                                hasActiveFilters
                                    ? "试试换个关键词（支持标题、项目、模型或预览内容），或清除当前筛选条件"
                                    : "请确认桌面桥在线后下拉或点击刷新同步会话"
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
                                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.surfaceElevated))
                                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 32)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .refreshable {
                        await MainActor.run {
                            viewModel.onRefreshSessionsHandler()
                        }
                    }
                }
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
                                    clientSources: projectSourcesByName[projectName] ?? [],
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
                                    onTogglePin: { viewModel.onTogglePinSessionHandler(model.raw.id) },
                                    onInspectMetadata: { inspectingSession = model }
                                )
                            }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 20)
                }
                .refreshable {
                    await MainActor.run {
                        viewModel.onRefreshSessionsHandler()
                    }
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
        .sheet(item: $inspectingSession) { target in
            let targetPinned = viewModel.appSettings.pinnedSessionIds.contains(target.raw.id)
            SessionMetadataSheet(
                model: target,
                isPinned: targetPinned,
                onTogglePin: {
                    viewModel.onTogglePinSessionHandler(target.raw.id)
                    inspectingSession = nil
                },
                onOpenSession: {
                    let raw = target.raw
                    inspectingSession = nil
                    viewModel.onOpenSessionHandler(raw)
                },
                onDismiss: {
                    inspectingSession = nil
                }
            )
            .environment(\.clawPalette, palette)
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
        clientSources: [String],
        count: Int,
        hasActive: Bool,
        expanded: Bool,
        onToggle: @escaping () -> Void
    ) -> some View {
        let resolvedSources = clientSources.isEmpty ? ["all"] : clientSources

        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    // Official per-project client brand icon(s) (Antigravity / Codex / DSH Shark)
                    HStack(spacing: 3) {
                        ForEach(resolvedSources, id: \.self) { src in
                            let kind = ClientBrandKind(source: src)
                            ZStack {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(kind?.badgeBackground(in: palette) ?? palette.surfaceElevated)
                                ClientBrandIconView(source: src, size: 12)
                            }
                            .frame(width: 19, height: 19)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        kind.map { palette.isDark ? $0.badgeBorder(in: palette) : $0.badgeText(in: palette).opacity(0.32) } ?? palette.border,
                                        lineWidth: 0.75
                                    )
                            )
                        }
                    }

                    Text(projectName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if hasActive {
                        ClawPulsingDot(color: palette.success, size: 6)
                    }

                    Spacer(minLength: 4)

                    Text("\(count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(palette.surfaceElevated))
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 7.5)
                .background(palette.surface.opacity(0.55))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("project_group_\(projectName)")

            Divider().overlay(palette.border.opacity(0.5))
        }
    }
}

// MARK: - Sessions Header Components (1:1 Aligned with Android SessionsHeaderComponents.kt v2.3.5)

/// Row 0: Compact Workspace Root Strip + Quick "新建项目" CTA.
private struct SessionsWorkspaceBar: View {
    @Environment(\.clawPalette) private var palette
    let effectiveProjectsRoot: String
    let canCreateOnline: Bool
    let onOpenSettings: () -> Void
    let onNewProjectClick: () -> Void

    var body: some View {
        let shortRootDisplay = SessionListPresentation.formatWorkspaceRootDisplay(effectiveProjectsRoot)

        HStack(spacing: 8) {
            Button(action: onOpenSettings) {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("工作区：\(shortRootDisplay)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Button(action: onNewProjectClick) {
                HStack(spacing: 4) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("新建项目")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(canCreateOnline ? palette.onPrimary : palette.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            canCreateOnline
                                ? AnyShapeStyle(palette.primaryGradient)
                                : AnyShapeStyle(palette.surfaceElevated)
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_new_project")
        }
        .padding(.horizontal, ClawDimens.screenPadding)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// Tier 1 HERO: Primary Desktop Software Switcher (反重力 Antigravity / Codex / DSH).
/// Guarantees equal 3-column width & height across 360–390pt iPhone widths with zero wrapping.
private struct DesktopSoftwareSelectorBlock: View {
    @Environment(\.clawPalette) private var palette
    let totalSessions: Int
    let agyStat: DesktopSoftwareStat
    let codexStat: DesktopSoftwareStat
    let dshStat: DesktopSoftwareStat
    let selectedSource: String
    let onSelectSource: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Section Header Row: "桌面软件" + "全部 (N)" capsule toggle
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                    Text("桌面软件")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                AllSourcesToggleCapsule(
                    totalSessions: totalSessions,
                    selected: selectedSource == "all",
                    onClick: { onSelectSource("all") }
                )
            }
            .padding(.horizontal, ClawDimens.screenPadding)
            .padding(.top, 4)
            .padding(.bottom, 6)

            // 3-Column Equal-Width, Equal-Height Branded Desktop App Cards
            HStack(alignment: .top, spacing: 8) {
                DesktopSoftwareCard(
                    kind: .antigravity,
                    title: "反重力",
                    subtitle: "Antigravity",
                    stat: agyStat,
                    isSelected: selectedSource == "antigravity",
                    brandBgArgb: palette.badgeAgyBgArgb,
                    brandBorderArgb: palette.badgeAgyBorderArgb,
                    brandTextArgb: palette.badgeAgyTextArgb,
                    identifier: "filter_source_agy",
                    onClick: { onSelectSource("antigravity") }
                )
                DesktopSoftwareCard(
                    kind: .codex,
                    title: "Codex",
                    subtitle: "OpenAI CLI",
                    stat: codexStat,
                    isSelected: selectedSource == "codex",
                    brandBgArgb: palette.badgeCodexBgArgb,
                    brandBorderArgb: palette.badgeCodexBorderArgb,
                    brandTextArgb: palette.badgeCodexTextArgb,
                    identifier: "filter_source_codex",
                    onClick: { onSelectSource("codex") }
                )
                DesktopSoftwareCard(
                    kind: .dsh,
                    title: "DSH",
                    subtitle: "DeepSeek",
                    stat: dshStat,
                    isSelected: selectedSource == "dsh",
                    brandBgArgb: palette.badgeDshBgArgb,
                    brandBorderArgb: palette.badgeDshBorderArgb,
                    brandTextArgb: palette.badgeDshTextArgb,
                    identifier: "filter_source_dsh",
                    onClick: { onSelectSource("dsh") }
                )
            }
            .padding(.horizontal, ClawDimens.screenPadding)
        }
        .accessibilityIdentifier("desktop_software_section")
    }
}

private struct AllSourcesToggleCapsule: View {
    @Environment(\.clawPalette) private var palette
    let totalSessions: Int
    let selected: Bool
    let onClick: () -> Void

    var body: some View {
        let bgColor = selected ? palette.primarySoft : palette.surface
        let borderColor: Color = {
            if selected { return palette.primary }
            return palette.isDark ? palette.border : palette.borderStrong.opacity(0.65)
        }()

        Button(action: onClick) {
            HStack(spacing: 3.5) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.primary)
                }
                Text("全部 (\(totalSessions))")
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? palette.textPrimary : palette.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .frame(minHeight: 26)
            .background(Capsule().fill(bgColor))
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("filter_source_all")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct DesktopSoftwareCard: View {
    @Environment(\.clawPalette) private var palette
    let kind: ClientBrandKind
    let title: String
    let subtitle: String
    let stat: DesktopSoftwareStat
    let isSelected: Bool
    let brandBgArgb: UInt32
    let brandBorderArgb: UInt32
    let brandTextArgb: UInt32
    let identifier: String
    let onClick: () -> Void

    var body: some View {
        let brandBg = Color(argb: brandBgArgb)
        let brandBorder = Color(argb: brandBorderArgb)
        let brandText = Color(argb: brandTextArgb)

        let surfaceBg = isSelected ? brandBg : palette.surface
        let borderWidth: CGFloat = isSelected ? 1.5 : 1.0
        let borderColor: Color = {
            if isSelected {
                return palette.isDark
                    ? Color(argb: ClawColorMath.lerp(brandBorderArgb, brandTextArgb, t: 0.55))
                    : brandText
            }
            return palette.isDark ? palette.border : palette.borderStrong.opacity(0.65)
        }()

        let iconBadgeBg = isSelected ? brandText : brandBg
        let iconBadgeBorderColor: Color = palette.isDark ? brandBorder : brandText.opacity(0.35)
        let selectedBadgeIconTint: Color = ClawColorMath.luminance(brandTextArgb) > 0.45
            ? Color(argb: 0xFF0A_1220)
            : Color.white

        let countText = stat.total > 999 ? "999+" : "\(stat.total)"
        let countColor: Color = {
            if isSelected { return brandText }
            if stat.total > 0 { return palette.textPrimary }
            return palette.isDark ? palette.textSecondary : palette.textMuted
        }()

        let cardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        Button(action: onClick) {
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(iconBadgeBg)
                            ClientBrandIconView(
                                kind: kind,
                                size: 15,
                                colorOverride: isSelected ? selectedBadgeIconTint : nil
                            )
                        }
                        .frame(width: 24, height: 24)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? Color.clear : iconBadgeBorderColor, lineWidth: 1)
                        )

                        Spacer(minLength: 2)

                        HStack(spacing: 4) {
                            if stat.running > 0 {
                                ClawPulsingDot(color: palette.success, size: 6)
                            } else if stat.waiting > 0 {
                                Circle()
                                    .fill(palette.warning)
                                    .frame(width: 6, height: 6)
                            }
                            Text(countText)
                                .font(.system(size: 14.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(countColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 13, weight: isSelected ? .bold : .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(height: 18, alignment: .leading)
                        Text(subtitle)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isSelected ? brandText : palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(height: 13, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)

                // Overlaid top accent bar inside clipped shape so selected/unselected never shifts height
                if isSelected {
                    Rectangle()
                        .fill(brandText)
                        .frame(height: 2.5)
                        .frame(maxWidth: .infinity)
                }
            }
            .background(surfaceBg)
            .clipShape(cardShape)
            .overlay(cardShape.strokeBorder(borderColor, lineWidth: borderWidth))
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Row 2: Instant Search Bar + Segmented View Switcher (`时间 | 项目`).
private struct SessionsSearchAndViewBar: View {
    @Environment(\.clawPalette) private var palette
    @Binding var searchQuery: String
    let viewMode: UISessionViewMode
    let onSelectViewMode: (UISessionViewMode) -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textMuted)

                TextField("搜索标题、项目、模型或内容...", text: $searchQuery)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textPrimary)
                    .autocorrectionDisabled(true)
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
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

            HStack(spacing: 2) {
                segmentedTab(label: "时间", mode: .time, identifier: "view_mode_time")
                segmentedTab(label: "项目", mode: .project, identifier: "view_mode_project")
            }
            .padding(2)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
        }
        .padding(.horizontal, ClawDimens.screenPadding)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func segmentedTab(label: String, mode: UISessionViewMode, identifier: String) -> some View {
        let selected = viewMode == mode
        Button {
            onSelectViewMode(mode)
        } label: {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.onPrimary : palette.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? palette.primary : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Tier 2 SECONDARY: Flat Borderless Inline Underline Status Tabs hugging the list top divider.
private struct SessionsStatusFilterStrip: View {
    @Environment(\.clawPalette) private var palette
    let statusFilter: UISessionStatusFilter
    let selectedSource: String
    let runningCount: Int
    let waitingCount: Int
    let doneCount: Int
    let onSelectStatus: (UISessionStatusFilter) -> Void

    private var activeIndicatorColor: Color {
        switch selectedSource {
        case "antigravity": return palette.badgeAgyText
        case "codex": return palette.badgeCodexText
        case "dsh": return palette.badgeDshText
        default: return palette.primary
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                statusTab(
                    label: "全部状态",
                    selected: statusFilter == .all,
                    dotColor: nil,
                    identifier: "filter_status_all"
                ) { onSelectStatus(.all) }

                statusTab(
                    label: runningCount > 0 ? "进行中 \(runningCount)" : "进行中",
                    selected: statusFilter == .running,
                    dotColor: runningCount > 0 ? palette.success : nil,
                    identifier: "filter_status_running"
                ) { onSelectStatus(.running) }

                statusTab(
                    label: waitingCount > 0 ? "待确认 \(waitingCount)" : "待确认",
                    selected: statusFilter == .waiting,
                    dotColor: waitingCount > 0 ? palette.warning : nil,
                    identifier: "filter_status_waiting"
                ) { onSelectStatus(.waiting) }

                statusTab(
                    label: "已完成 \(doneCount)",
                    selected: statusFilter == .done,
                    dotColor: nil,
                    identifier: "filter_status_done"
                ) { onSelectStatus(.done) }
            }
            .padding(.horizontal, ClawDimens.screenPadding)
        }
        .accessibilityIdentifier("status_filter_strip")
    }

    @ViewBuilder
    private func statusTab(
        label: String,
        selected: Bool,
        dotColor: Color?,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if let dotColor {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 5, height: 5)
                    }
                    Text(label)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)

                Capsule()
                    .fill(selected ? activeIndicatorColor : Color.clear)
                    .frame(width: 22, height: 2)
            }
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Compact Session Row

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
    public let onInspectMetadata: (() -> Void)?

    public init(
        model: UISessionDisplayModel,
        isPinned: Bool,
        draftText: String,
        showProjectInline: Bool,
        showBottomDivider: Bool,
        nowMs: Int64,
        onTap: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onInspectMetadata: (() -> Void)? = nil
    ) {
        self.model = model
        self.isPinned = isPinned
        self.draftText = draftText
        self.showProjectInline = showProjectInline
        self.showBottomDivider = showBottomDivider
        self.nowMs = nowMs
        self.onTap = onTap
        self.onTogglePin = onTogglePin
        self.onInspectMetadata = onInspectMetadata
    }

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

        let subtitle = UISessionListBuilder.formatRowSubtitle(
            model: model,
            draftText: draftText,
            showProjectInline: showProjectInline
        )

        VStack(spacing: 0) {
            Button(action: onTap) {
                ZStack(alignment: .leading) {
                    if stripeColor != .clear {
                        Rectangle()
                            .fill(stripeColor)
                            .frame(width: 3, height: 42)
                    }

                    HStack(spacing: 10) {
                        // Official client brand icon + label badge (Antigravity / Codex / DSH Shark)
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
                                    .truncationMode(.tail)
                            }

                            HStack(spacing: 5) {
                                if !model.modelTag.isEmpty {
                                    modelTagPill(model.modelTag)
                                }

                                if !subtitle.text.isEmpty {
                                    Text(subtitle.text)
                                        .font(.system(size: 12, weight: subtitle.isDraft ? .semibold : .regular))
                                        .foregroundStyle(subtitle.isDraft ? palette.warning : palette.textSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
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
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            } else if isWaiting {
                                HStack(spacing: 4) {
                                    Circle().fill(palette.warning).frame(width: 7, height: 7)
                                    Text("待确认")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.warning)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            } else if isError {
                                HStack(spacing: 4) {
                                    Circle().fill(palette.error).frame(width: 7, height: 7)
                                    Text("异常")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.error)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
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
                if let onInspectMetadata {
                    Button {
                        onInspectMetadata()
                    } label: {
                        Label("会话信息", systemImage: "info.circle")
                    }
                }
            }
            .accessibilityIdentifier("session_row_\(item.source)_\(item.id)")

            if showBottomDivider {
                Divider()
                    .overlay(palette.border.opacity(0.7))
                    .padding(.leading, 82)
                    .padding(.trailing, ClawDimens.screenPadding)
            }
        }
    }

    @ViewBuilder
    private func modelTagPill(_ tag: String) -> some View {
        let estimatedUnits = tag.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
        if estimatedUnits > 16 {
            Text(tag)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 112, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.5))
        } else {
            Text(tag)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.5))
        }
    }
}

// MARK: - Session Metadata Inspection Sheet (Aligned with Android Long-Press Dialog)

private struct SessionMetadataSheet: View {
    @Environment(\.clawPalette) private var palette
    let model: UISessionDisplayModel
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onOpenSession: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 10) {
                ClawSourceBadge(source: model.raw.source, compact: true)
                Text(model.displayTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 10) {
                ClawMetaRow(label: "所属分组", value: model.projectLabel)
                if !model.modelTag.isEmpty {
                    ClawMetaRow(label: "当前模型", value: model.modelTag)
                }
                ClawMetaRow(label: "会话编号", value: String(model.raw.id.prefix(12)))
                ClawMetaRow(label: "当前状态", value: ClawDisplayHelpers.statusLabel(model.raw.status))
                if !model.raw.workspacePath.isEmpty {
                    ClawMetaRow(label: "工作路径", value: model.raw.workspacePath)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.canvas))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

            HStack(spacing: 10) {
                Button(action: onOpenSession) {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 13, weight: .medium))
                        Text("打开会话")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(palette.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: onTogglePin) {
                    HStack(spacing: 6) {
                        Image(systemName: isPinned ? "pin.slash" : "pin.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text(isPinned ? "取消置顶" : "置顶会话")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(palette.onPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.primary))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surface.ignoresSafeArea())
        .accessibilityIdentifier("session_metadata_sheet")
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
    }
}

// MARK: - Create Project Sheet (3-Engine Official Brand Icons + Windows Reserved Name Validation)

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

                // Engine Switcher: Antigravity | Codex | DSH (with official ClientBrandIconView)
                HStack(spacing: 8) {
                    ForEach([("antigravity", "Antigravity"), ("codex", "Codex"), ("dsh", "DSH")], id: \.0) { srcKey, srcTitle in
                        let active = selectedSource == srcKey
                        Button {
                            selectedSource = srcKey
                            selectedModelId = ""
                            selectedModelLabel = ""
                        } label: {
                            HStack(spacing: 4) {
                                ClientBrandIconView(
                                    source: srcKey,
                                    size: 12.5,
                                    colorOverride: active ? palette.onPrimary : nil
                                )
                                Text(srcTitle)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? palette.onPrimary : palette.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 5)
                            .background(
                                RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                                    .fill(active ? palette.primary : palette.surfaceElevated)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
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
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 1))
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
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.canvas))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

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
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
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
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.errorBg))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.errorBorder, lineWidth: 1))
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
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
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
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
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
