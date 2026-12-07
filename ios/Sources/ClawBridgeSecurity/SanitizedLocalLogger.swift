import Foundation

/// Severity levels for `SanitizedLocalLogger`.
public enum DiagnosticLogLevel: String, Sendable, Equatable, Codable {
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

/// Rolling, size-bounded, regex-sanitized local diagnostic logger for ClawBridge iOS.
///
/// Security guarantees (Alignment Spec §4, §5.1 & `bridge/src/logger.mjs` parity):
///   1. Mandatory regex scrubbing of all 64-character hex tokens (`deviceToken`, `lanToken`, `pinHash`, SHA-256 digests).
///   2. Mandatory scrubbing of JSON / key-value / query / header secrets (`deviceToken`, `lanToken`, `pinHash`, `pinSalt`,
///      `pin`, `pairCode`, `issuedToken`, `accessToken`, `refreshToken`, `csrf_token`, `x-dsh-auth-token`, `Bearer ...`).
///   3. Optional live secret feed from `KeychainVault.activeRedactionSecrets()` so exact vault values (including 32-hex `pinSalt`)
///      can never enter memory or disk logs.
///   4. Rolling 7-day daily files + 1 MB ring truncation per file + 200-line in-memory ring buffer + one-click sanitized export.
public final class SanitizedLocalLogger: @unchecked Sendable {
    private static let jsonQuotedSecretRegex = try! NSRegularExpression(
        pattern: #"\\*"(deviceToken|device_token|lanToken|lan_token|pinHash|pin_hash|pinSalt|pin_salt|pin|pairCode|pair_code|issuedToken|accessToken|refreshToken|access_token|refresh_token|csrf_token|x-dsh-auth-token|token)\\*"\s*:\s*\\*"[^"\\]*\\*""#,
        options: [.caseInsensitive]
    )

    private static let jsonUnquotedPinRegex = try! NSRegularExpression(
        pattern: #"\\*"(pin|pairCode|pair_code)\\*"\s*:\s*[0-9]{4,8}\b"#,
        options: [.caseInsensitive]
    )

    private static let urlEncodedSecretRegex = try! NSRegularExpression(
        pattern: #"\b(deviceToken|device_token|lanToken|lan_token|pinHash|pin_hash|pinSalt|pin_salt|pin|pairCode|pair_code|issuedToken|accessToken|refreshToken|access_token|refresh_token|csrf_token|x-dsh-auth-token|token)(?:%3[dDaA]|%22%3[aA]%22)([^&\s"'\\]+)"#,
        options: [.caseInsensitive]
    )

    private static let keyValueSecretRegex = try! NSRegularExpression(
        pattern: #"\b(deviceToken|device_token|lanToken|lan_token|pinHash|pin_hash|pinSalt|pin_salt|pin|pairCode|pair_code|issuedToken|accessToken|refreshToken|access_token|refresh_token|csrf_token|x-dsh-auth-token|token)\s*[:=]\s*("[^"]*"|'[^']*'|[^\s,&\}\]\)]+)"#,
        options: [.caseInsensitive]
    )

    private static let cliCsrfRegex = try! NSRegularExpression(
        pattern: #"(--csrf_token[=\s]+)([A-Za-z0-9_-]+)"#,
        options: [.caseInsensitive]
    )

    private static let bearerTokenRegex = try! NSRegularExpression(
        pattern: #"(Bearer\s+)[A-Za-z0-9._~+/=-]+"#,
        options: [.caseInsensitive]
    )

    private static let hex64TokenRegex = try! NSRegularExpression(
        pattern: #"(?<![a-fA-F0-9])[a-fA-F0-9]{64}(?![a-fA-F0-9])"#,
        options: []
    )

    public let logDirectoryURL: URL
    public let retentionDays: Int
    public let maxMemoryLines: Int
    public let maxBytesPerFile: Int

    private let secretProvider: (@Sendable () -> [String])?
    private let nowProvider: @Sendable () -> Date
    private let lock = NSLock()
    private var memoryBuffer: [String] = []
    private var lastPrunedDayKey: String = ""

    public init(
        logDirectoryURL: URL = SanitizedLocalLogger.defaultLogDirectoryURL(),
        retentionDays: Int = 7,
        maxMemoryLines: Int = 200,
        maxBytesPerFile: Int = 1_048_576,
        secretProvider: (@Sendable () -> [String])? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.logDirectoryURL = logDirectoryURL
        self.retentionDays = max(1, retentionDays)
        self.maxMemoryLines = max(10, maxMemoryLines)
        self.maxBytesPerFile = max(65_536, maxBytesPerFile)
        self.secretProvider = secretProvider
        self.nowProvider = nowProvider
    }

    public static func defaultLogDirectoryURL() -> URL {
        if let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SecurityStoreConstants.appGroupIdentifier
        ) {
            return groupURL.appendingPathComponent("ClawBridgeLogs", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("ClawBridge/logs", isDirectory: true)
    }

    /// Pure deterministic sanitizer stripping all 64-char hex tokens, named credential fields, Bearer tokens,
    /// CSRF flags, and caller-provided dynamic secret values.
    public static func sanitize(_ raw: String, extraSecrets: [String] = []) -> String {
        guard !raw.isEmpty else { return "" }
        var output = raw

        for secret in extraSecrets {
            let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 6 {
                output = output.replacingOccurrences(
                    of: trimmed,
                    with: "[REDACTED]",
                    options: [.caseInsensitive]
                )
            }
        }

        output = replacingMatches(
            in: output,
            regex: jsonQuotedSecretRegex,
            withTemplate: #""$1":"[REDACTED]""#
        )
        output = replacingMatches(
            in: output,
            regex: jsonUnquotedPinRegex,
            withTemplate: #""$1":"[REDACTED]""#
        )
        output = replacingMatches(
            in: output,
            regex: urlEncodedSecretRegex,
            withTemplate: "$1=[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            regex: keyValueSecretRegex,
            withTemplate: "$1=[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            regex: cliCsrfRegex,
            withTemplate: "$1[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            regex: bearerTokenRegex,
            withTemplate: "$1[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            regex: hex64TokenRegex,
            withTemplate: "[REDACTED_TOKEN]"
        )

        return output
    }

    // MARK: - Logging Entrypoints

    public func info(_ scope: String, _ message: String, meta: [String: String]? = nil) {
        log(.info, scope: scope, message: message, meta: meta)
    }

    public func warn(_ scope: String, _ message: String, meta: [String: String]? = nil) {
        log(.warn, scope: scope, message: message, meta: meta)
    }

    public func error(_ scope: String, _ message: String, meta: [String: String]? = nil) {
        log(.error, scope: scope, message: message, meta: meta)
    }

    public func log(
        _ level: DiagnosticLogLevel,
        scope: String,
        message: String,
        meta: [String: String]? = nil
    ) {
        let now = nowProvider()
        let extraSecrets = secretProvider?() ?? []
        let cleanScope = Self.sanitize(scope, extraSecrets: extraSecrets)
        let cleanMessage = Self.sanitize(message, extraSecrets: extraSecrets)

        var metaSuffix = ""
        if let meta = meta, !meta.isEmpty {
            if let metaData = try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]),
               let metaRaw = String(data: metaData, encoding: .utf8) {
                metaSuffix = " " + Self.sanitize(metaRaw, extraSecrets: extraSecrets)
            }
        }

        let isoTimestamp = Self.formatISO8601(now)
        let shortTime = Self.formatHHMMSS(now)
        let dayKey = Self.formatYYYYMMDD(now)

        let memoryLine = "[\(shortTime)] [\(level.rawValue)] [\(cleanScope)] \(cleanMessage)\(metaSuffix)"
        let diskLine = "[\(isoTimestamp)] [\(level.rawValue)] [\(cleanScope)] \(cleanMessage)\(metaSuffix)\n"

        lock.lock()
        defer { lock.unlock() }

        memoryBuffer.append(memoryLine)
        if memoryBuffer.count > maxMemoryLines {
            memoryBuffer.removeFirst(memoryBuffer.count - maxMemoryLines)
        }

        if dayKey != lastPrunedDayKey {
            lastPrunedDayKey = dayKey
            pruneExpiredLogFilesLocked(now: now)
        }

        appendToDailyRingFileLocked(dayKey: dayKey, line: diskLine)
    }

    // MARK: - Inspection & Export

    /// Returns a thread-safe snapshot of recent in-memory sanitized log lines (oldest to newest).
    public func recentLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return memoryBuffer
    }

    /// Exports combined sanitized diagnostic logs from rolling disk files (or memory fallback) with optional safe metadata header.
    public func exportSanitizedLogText(headerMeta: [String: String] = [:]) -> String {
        let extraSecrets = secretProvider?() ?? []
        lock.lock()
        let diskContent = readAllPersistedLogFilesLocked()
        let memFallback = memoryBuffer.joined(separator: "\n")
        lock.unlock()

        var sections: [String] = []
        sections.append("=== ClawBridge iOS Sanitized Diagnostics ===")
        sections.append("exportedAt: \(Self.formatISO8601(nowProvider()))")
        for key in headerMeta.keys.sorted() {
            if let val = headerMeta[key] {
                let safeLine = Self.sanitize("\(key): \(val)", extraSecrets: extraSecrets)
                sections.append(safeLine)
            }
        }
        sections.append("============================================")

        let rawBody = diskContent.isEmpty ? memFallback : diskContent
        let finalSafeBody = Self.sanitize(rawBody, extraSecrets: extraSecrets)
        if !finalSafeBody.isEmpty {
            sections.append(finalSafeBody)
        }
        return sections.joined(separator: "\n")
    }

    /// Writes the sanitized diagnostic log bundle to a temporary file URL ready for `ShareLink` / `UIActivityViewController`.
    public func exportToTemporaryFile(
        fileName: String = "clawbridge-ios-diagnostics.log",
        headerMeta: [String: String] = [:]
    ) throws -> URL {
        let safeFileName = fileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeExports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let targetURL = exportDir.appendingPathComponent(
            safeFileName.isEmpty ? "clawbridge-ios-diagnostics.log" : safeFileName
        )
        let content = exportSanitizedLogText(headerMeta: headerMeta)
        guard let data = content.data(using: .utf8) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: targetURL, options: [.atomic])
        return targetURL
    }

    /// Clears both the in-memory log buffer and persisted log files on disk.
    public func clearLogs() {
        lock.lock()
        defer { lock.unlock() }
        memoryBuffer.removeAll()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: logDirectoryURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in urls where url.lastPathComponent.hasPrefix("clawbridge-ios-") && url.pathExtension == "log" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Private File Ring Helpers

    private func appendToDailyRingFileLocked(dayKey: String, line: String) {
        guard let lineData = line.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        let fileURL = logDirectoryURL.appendingPathComponent("clawbridge-ios-\(dayKey).log")

        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
            }
            enforceRingFileSizeCapLocked(fileURL: fileURL)
        } else {
            #if os(iOS) || os(tvOS) || os(watchOS)
            try? lineData.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try? lineData.write(to: fileURL, options: [.atomic])
            #endif
        }
    }

    private func enforceRingFileSizeCapLocked(fileURL: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = attrs[.size] as? Int,
              fileSize > maxBytesPerFile,
              let fullData = try? Data(contentsOf: fileURL) else {
            return
        }

        let keepBytes = maxBytesPerFile / 2
        guard fullData.count > keepBytes else { return }
        let suffixSlice = fullData.suffix(keepBytes)
        // Align to next newline so we never leave a partial UTF-8 character or broken line at the head
        let alignedData: Data
        if let firstNewline = suffixSlice.firstIndex(of: 0x0A), firstNewline < suffixSlice.endIndex {
            let nextStart = suffixSlice.index(after: firstNewline)
            alignedData = Data(suffixSlice[nextStart...])
        } else {
            alignedData = Data(suffixSlice)
        }

        #if os(iOS) || os(tvOS) || os(watchOS)
        try? alignedData.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? alignedData.write(to: fileURL, options: [.atomic])
        #endif
    }

    private func pruneExpiredLogFilesLocked(now: Date) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: logDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let cutoff = now.addingTimeInterval(-TimeInterval(retentionDays * 24 * 60 * 60))
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix("clawbridge-ios-"), name.hasSuffix(".log") else { continue }
            if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
               let modDate = values.contentModificationDate,
               modDate < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func readAllPersistedLogFilesLocked() -> String {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: logDirectoryURL,
            includingPropertiesForKeys: nil
        ) else { return "" }

        let logFiles = urls
            .filter { $0.lastPathComponent.hasPrefix("clawbridge-ios-") && $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var combined: [String] = []
        for fileURL in logFiles {
            if let text = try? String(contentsOf: fileURL, encoding: .utf8), !text.isEmpty {
                combined.append(text.trimmingCharacters(in: .newlines))
            }
        }
        return combined.joined(separator: "\n")
    }

    private static func replacingMatches(
        in input: String,
        regex: NSRegularExpression,
        withTemplate template: String
    ) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func formatYYYYMMDD(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private static func formatHHMMSS(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
    }
}

/// Alignment Spec §6 alias.
public typealias SanitizedLogger = SanitizedLocalLogger
