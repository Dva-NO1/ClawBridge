import Foundation
import ClawBridgeProtocol

// MARK: - Presentation Enums & Immutable Row Models (1:1 Port of SessionListPresentation.kt)

public enum SessionViewMode: String, Codable, Sendable, Equatable, CaseIterable {
    case time = "TIME"
    case project = "PROJECT"

    public var label: String {
        switch self {
        case .time: return "时间"
        case .project: return "项目"
        }
    }
}

public enum SessionStatusFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case all = "ALL"
    case running = "RUNNING"
    case waiting = "WAITING"
    case done = "DONE"

    public var label: String {
        switch self {
        case .all: return "全部"
        case .running: return "进行中"
        case .waiting: return "待确认"
        case .done: return "已完成"
        }
    }
}

public enum SessionHeaderKind: String, Codable, Sendable, Equatable {
    case pinned = "PINNED"
    case running = "RUNNING"
    case time = "TIME"
}

public enum SessionTimeBucket: String, Codable, Sendable, Equatable, CaseIterable {
    case today = "TODAY"
    case yesterday = "YESTERDAY"
    case earlier = "EARLIER"

    public var label: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .earlier: return "更早"
        }
    }
}

/// Pre-computed immutable presentation model for a single session row.
/// Keeps scrolling 60/120fps smooth on 56+ sessions by doing all text cleaning,
/// title humanization, deduplication, and search-blob indexing once per list update.
public struct SessionDisplayModel: Sendable, Equatable, Identifiable {
    public var id: String { "\(raw.source):\(raw.id)" }

    public let raw: SessionSummary
    public let displayTitle: String
    public let previewText: String
    public let projectLabel: String
    public let modelTag: String
    public let originalIdHint: String
    public let isGenericIdTranslated: Bool
    public let searchCorpusLower: String

    public init(
        raw: SessionSummary,
        displayTitle: String,
        previewText: String,
        projectLabel: String,
        modelTag: String,
        originalIdHint: String,
        isGenericIdTranslated: Bool,
        searchCorpusLower: String
    ) {
        self.raw = raw
        self.displayTitle = displayTitle
        self.previewText = previewText
        self.projectLabel = projectLabel
        self.modelTag = modelTag
        self.originalIdHint = originalIdHint
        self.isGenericIdTranslated = isGenericIdTranslated
        self.searchCorpusLower = searchCorpusLower
    }
}

/// Flat LazyVStack / List entry supporting both TIME and PROJECT grouped views.
public enum SessionListEntry: Sendable, Equatable, Identifiable {
    case sectionHeader(
        key: String,
        title: String,
        count: Int,
        kind: SessionHeaderKind
    )
    case collapsibleProjectHeader(
        key: String,
        projectName: String,
        count: Int,
        hasActive: Bool,
        expanded: Bool
    )
    case sessionRow(
        key: String,
        model: SessionDisplayModel,
        isPinned: Bool,
        showProjectInline: Bool,
        showBottomDivider: Bool
    )

    public var id: String { key }

    public var key: String {
        switch self {
        case let .sectionHeader(k, _, _, _): return k
        case let .collapsibleProjectHeader(k, _, _, _, _): return k
        case let .sessionRow(k, _, _, _, _): return k
        }
    }

    public var contentType: String {
        switch self {
        case .sectionHeader: return "section_header"
        case .collapsibleProjectHeader: return "project_header"
        case .sessionRow: return "session_row"
        }
    }
}

// MARK: - Pure Session List Presentation Engine

public enum SessionListPresentation {
    private static let genericCodexTitleRegex = try! NSRegularExpression(
        pattern: #"^Codex\s*会话\s*([0-9a-fA-F-]{4,})$"#,
        options: [.caseInsensitive]
    )
    private static let genericDshTitleRegex = try! NSRegularExpression(
        pattern: #"^DSH\s*会话\s*(session-)?([0-9a-fA-F-]{4,})$"#,
        options: [.caseInsensitive]
    )
    private static let genericAgyTitleRegex = try! NSRegularExpression(
        pattern: #"^(Antigravity\s*会话\s*[0-9a-fA-F-]*|未命名会话)$"#,
        options: [.caseInsensitive]
    )
    private static let pureHexIdRegex = try! NSRegularExpression(
        pattern: #"^[0-9a-fA-F-]{6,}$"#,
        options: []
    )
    private static let leadingBracketModelRegex = try! NSRegularExpression(
        pattern: #"^\[([A-Za-z0-9._:/-]+)]\s*"#,
        options: []
    )
    private static let markdownLinkRegex = try! NSRegularExpression(
        pattern: #"\[([^\]]+)]\([^)]*\)"#,
        options: []
    )
    private static let markdownDecorationRegex = try! NSRegularExpression(
        pattern: #"^(#+\s+|[-*>+]+\s+|\*{1,3}|_{1,2})"#,
        options: []
    )
    private static let stepOnlyPreviewRegex = try! NSRegularExpression(
        pattern: #"^共\s*\d+\s*步$"#,
        options: []
    )
    private static let whitespaceRegex = try! NSRegularExpression(
        pattern: #"\s+"#,
        options: []
    )

    private static let nonMeaningfulProjects: Set<String> = [
        "未分组对话", "未分组项目", "默认项目", "默认工作区",
        "Codex", "Codex CLI", "Antigravity", "DSH", "DeepSeek Harness",
    ]

    public static func cleanCompactText(_ raw: String) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var s = raw
        s = markdownLinkRegex.stringByReplacingMatches(
            in: s,
            options: [],
            range: NSRange(s.startIndex..<s.endIndex, in: s),
            withTemplate: "$1"
        )
        s = s
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        s = whitespaceRegex.stringByReplacingMatches(
            in: s,
            options: [],
            range: NSRange(s.startIndex..<s.endIndex, in: s),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        while true {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            guard let match = markdownDecorationRegex.firstMatch(in: s, options: [], range: range),
                  let swiftRange = Range(match.range, in: s) else {
                break
            }
            s.removeSubrange(swiftRange)
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    public static func isMeaningfulProject(_ project: String) -> Bool {
        let p = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return false }
        return !nonMeaningfulProjects.contains(p)
    }

    public static func compactModelLabel(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        return s
            .replacingOccurrences(of: " (Medium)", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " (High)", with: " High", options: .caseInsensitive)
            .replacingOccurrences(of: " (Low)", with: " Low", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func truncateTitleSnippet(_ text: String, maxChars: Int = 22) -> String {
        let clean = cleanCompactText(text)
        if clean.count <= maxChars {
            return clean
        }
        let slice = String(clean.prefix(maxChars))
        let breakChars: Set<Character> = ["。", "，", "：", "；", "?", "？"]
        var lastNaturalOffset: Int? = nil
        for (idx, ch) in slice.enumerated() where breakChars.contains(ch) {
            lastNaturalOffset = idx
        }
        let cut: String
        if let natural = lastNaturalOffset, natural >= 12 {
            cut = String(slice.prefix(natural))
        } else {
            cut = slice.trimmingCharacters(in: .whitespaces)
        }
        let trimTrailing: Set<Character> = [",", "，", ":", "：", "-", " "]
        var trimmedCut = cut
        while let last = trimmedCut.last, trimTrailing.contains(last) {
            trimmedCut.removeLast()
        }
        return trimmedCut + "…"
    }

    public static func normalizeForDupCompare(_ text: String) -> String {
        let cleaned = cleanCompactText(text).lowercased()
        let noSpaces = whitespaceRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned),
            withTemplate: ""
        )
        let trimSet: Set<Character> = [".", "。", "…", ":", "："]
        var result = noSpaces
        while let last = result.last, trimSet.contains(last) {
            result.removeLast()
        }
        return result
    }

    private static func fullMatches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    /// Builds an immutable `SessionDisplayModel` 1:1 with Android `buildSessionDisplayModel`.
    public static func buildSessionDisplayModel(_ item: SessionSummary) -> SessionDisplayModel {
        let rawTitleClean = cleanCompactText(item.title)
        var rawPreview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)

        // Extract leading `[gpt-6.2-sol]` model tag from Codex thread previews if present
        var extractedModelFromPreview = ""
        let previewRange = NSRange(rawPreview.startIndex..<rawPreview.endIndex, in: rawPreview)
        if let match = leadingBracketModelRegex.firstMatch(in: rawPreview, options: [], range: previewRange),
           match.numberOfRanges >= 2,
           let groupRange = Range(match.range(at: 1), in: rawPreview),
           let fullMatchRange = Range(match.range, in: rawPreview) {
            extractedModelFromPreview = String(rawPreview[groupRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            rawPreview.removeSubrange(fullMatchRange)
            rawPreview = rawPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let cleanPreview = cleanCompactText(rawPreview)
        let preferredModel = !item.currentModelLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.currentModelLabel
            : (!item.currentModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? item.currentModelId
                : extractedModelFromPreview)
        let modelTag = compactModelLabel(preferredModel)
        let trimmedProject = item.project.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectLabel = trimmedProject.isEmpty ? "未分组项目" : trimmedProject
        let shortId = String(item.id.prefix(8))

        let isGenericId = rawTitleClean.isEmpty
            || fullMatches(genericCodexTitleRegex, rawTitleClean)
            || fullMatches(genericDshTitleRegex, rawTitleClean)
            || fullMatches(genericAgyTitleRegex, rawTitleClean)
            || fullMatches(pureHexIdRegex, rawTitleClean)

        let previewIsMeaningfulText = !cleanPreview.isEmpty
            && cleanPreview != "Codex 会话"
            && cleanPreview != "Codex 会话记录"
            && cleanPreview != "DSH 会话就绪"
            && !fullMatches(stepOnlyPreviewRegex, cleanPreview)

        let displayTitle: String
        let originalIdHint: String
        var previewConsumedIntoTitle = false

        if isGenericId {
            originalIdHint = "#\(shortId)"
            if previewIsMeaningfulText {
                previewConsumedIntoTitle = true
                displayTitle = truncateTitleSnippet(cleanPreview, maxChars: 22)
            } else if isMeaningfulProject(projectLabel) {
                let clientName: String = {
                    switch item.source.lowercased() {
                    case "codex": return "Codex"
                    case "dsh": return "DSH"
                    default: return "Antigravity"
                    }
                }()
                displayTitle = "\(projectLabel) · \(clientName) 对话"
            } else {
                let clientName: String = {
                    switch item.source.lowercased() {
                    case "codex": return "Codex 对话"
                    case "dsh": return "DSH 对话"
                    default: return "未命名对话"
                    }
                }()
                displayTitle = "\(clientName) · \(shortId)"
            }
        } else {
            originalIdHint = ""
            displayTitle = rawTitleClean
        }

        // Build non-redundant preview line (never duplicate Line 1 title)
        let titleNorm = normalizeForDupCompare(displayTitle)
        let previewNorm = normalizeForDupCompare(cleanPreview)
        let isDuplicateOfTitle = !previewNorm.isEmpty
            && (previewNorm == titleNorm || (titleNorm.count >= 6 && titleNorm.hasPrefix(previewNorm)))

        let basePreview: String
        if previewConsumedIntoTitle {
            var promotedPrefix = displayTitle
            while promotedPrefix.last == "…" {
                promotedPrefix.removeLast()
            }
            if cleanPreview.hasPrefix(promotedPrefix) {
                var remainder = String(cleanPreview.dropFirst(promotedPrefix.count))
                let leadingPunct: Set<Character> = [" ", "：", ":", "，", ",", "。", "；", ";", "-", "—"]
                while let first = remainder.first, leadingPunct.contains(first) {
                    remainder.removeFirst()
                }
                basePreview = remainder
            } else {
                basePreview = ""
            }
        } else if previewIsMeaningfulText && !isDuplicateOfTitle {
            basePreview = cleanPreview
        } else {
            var metaParts: [String] = []
            if item.stepCount > 0 {
                metaParts.append("\(item.stepCount) 步")
            }
            if item.subagentCount > 0 {
                metaParts.append("子代理 \(item.subagentCount)")
            }
            basePreview = metaParts.joined(separator: " · ")
        }

        var finalPreview = ""
        if !basePreview.isEmpty {
            finalPreview += basePreview
        }
        if !originalIdHint.isEmpty {
            if !finalPreview.isEmpty {
                finalPreview += " · "
            }
            finalPreview += originalIdHint
        }

        var corpus = ""
        corpus.reserveCapacity(256)
        corpus += item.title + " "
        corpus += displayTitle + " "
        corpus += item.project + " "
        corpus += item.workspacePath + " "
        corpus += item.preview + " "
        corpus += modelTag + " "
        corpus += item.currentModelId + " "
        corpus += item.currentModelLabel + " "
        corpus += item.id + " "
        corpus += item.source + " "
        if item.source == "antigravity" { corpus += "agy " }
        if item.source == "dsh" { corpus += "deepseek " }

        return SessionDisplayModel(
            raw: item,
            displayTitle: displayTitle,
            previewText: finalPreview,
            projectLabel: projectLabel,
            modelTag: modelTag,
            originalIdHint: originalIdHint,
            isGenericIdTranslated: isGenericId,
            searchCorpusLower: corpus.lowercased()
        )
    }

    /// Formats the secondary line for a session row, giving top priority to unsent `[草稿]` hint (`ClawBridgeScreens.kt:2413`).
    public static func formatRowSubtitle(
        model: SessionDisplayModel,
        draftText: String,
        showProjectInline: Bool
    ) -> (text: String, isDraft: Bool) {
        let trimmedDraft = draftText
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDraft.isEmpty {
            return ("[草稿] \(trimmedDraft)", true)
        }

        let showProjChip = showProjectInline
            && isMeaningfulProject(model.projectLabel)
            && !model.displayTitle.localizedCaseInsensitiveContains(model.projectLabel)

        var line = model.previewText
        if showProjChip && !model.previewText.localizedCaseInsensitiveContains(model.projectLabel) {
            if !line.isEmpty {
                line += " · "
            }
            line += model.projectLabel
        }
        return (line, false)
    }

    /// Instant full-text + source + status filter (`SessionListPresentation.kt:matchesSessionFilters`).
    public static func matchesSessionFilters(
        model: SessionDisplayModel,
        sourceFilter: String,
        statusFilter: SessionStatusFilter,
        query: String
    ) -> Bool {
        let srcLower = sourceFilter.lowercased()
        if srcLower == "antigravity" && model.raw.source != "antigravity" { return false }
        if srcLower == "codex" && model.raw.source != "codex" { return false }
        if srcLower == "dsh" && model.raw.source != "dsh" { return false }

        let st = model.raw.status
        switch statusFilter {
        case .all:
            break
        case .running:
            if st != "running" { return false }
        case .waiting:
            if st != "waiting_approval" { return false }
        case .done:
            if st == "running" || st == "waiting_approval" { return false }
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedQuery.isEmpty { return true }
        let tokens = trimmedQuery.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return tokens.allSatisfy { token in
            model.searchCorpusLower.contains(token)
        }
    }

    public static func classifyTimeBucket(tsMs: Int64, nowMs: Int64, calendar: Calendar = .current) -> SessionTimeBucket {
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowMs) / 1000.0)
        let startOfTodayDate = calendar.startOfDay(for: nowDate)
        let startOfTodayMs = Int64(startOfTodayDate.timeIntervalSince1970 * 1000)
        let startOfYesterdayMs = startOfTodayMs - 24 * 3_600_000

        if tsMs >= startOfTodayMs {
            return .today
        } else if tsMs >= startOfYesterdayMs {
            return .yesterday
        } else {
            return .earlier
        }
    }

    public static func formatCompactSessionTime(
        tsMs: Int64,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        calendar: Calendar = .current
    ) -> String {
        guard tsMs > 0 else { return "" }
        let bucket = classifyTimeBucket(tsMs: tsMs, nowMs: nowMs, calendar: calendar)
        let date = Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        switch bucket {
        case .today:
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        case .yesterday:
            return "昨天"
        case .earlier:
            formatter.dateFormat = "MM-dd"
            return formatter.string(from: date)
        }
    }

    private static func priorityRank(for status: String) -> Int {
        switch status {
        case "running": return 0
        case "waiting_approval": return 1
        case "error": return 2
        default: return 3
        }
    }

    private static func activeFirstCompare(_ a: SessionDisplayModel, _ b: SessionDisplayModel) -> Bool {
        let ra = priorityRank(for: a.raw.status)
        let rb = priorityRank(for: b.raw.status)
        if ra != rb { return ra < rb }
        if a.raw.updatedAt != b.raw.updatedAt { return a.raw.updatedAt > b.raw.updatedAt }
        return a.id < b.id
    }

    private struct ProjectBucket {
        let projectName: String
        let items: [SessionDisplayModel]
        let hasRunning: Bool
        let hasWaiting: Bool
        let latestTs: Int64
    }

    /// Builds flat grouped entries for either `TIME` or `PROJECT` mode (`SessionListPresentation.kt:349`).
    /// Single-session project groups NEVER emit a standalone `collapsibleProjectHeader` row.
    public static func buildSessionListEntries(
        filtered: [SessionDisplayModel],
        pinnedIds: Set<String>,
        viewMode: SessionViewMode,
        expandedProjects: [String: Bool],
        searchActive: Bool,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        calendar: Calendar = .current
    ) -> [SessionListEntry] {
        guard !filtered.isEmpty else { return [] }

        var entries: [SessionListEntry] = []
        entries.reserveCapacity(filtered.count + 12)

        let pinned = filtered
            .filter { pinnedIds.contains($0.raw.id) }
            .sorted(by: activeFirstCompare)
        let unpinned = filtered
            .filter { !pinnedIds.contains($0.raw.id) }

        if !pinned.isEmpty {
            entries.append(.sectionHeader(
                key: "hdr-pinned",
                title: "置顶",
                count: pinned.count,
                kind: .pinned
            ))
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
            let activeUnpinned = unpinned
                .filter { $0.raw.status == "running" }
                .sorted { $0.raw.updatedAt > $1.raw.updatedAt }
            let restUnpinned = unpinned
                .filter { $0.raw.status != "running" }
                .sorted { $0.raw.updatedAt > $1.raw.updatedAt }

            if !activeUnpinned.isEmpty {
                entries.append(.sectionHeader(
                    key: "hdr-running",
                    title: "进行中",
                    count: activeUnpinned.count,
                    kind: .running
                ))
                for (idx, m) in activeUnpinned.enumerated() {
                    entries.append(.sessionRow(
                        key: "run-\(m.raw.source)-\(m.raw.id)",
                        model: m,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: idx < activeUnpinned.count - 1
                    ))
                }
            }

            var byBucket: [SessionTimeBucket: [SessionDisplayModel]] = [:]
            for m in restUnpinned {
                let b = classifyTimeBucket(tsMs: m.raw.updatedAt, nowMs: nowMs, calendar: calendar)
                byBucket[b, default: []].append(m)
            }
            for bucket in [SessionTimeBucket.today, .yesterday, .earlier] {
                guard let list = byBucket[bucket], !list.isEmpty else { continue }
                entries.append(.sectionHeader(
                    key: "hdr-time-\(bucket.rawValue)",
                    title: bucket.label,
                    count: list.count,
                    kind: .time
                ))
                for (idx, m) in list.enumerated() {
                    entries.append(.sessionRow(
                        key: "t-\(bucket.rawValue)-\(m.raw.source)-\(m.raw.id)",
                        model: m,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: idx < list.count - 1
                    ))
                }
            }
        } else {
            var groupedDict: [String: [SessionDisplayModel]] = [:]
            for m in unpinned {
                groupedDict[m.projectLabel, default: []].append(m)
            }

            let buckets: [ProjectBucket] = groupedDict.map { (proj, items) in
                let sortedItems = items.sorted(by: activeFirstCompare)
                let hasRunning = sortedItems.contains { $0.raw.status == "running" }
                let hasWaiting = sortedItems.contains { $0.raw.status == "waiting_approval" }
                let latestTs = sortedItems.map(\.raw.updatedAt).max() ?? 0
                return ProjectBucket(
                    projectName: proj,
                    items: sortedItems,
                    hasRunning: hasRunning,
                    hasWaiting: hasWaiting,
                    latestTs: latestTs
                )
            }.sorted { a, b in
                if a.hasRunning != b.hasRunning { return a.hasRunning && !b.hasRunning }
                if a.hasWaiting != b.hasWaiting { return a.hasWaiting && !b.hasWaiting }
                if a.latestTs != b.latestTs { return a.latestTs > b.latestTs }
                return a.projectName < b.projectName
            }

            var multiGroupIndex = 0
            for (gIdx, bucket) in buckets.enumerated() {
                if bucket.items.count == 1, let single = bucket.items.first {
                    entries.append(.sessionRow(
                        key: "p1-\(single.raw.source)-\(single.raw.id)",
                        model: single,
                        isPinned: false,
                        showProjectInline: true,
                        showBottomDivider: gIdx < buckets.count - 1
                    ))
                } else {
                    let defaultExpanded = searchActive || bucket.hasRunning || bucket.hasWaiting || multiGroupIndex < 3
                    let isExpanded = expandedProjects[bucket.projectName] ?? defaultExpanded
                    multiGroupIndex += 1

                    entries.append(.collapsibleProjectHeader(
                        key: "hdr-proj-\(bucket.projectName)",
                        projectName: bucket.projectName,
                        count: bucket.items.count,
                        hasActive: bucket.hasRunning || bucket.hasWaiting,
                        expanded: isExpanded
                    ))
                    if isExpanded {
                        for (idx, m) in bucket.items.enumerated() {
                            entries.append(.sessionRow(
                                key: "pm-\(bucket.projectName)-\(m.raw.source)-\(m.raw.id)",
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

    // MARK: - Sessions Header & Project Grouping Helpers (Android v2.3.5 Parity)

    /// Formats workspace root path into a concise single-line label without duplicating "(C盘桌面)".
    /// 1:1 aligned with Android `SessionsHeaderComponents.kt:formatWorkspaceRootDisplay`.
    public static func formatWorkspaceRootDisplay(_ effectiveProjectsRoot: String) -> String {
        let clean = effectiveProjectsRoot
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\\/"))
        guard !clean.isEmpty else { return "C盘桌面" }
        let leaf = clean
            .components(separatedBy: CharacterSet(charactersIn: "\\/"))
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isUsersDesktop = clean.localizedCaseInsensitiveContains("Desktop")
            && clean.localizedCaseInsensitiveContains("Users")
        if isUsersDesktop && (leaf.caseInsensitiveCompare("Desktop") == .orderedSame || leaf.contains("C盘桌面")) {
            return "C盘桌面"
        }
        if isUsersDesktop && !leaf.isEmpty {
            return "C盘桌面 / \(leaf)"
        }
        if !leaf.isEmpty {
            return leaf
        }
        return clean
    }

    /// Computes per-client totals, running counts, and waiting-approval counts for the 3 desktop client cards.
    public static func computeDesktopSoftwareStats(
        from sessions: [SessionSummary]
    ) -> (antigravity: DesktopSoftwareStat, codex: DesktopSoftwareStat, dsh: DesktopSoftwareStat) {
        var agyTotal = 0, agyRunning = 0, agyWaiting = 0
        var codexTotal = 0, codexRunning = 0, codexWaiting = 0
        var dshTotal = 0, dshRunning = 0, dshWaiting = 0

        for item in sessions {
            switch item.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "antigravity":
                agyTotal += 1
                if item.status == "running" {
                    agyRunning += 1
                } else if item.status == "waiting_approval" {
                    agyWaiting += 1
                }
            case "codex":
                codexTotal += 1
                if item.status == "running" {
                    codexRunning += 1
                } else if item.status == "waiting_approval" {
                    codexWaiting += 1
                }
            case "dsh":
                dshTotal += 1
                if item.status == "running" {
                    dshRunning += 1
                } else if item.status == "waiting_approval" {
                    dshWaiting += 1
                }
            default:
                break
            }
        }

        return (
            antigravity: DesktopSoftwareStat(sourceKey: "antigravity", total: agyTotal, running: agyRunning, waiting: agyWaiting),
            codex: DesktopSoftwareStat(sourceKey: "codex", total: codexTotal, running: codexRunning, waiting: codexWaiting),
            dsh: DesktopSoftwareStat(sourceKey: "dsh", total: dshTotal, running: dshRunning, waiting: dshWaiting)
        )
    }

    /// Returns distinct canonical client sources present in `sources`, ordered `antigravity` -> `codex` -> `dsh`.
    public static func distinctClientSources(from sources: [String]) -> [String] {
        var seen: Set<String> = []
        for raw in sources {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "codex", "openai":
                seen.insert("codex")
            case "dsh", "deepseek":
                seen.insert("dsh")
            default:
                seen.insert("antigravity")
            }
        }
        return ["antigravity", "codex", "dsh"].filter { seen.contains($0) }
    }

    /// Maps each project group label to its ordered distinct client sources (`["antigravity", "codex", "dsh"]`).
    public static func projectClientSources(from models: [SessionDisplayModel]) -> [String: [String]] {
        var grouped: [String: [String]] = [:]
        for model in models {
            grouped[model.projectLabel, default: []].append(model.raw.source)
        }
        var result: [String: [String]] = [:]
        for (project, srcs) in grouped {
            result[project] = distinctClientSources(from: srcs)
        }
        return result
    }
}

/// Immutable per-client summary counts backing the Sessions header 3-column desktop client selector.
public struct DesktopSoftwareStat: Sendable, Equatable, Identifiable {
    public var id: String { sourceKey }
    public let sourceKey: String
    public let total: Int
    public let running: Int
    public let waiting: Int

    public init(sourceKey: String, total: Int, running: Int, waiting: Int) {
        self.sourceKey = sourceKey
        self.total = total
        self.running = running
        self.waiting = waiting
    }
}
