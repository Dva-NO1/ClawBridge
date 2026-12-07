import Foundation

// MARK: - Symbol Autocomplete Domain Models (1:1 Swift Port of Android SymbolManifestStore.kt & SymbolAutocompleteComponents.kt)

/// Trigger prefix kinds supported by the mobile chat composer (`/`, `$`, `@`).
public enum SymbolTriggerKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case command = "/"
    case skill = "$"
    case file = "@"

    /// Single-character trigger symbol (`"/"`, `"$"`, or `"@"`).
    public var symbol: String { rawValue }

    /// Chinese popup section title matching Android `SymbolTriggerKind.headerTitle`.
    public var headerTitle: String {
        switch self {
        case .command: return "内置命令"
        case .skill: return "已安装 Skill"
        case .file: return "工作区文件"
        }
    }

    /// Compact header badge text (`"/ 命令"`, `"$ Skill"`, `"@ 文件"`).
    public var badgeLabel: String {
        switch self {
        case .command: return "/ 命令"
        case .skill: return "$ Skill"
        case .file: return "@ 文件"
        }
    }

    public init?(triggerCharacter: Character) {
        switch triggerCharacter {
        case "/": self = .command
        case "$": self = .skill
        case "@": self = .file
        default: return nil
        }
    }
}

/// Raw command or skill catalog entry stored in `SymbolManifestState` (`Models.kt:SymbolCandidateItemUi`).
public struct SymbolManifestItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { name.lowercased() }
    public let name: String
    public let description: String

    public init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }
}

/// 1:1 Android naming alias (`Models.kt:SymbolCandidateItemUi`).
public typealias SymbolCandidateItemUi = SymbolManifestItem

/// Resolved desktop symbol manifest (`/` commands, `$` skills, `@` relative workspace files)
/// with provenance flags (`fromCache`, `isDefaultFallback`).
public struct SymbolManifestState: Codable, Sendable, Equatable {
    /// Complete built-in offline slash command list matching Android `SymbolManifestState.DEFAULT_FALLBACK_COMMANDS`
    /// and Bridge `BUILTIN_DESKTOP_COMMANDS` (`bridge/src/symbol-manifest.mjs`).
    public static let defaultBuiltinCommands: [SymbolManifestItem] = [
        SymbolManifestItem(name: "swarm", description: "以多智能体蜂群模式并行拆解推进复杂任务"),
        SymbolManifestItem(name: "goal", description: "将后续内容设为本次目标，持续执行验收直至达成"),
        SymbolManifestItem(name: "plan", description: "在动手执行前先制定清晰的分步实施方案"),
        SymbolManifestItem(name: "grill-me", description: "通过交互式提问对齐设计决策与关键细节"),
        SymbolManifestItem(name: "boost", description: "启用深度思考、多视角权衡与严密验证模式"),
        SymbolManifestItem(name: "teamwork", description: "组建多自治智能体团队协作完成大型工程"),
        SymbolManifestItem(name: "learn", description: "提炼排错或配置经验并持久化为长期技能规则"),
        SymbolManifestItem(name: "compact", description: "压缩并摘要当前会话上下文以释放窗口空间"),
        SymbolManifestItem(name: "schedule", description: "设置一次性延时或周期性定时执行的指令"),
        SymbolManifestItem(name: "automation", description: "交互式创建后台周期性自动化工作流"),
        SymbolManifestItem(name: "browser", description: "调用内置浏览器访问网页与操作 Web 应用"),
        SymbolManifestItem(name: "plugin", description: "管理、启用、禁用或创建扩展插件包"),
        SymbolManifestItem(name: "usage", description: "查看当前模型配额余量与上下文消耗状态"),
        SymbolManifestItem(name: "mcp", description: "查看与管理 MCP 服务连接及可用工具"),
        SymbolManifestItem(name: "skills", description: "查看与管理桌面端当前已安装的技能清单"),
    ]

    /// Alias matching Android `SymbolManifestState.DEFAULT_FALLBACK_COMMANDS`.
    public static var defaultFallbackCommands: [SymbolManifestItem] { defaultBuiltinCommands }

    public var sessionId: String
    public var source: String
    public var workspacePath: String
    public var commands: [SymbolManifestItem]
    public var skills: [SymbolManifestItem]
    public var files: [String]
    public var fetchedAt: Int64
    public var fromCache: Bool
    public var isDefaultFallback: Bool

    public init(
        sessionId: String = "",
        source: String = "antigravity",
        workspacePath: String = "",
        commands: [SymbolManifestItem] = SymbolManifestState.defaultBuiltinCommands,
        skills: [SymbolManifestItem] = [],
        files: [String] = [],
        fetchedAt: Int64 = 0,
        fromCache: Bool = false,
        isDefaultFallback: Bool = true
    ) {
        self.sessionId = sessionId
        self.source = source
        self.workspacePath = workspacePath
        self.commands = commands
        self.skills = skills
        self.files = files
        self.fetchedAt = fetchedAt
        self.fromCache = fromCache
        self.isDefaultFallback = isDefaultFallback
    }
}

/// Filtered candidate row rendered in `SymbolAutocompletePopupView` and inserted on tap.
public struct SymbolCandidate: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String { "\(kind.rawValue):\(insertText)" }

    /// Trigger kind (`.command`, `.skill`, or `.file`).
    public let kind: SymbolTriggerKind
    /// Full prefixed token (e.g. `"/swarm"`, `"$ui-ux-pro-max"`, `"@bridge/src/index.mjs"`).
    public let token: String
    /// Primary display label (`"/swarm"`, `"$ui-ux-pro-max"`, or `"bridge/src/index.mjs"` for files).
    public let displayName: String
    /// Single-line description (empty string for workspace file paths).
    public let description: String
    /// Token text inserted before the trailing space (`"/swarm"`, `"$ui-ux-pro-max"`, `"@bridge/src/index.mjs"`).
    public let insertText: String

    public init(
        kind: SymbolTriggerKind,
        token: String,
        displayName: String,
        description: String = "",
        insertText: String
    ) {
        self.kind = kind
        self.token = token
        self.displayName = displayName
        self.description = description
        self.insertText = insertText
    }
}

/// Active symbol trigger detected immediately before the composer cursor.
public struct ActiveSymbolQuery: Sendable, Equatable, Hashable {
    public let kind: SymbolTriggerKind
    /// Text typed after the trigger character (e.g. `"sw"` for `"/sw"`).
    public let query: String
    /// Zero-based `Character` offset of the trigger symbol (`/` / `$` / `@`) in the input string.
    public let startOffset: Int
    /// Zero-based `Character` offset of the cursor (exclusive end of the active token).
    public let endOffset: Int
    /// Exact `Range<String.Index>` in the source `String` when detected by `detectActiveSymbolTrigger`.
    public let replaceRange: Range<String.Index>?

    /// Stable trigger identity matching Android `ActiveSymbolTrigger.signature` (`"$tokenStart:${kind.symbol}:$query"`).
    public var signature: String {
        "\(startOffset):\(kind.symbol):\(query)"
    }

    public init(
        kind: SymbolTriggerKind,
        query: String,
        startOffset: Int,
        endOffset: Int,
        replaceRange: Range<String.Index>? = nil
    ) {
        self.kind = kind
        self.query = query
        self.startOffset = max(0, startOffset)
        self.endOffset = max(self.startOffset, endOffset)
        self.replaceRange = replaceRange
    }

    /// Computes a clamped `Range<String.Index>` valid for `text` using character offsets.
    public func range(in text: String) -> Range<String.Index> {
        let count = text.count
        let clampedStart = min(max(0, startOffset), count)
        let clampedEnd = min(max(clampedStart, endOffset), count)
        let startIdx = text.index(text.startIndex, offsetBy: clampedStart)
        let endIdx = text.index(text.startIndex, offsetBy: clampedEnd)
        return startIdx..<endIdx
    }

    public static func == (lhs: ActiveSymbolQuery, rhs: ActiveSymbolQuery) -> Bool {
        lhs.kind == rhs.kind
            && lhs.query == rhs.query
            && lhs.startOffset == rhs.startOffset
            && lhs.endOffset == rhs.endOffset
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(query)
        hasher.combine(startOffset)
        hasher.combine(endOffset)
    }
}

/// Result of applying a selected `SymbolCandidate` into composer text.
public struct SymbolInsertionResult: Sendable, Equatable, Hashable {
    /// Updated composer text with `<insertText> ` applied at the active token range.
    public let text: String
    /// Updated zero-based `Character` cursor offset placed immediately after the trailing space.
    public let cursorOffset: Int

    public init(text: String, cursorOffset: Int) {
        self.text = text
        self.cursorOffset = max(0, cursorOffset)
    }
}

// MARK: - SymbolManifestStore (Memory + UserDefaults Cache & Pure Autocomplete Helpers)

/// Local memory + `UserDefaults` persistence and pure autocomplete engine for the Desktop Symbol Manifest
/// (`/` Commands, `$` Skills, `@` Files).
///
/// Resolution precedence:
/// 1. Fresh live manifest received from Bridge (`symbol.manifest.data`)
/// 2. Last persisted local cache (source-scoped commands/skills + workspace/session-scoped files)
/// 3. Built-in default command list (`SymbolManifestState.defaultBuiltinCommands`) when no cache exists yet
public final class SymbolManifestStore: @unchecked Sendable {
    public static let defaultBuiltinCommands: [SymbolManifestItem] = SymbolManifestState.defaultBuiltinCommands
    public static let appGroupSuiteName: String = "group.com.clawbridge.mobile"

    private static let keyPrefix = "clawbridge_symbol_manifest_v1_"
    private static let catalogKeyPrefix = "clawbridge_symbol_manifest_v1_catalog_"
    private static let filesKeyPrefix = "clawbridge_symbol_manifest_v1_files_"
    private static let globalLatestKey = "__latest__"

    private struct CachedCatalogEntry: Codable, Sendable {
        let commands: [SymbolManifestItem]
        let skills: [SymbolManifestItem]
        let fetchedAt: Int64
    }

    private struct CachedFilesEntry: Codable, Sendable {
        let workspacePath: String
        let files: [String]
        let fetchedAt: Int64
    }

    public let userDefaults: UserDefaults

    private let nowMsProvider: @Sendable () -> Int64
    private let lock = NSLock()
    private var catalogMemCache: [String: CachedCatalogEntry] = [:]
    private var filesMemCache: [String: CachedFilesEntry] = [:]

    public init(
        userDefaults: UserDefaults? = nil,
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.userDefaults = userDefaults ?? UserDefaults(suiteName: Self.appGroupSuiteName) ?? .standard
        self.nowMsProvider = nowMsProvider
    }

    // MARK: - Cache Resolution & Persistence

    /// Resolves the best available cached manifest (or built-in offline default commands if no cache exists yet).
    public func resolve(
        sessionId: String,
        source: String,
        workspacePath: String = ""
    ) -> SymbolManifestState {
        let srcKey = Self.normalizeSourceKey(source)
        let catalog = loadCatalogEntry(forKey: srcKey) ?? loadCatalogEntry(forKey: Self.globalLatestKey)
        let wsKey = Self.normalizeWorkspaceKey(workspacePath: workspacePath, sessionId: sessionId)
        let trimmedSessionId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)

        let filesEntry: CachedFilesEntry?
        if !wsKey.isEmpty {
            if let hit = loadFilesEntry(forKey: wsKey) {
                filesEntry = hit
            } else if !trimmedSessionId.isEmpty {
                filesEntry = loadFilesEntry(forKey: "sess:\(trimmedSessionId)")
            } else {
                filesEntry = nil
            }
        } else {
            filesEntry = nil
        }

        if let catalog, !catalog.commands.isEmpty {
            let resolvedWs: String
            if let cachedWs = filesEntry?.workspacePath, !cachedWs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedWs = cachedWs
            } else {
                resolvedWs = workspacePath
            }
            return SymbolManifestState(
                sessionId: sessionId,
                source: srcKey,
                workspacePath: resolvedWs,
                commands: catalog.commands,
                skills: catalog.skills,
                files: filesEntry?.files ?? [],
                fetchedAt: max(catalog.fetchedAt, filesEntry?.fetchedAt ?? 0),
                fromCache: true,
                isDefaultFallback: false
            )
        }

        return SymbolManifestState(
            sessionId: sessionId,
            source: srcKey,
            workspacePath: workspacePath,
            commands: SymbolManifestState.defaultBuiltinCommands,
            skills: [],
            files: filesEntry?.files ?? [],
            fetchedAt: filesEntry?.fetchedAt ?? 0,
            fromCache: filesEntry != nil,
            isDefaultFallback: true
        )
    }

    /// Evaluates the full 3-tier precedence order: live manifest -> cached manifest -> built-in defaults.
    public func resolveEffective(
        liveManifest: SymbolManifestState?,
        sessionId: String,
        source: String,
        workspacePath: String = ""
    ) -> SymbolManifestState {
        if let live = liveManifest, !live.fromCache, !live.isDefaultFallback, !live.commands.isEmpty {
            let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanSid.isEmpty || live.sessionId.isEmpty || live.sessionId == cleanSid {
                return live
            }
        }
        return resolve(sessionId: sessionId, source: source, workspacePath: workspacePath)
    }

    /// Persists a live server manifest (`symbol.manifest.data`) into both L1 memory and `UserDefaults`,
    /// returning the normalized live `SymbolManifestState` (`fromCache == false`, `isDefaultFallback == false`).
    @discardableResult
    public func saveFromServer(_ manifest: SymbolManifestState) -> SymbolManifestState {
        let srcKey = Self.normalizeSourceKey(manifest.source)
        let normalizedCommands = Self.normalizeItems(manifest.commands)
        let effectiveCommands = normalizedCommands.isEmpty
            ? SymbolManifestState.defaultBuiltinCommands
            : normalizedCommands
        let normalizedSkills = Self.normalizeItems(manifest.skills)
        let normalizedFiles = Self.normalizeFiles(manifest.files)
        let ts = manifest.fetchedAt > 0 ? manifest.fetchedAt : nowMsProvider()

        let catalogEntry = CachedCatalogEntry(
            commands: effectiveCommands,
            skills: normalizedSkills,
            fetchedAt: ts
        )
        let filesEntry = CachedFilesEntry(
            workspacePath: manifest.workspacePath,
            files: normalizedFiles,
            fetchedAt: ts
        )

        let wsKey = Self.normalizeWorkspaceKey(workspacePath: manifest.workspacePath, sessionId: manifest.sessionId)
        let sid = manifest.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)

        let encoder = JSONEncoder()
        let catalogData = try? encoder.encode(catalogEntry)
        let filesData = try? encoder.encode(filesEntry)

        lock.lock()
        catalogMemCache[srcKey] = catalogEntry
        catalogMemCache[Self.globalLatestKey] = catalogEntry
        if !wsKey.isEmpty {
            filesMemCache[wsKey] = filesEntry
        }
        if !sid.isEmpty {
            filesMemCache["sess:\(sid)"] = filesEntry
        }
        lock.unlock()

        if let catalogData {
            userDefaults.set(catalogData, forKey: Self.catalogKeyPrefix + srcKey)
            userDefaults.set(catalogData, forKey: Self.catalogKeyPrefix + Self.globalLatestKey)
        }
        if let filesData {
            if !wsKey.isEmpty {
                userDefaults.set(filesData, forKey: Self.filesKeyPrefix + wsKey)
            }
            if !sid.isEmpty {
                userDefaults.set(filesData, forKey: Self.filesKeyPrefix + "sess:\(sid)")
            }
        }

        return SymbolManifestState(
            sessionId: manifest.sessionId,
            source: srcKey,
            workspacePath: manifest.workspacePath,
            commands: effectiveCommands,
            skills: normalizedSkills,
            files: normalizedFiles,
            fetchedAt: ts,
            fromCache: false,
            isDefaultFallback: false
        )
    }

    /// Clears all symbol manifest memory and persisted cache entries without touching unrelated `UserDefaults` keys.
    public func clearAll() {
        lock.lock()
        catalogMemCache.removeAll()
        filesMemCache.removeAll()
        lock.unlock()

        for key in userDefaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            userDefaults.removeObject(forKey: key)
        }
    }

    /// Alias matching Android `SymbolManifestStore.clearAllForTesting()`.
    public func clearAllForTesting() {
        clearAll()
    }

    // MARK: - Pure Static Autocomplete Engine

    /// Detects an active `/`, `$`, or `@` token immediately preceding `cursorOffset` (defaulting to end-of-text).
    /// Only triggers at start-of-input, start-of-line, or right after whitespace — never mid-word, in URLs,
    /// or inside email addresses.
    public static func detectActiveSymbolTrigger(
        in text: String,
        cursorOffset: Int? = nil
    ) -> ActiveSymbolQuery? {
        guard !text.isEmpty else { return nil }
        let chars = Array(text)
        let cursor = min(max(0, cursorOffset ?? chars.count), chars.count)
        guard cursor > 0 else { return nil }

        var i = cursor - 1
        while i >= 0 && !isTriggerBoundaryWhitespace(chars[i]) {
            i -= 1
        }
        let tokenStart = i + 1
        guard tokenStart < cursor else { return nil }
        if tokenStart > 0 && !isTriggerBoundaryWhitespace(chars[tokenStart - 1]) {
            return nil
        }

        guard let kind = SymbolTriggerKind(triggerCharacter: chars[tokenStart]) else {
            return nil
        }

        let queryChars = chars[(tokenStart + 1)..<cursor]
        let query = String(queryChars)
        let startIdx = text.index(text.startIndex, offsetBy: tokenStart)
        let endIdx = text.index(text.startIndex, offsetBy: cursor)

        return ActiveSymbolQuery(
            kind: kind,
            query: query,
            startOffset: tokenStart,
            endOffset: cursor,
            replaceRange: startIdx..<endIdx
        )
    }

    /// Filters manifest candidates in real time by case-insensitive prefix matching,
    /// mirroring Android `filterSymbolSuggestions` 1:1.
    public static func filterCandidates(
        kind: SymbolTriggerKind,
        query: String,
        manifest: SymbolManifestState,
        maxFileItems: Int = 80
    ) -> [SymbolCandidate] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let qLower = q.lowercased()

        switch kind {
        case .command:
            return manifest.commands
                .filter { qLower.isEmpty || $0.name.lowercased().hasPrefix(qLower) }
                .map { item in
                    let fullToken = "/\(item.name)"
                    return SymbolCandidate(
                        kind: .command,
                        token: fullToken,
                        displayName: fullToken,
                        description: item.description,
                        insertText: fullToken
                    )
                }

        case .skill:
            return manifest.skills
                .filter { qLower.isEmpty || $0.name.lowercased().hasPrefix(qLower) }
                .map { item in
                    let fullToken = "$\(item.name)"
                    return SymbolCandidate(
                        kind: .skill,
                        token: fullToken,
                        displayName: fullToken,
                        description: item.description,
                        insertText: fullToken
                    )
                }

        case .file:
            let limit = max(1, maxFileItems)
            let normalized = normalizeFiles(manifest.files)
            let matchedPaths: [String]

            if qLower.isEmpty {
                matchedPaths = Array(normalized.prefix(limit))
            } else {
                var qNorm = q.replacingOccurrences(of: "\\", with: "/")
                while qNorm.hasPrefix("/") {
                    qNorm.removeFirst()
                }
                let qNormLower = qNorm.lowercased()
                var seen = Set<String>()
                var out: [String] = []

                // 1. Direct relative-path prefix match
                for path in normalized {
                    if path.lowercased().hasPrefix(qNormLower), seen.insert(path).inserted {
                        out.append(path)
                        if out.count >= limit { break }
                    }
                }

                // 2. File basename prefix match when user types filename directly after `@`
                if out.count < limit && !qNormLower.contains("/") {
                    for path in normalized {
                        let base: String
                        if let slashIdx = path.lastIndex(of: "/") {
                            base = String(path[path.index(after: slashIdx)...])
                        } else {
                            base = path
                        }
                        if base.lowercased().hasPrefix(qNormLower), seen.insert(path).inserted {
                            out.append(path)
                            if out.count >= limit { break }
                        }
                    }
                }
                matchedPaths = out
            }

            return matchedPaths.map { relPath in
                let fullToken = "@\(relPath)"
                return SymbolCandidate(
                    kind: .file,
                    token: fullToken,
                    displayName: relPath,
                    description: "",
                    insertText: fullToken
                )
            }
        }
    }

    /// Convenience overload taking an `ActiveSymbolQuery` directly.
    public static func filterCandidates(
        for activeQuery: ActiveSymbolQuery,
        manifest: SymbolManifestState,
        maxFileItems: Int = 80
    ) -> [SymbolCandidate] {
        filterCandidates(
            kind: activeQuery.kind,
            query: activeQuery.query,
            manifest: manifest,
            maxFileItems: maxFileItems
        )
    }

    /// Replaces the active symbol token range in `text` with `candidate.insertText + " "`
    /// (avoiding duplicate space if followed by space) and returns updated text + cursor offset
    /// placed immediately after the trailing space so chained tokens (`/swarm /goal $skill `) work seamlessly.
    public static func applyCandidateInsertion(
        text: String,
        query: ActiveSymbolQuery,
        candidate: SymbolCandidate
    ) -> SymbolInsertionResult {
        let chars = Array(text)
        let start = min(max(0, query.startOffset), chars.count)
        let end = min(max(start, query.endOffset), chars.count)

        let before = String(chars[0..<start])
        let afterSlice = chars[end..<chars.count]
        let after: String
        if let firstAfter = afterSlice.first, firstAfter == " " {
            after = String(afterSlice.dropFirst())
        } else {
            after = String(afterSlice)
        }

        let inserted = candidate.insertText.hasSuffix(" ")
            ? candidate.insertText
            : "\(candidate.insertText) "
        let nextText = before + inserted + after
        let nextCursor = before.count + inserted.count
        return SymbolInsertionResult(text: nextText, cursorOffset: nextCursor)
    }

    // MARK: - Normalization & Internal Persistence Helpers

    /// Normalizes command or skill entries: trims whitespace, strips leading `/` or `$`,
    /// skips blank names, and deduplicates case-insensitively while preserving order.
    public static func normalizeItems(_ raw: [SymbolManifestItem]) -> [SymbolManifestItem] {
        var seen = Set<String>()
        var out: [SymbolManifestItem] = []
        out.reserveCapacity(raw.count)

        for item in raw {
            var name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("/") || name.hasPrefix("$") {
                name.removeFirst()
            }
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            guard seen.insert(key).inserted else { continue }
            let desc = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(SymbolManifestItem(name: name, description: desc))
        }
        return out
    }

    /// Normalizes workspace file paths: trims whitespace, converts `\` to `/`, strips leading `/`,
    /// skips blanks, and deduplicates preserving order.
    public static func normalizeFiles(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(raw.count)

        for entry in raw {
            var clean = entry
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\", with: "/")
            while clean.hasPrefix("/") {
                clean.removeFirst()
            }
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            out.append(clean)
        }
        return out
    }

    private static func isTriggerBoundaryWhitespace(_ ch: Character) -> Bool {
        ch.isWhitespace || ch.isNewline
    }

    private static func normalizeSourceKey(_ source: String) -> String {
        let clean = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clean.isEmpty ? "antigravity" : clean
    }

    private static func normalizeWorkspaceKey(workspacePath: String, sessionId: String) -> String {
        var cleanWs = workspacePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        while cleanWs.hasSuffix("/") {
            cleanWs.removeLast()
        }
        let lowerWs = cleanWs.lowercased()
        if !lowerWs.isEmpty {
            return "ws:\(lowerWs)"
        }
        let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanSid.isEmpty ? "" : "sess:\(cleanSid)"
    }

    private func loadCatalogEntry(forKey key: String) -> CachedCatalogEntry? {
        lock.lock()
        if let hit = catalogMemCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let data = userDefaults.data(forKey: Self.catalogKeyPrefix + key),
              let parsed = try? JSONDecoder().decode(CachedCatalogEntry.self, from: data),
              !(parsed.commands.isEmpty && parsed.skills.isEmpty) else {
            return nil
        }

        let sanitized = CachedCatalogEntry(
            commands: Self.normalizeItems(parsed.commands),
            skills: Self.normalizeItems(parsed.skills),
            fetchedAt: parsed.fetchedAt
        )
        guard !(sanitized.commands.isEmpty && sanitized.skills.isEmpty) else {
            return nil
        }

        lock.lock()
        catalogMemCache[key] = sanitized
        lock.unlock()
        return sanitized
    }

    private func loadFilesEntry(forKey key: String) -> CachedFilesEntry? {
        lock.lock()
        if let hit = filesMemCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let data = userDefaults.data(forKey: Self.filesKeyPrefix + key),
              let parsed = try? JSONDecoder().decode(CachedFilesEntry.self, from: data) else {
            return nil
        }

        let sanitized = CachedFilesEntry(
            workspacePath: parsed.workspacePath,
            files: Self.normalizeFiles(parsed.files),
            fetchedAt: parsed.fetchedAt
        )

        lock.lock()
        filesMemCache[key] = sanitized
        lock.unlock()
        return sanitized
    }
}
