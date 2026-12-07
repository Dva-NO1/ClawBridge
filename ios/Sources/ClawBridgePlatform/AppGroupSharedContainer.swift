import Foundation
import ClawBridgeProtocol

#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - App Group & DeepLink Constants

public enum AppGroupConstants {
    public static let suiteName: String = "group.com.clawbridge.mobile"
    public static let urlScheme: String = "clawbridge"
    public static let widgetKind: String = "ClawBridgeStatusWidget"
    public static let refreshTaskIdentifier: String = "com.clawbridge.mobile.refresh"
    public static let syncTaskIdentifier: String = "com.clawbridge.mobile.sync"
    public static let maxIdempotencyRingSize: Int = 500
    public static let maxRecentSessionsSnapshotCount: Int = 40
    public static let maxUploadFileBytes: Int64 = Int64(ProtocolConstants.maxUploadBytes)
    public static let uploadChunkRawBytes: Int = ProtocolConstants.chunkRawBytes
    public static let defaultDndStart: String = "23:30"
    public static let defaultDndEnd: String = "07:00"
}

// MARK: - Widget Timeline Reload Helper

public enum WidgetTimelineReloader {
    public static func reloadAll() {
        #if canImport(WidgetKit)
        if #available(iOS 16.0, macOS 13.0, *) {
            WidgetCenter.shared.reloadTimelines(ofKind: AppGroupConstants.widgetKind)
        }
        #endif
    }
}

// MARK: - Widget Connection Summary Snapshot (Mirrors Android RelayForegroundService Status Notification)

public struct WidgetConnectionSummarySnapshot: Codable, Sendable, Equatable {
    public let connectionMode: ConnectionMode
    public let isConnected: Bool
    public let isPaired: Bool
    public let desktopOnline: Bool
    public let latencyMs: Int?
    public let networkLabel: String
    public let lanHost: String
    public let updatedAtMs: Int64

    public init(
        connectionMode: ConnectionMode = .wan,
        isConnected: Bool = false,
        isPaired: Bool = false,
        desktopOnline: Bool = false,
        latencyMs: Int? = nil,
        networkLabel: String = "外网中继",
        lanHost: String = "",
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.connectionMode = connectionMode
        self.isConnected = isConnected
        self.isPaired = isPaired
        self.desktopOnline = desktopOnline
        self.latencyMs = latencyMs
        self.networkLabel = networkLabel
        self.lanHost = lanHost
        self.updatedAtMs = updatedAtMs
    }

    /// 1:1 status copy parity with Android `RelayForegroundService.buildStatusNotification`.
    public var statusHeadline: String {
        if connectionMode == .lan {
            if isConnected && isPaired && desktopOnline {
                let rtt = latencyMs.map { " · \($0)ms" } ?? ""
                let host = lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "局域网" : lanHost
                return "内网直连在线\(rtt) (\(host))"
            }
            if isConnected && !isPaired {
                return "内网已发现电脑 · 待配对"
            }
            return "内网未连接"
        } else {
            if isConnected && isPaired && desktopOnline {
                let rtt = latencyMs.map { " · \($0)ms" } ?? ""
                let net = networkLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "WAN" : networkLabel
                return "桌面在线\(rtt) (\(net))"
            }
            if isConnected && isPaired && !desktopOnline {
                return "中继已连 · 桌面桥离线"
            }
            if isConnected && !isPaired {
                return "中继已连 · 待配对"
            }
            return "后台挂起 · 点此秒连同步"
        }
    }
}

// MARK: - DeepLink Route (Notifications / ShareExtension / Widget / AppIntents -> Main App)

public enum ApprovalDeepLinkAction: String, Codable, Sendable, Equatable {
    case approveWithPin = "approve_pin"
    case reject = "reject"
}

public enum DeepLinkRoute: Codable, Sendable, Equatable {
    case openSession(sessionId: String, source: String)
    case openApprovalsDashboard
    case approvalPrompt(
        approvalId: String,
        sessionId: String,
        source: String,
        riskLevel: RiskLevel,
        requestedAction: ApprovalDeepLinkAction
    )
    case consumeShareQueue(batchId: String?, targetSessionId: String?, targetSource: String?)
    case quickCommandGate(sessionId: String, source: String, commandKey: QuickCommandKey)
    case openSettings(section: String?)

    public func toURL() -> URL? {
        var components = URLComponents()
        components.scheme = AppGroupConstants.urlScheme

        switch self {
        case let .openSession(sessionId, source):
            components.host = "session"
            components.queryItems = [
                URLQueryItem(name: "sessionId", value: sessionId),
                URLQueryItem(name: "source", value: source),
            ]

        case .openApprovalsDashboard:
            components.host = "approvals"

        case let .approvalPrompt(approvalId, sessionId, source, riskLevel, requestedAction):
            components.host = "approval"
            components.queryItems = [
                URLQueryItem(name: "approvalId", value: approvalId),
                URLQueryItem(name: "sessionId", value: sessionId),
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "risk", value: riskLevel.rawValue),
                URLQueryItem(name: "action", value: requestedAction.rawValue),
            ]

        case let .consumeShareQueue(batchId, targetSessionId, targetSource):
            components.host = "share-enqueue"
            var items: [URLQueryItem] = []
            if let batchId, !batchId.isEmpty {
                items.append(URLQueryItem(name: "batchId", value: batchId))
            }
            if let targetSessionId, !targetSessionId.isEmpty {
                items.append(URLQueryItem(name: "sessionId", value: targetSessionId))
            }
            if let targetSource, !targetSource.isEmpty {
                items.append(URLQueryItem(name: "source", value: targetSource))
            }
            components.queryItems = items.isEmpty ? nil : items

        case let .quickCommandGate(sessionId, source, commandKey):
            components.host = "quick-command"
            components.queryItems = [
                URLQueryItem(name: "sessionId", value: sessionId),
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "commandKey", value: commandKey.rawValue),
            ]

        case let .openSettings(section):
            components.host = "settings"
            if let section, !section.isEmpty {
                components.queryItems = [URLQueryItem(name: "section", value: section)]
            }
        }

        return components.url
    }

    public static let maxDeepLinkParamLength: Int = 256

    private static let suspiciousInjectionQueryKeys: Set<String> = [
        "autoapprove", "auto_approve", "pinverified", "pin_verified",
        "bypasspin", "bypass_pin", "executenow", "execute_now", "skipauth",
    ]

    private static func sanitizeQueryParam(_ raw: String?, maxLength: Int = maxDeepLinkParamLength) -> String? {
        guard let raw else { return nil }
        // Strip ASCII control characters (\x00-\x1F, \x7F)
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.unicodeScalars.count <= maxLength else {
            return nil
        }
        return cleaned
    }

    private static func sanitizeSafeBatchIdentifier(_ raw: String?) -> String? {
        guard let cleaned = sanitizeQueryParam(raw, maxLength: 128) else { return nil }
        // Block path traversal or directory separator injection (`..`, `/`, `\`)
        if cleaned.contains("..") || cleaned.contains("/") || cleaned.contains("\\") {
            return nil
        }
        return cleaned
    }

    public static func parse(_ url: URL) -> DeepLinkRoute? {
        guard url.scheme?.lowercased() == AppGroupConstants.urlScheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }

        let rawItems = components.queryItems ?? []
        var queryMap: [String: String] = [:]
        var hasSuspiciousAutoApproveFlag = false

        for item in rawItems {
            let lowerName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if suspiciousInjectionQueryKeys.contains(lowerName) {
                hasSuspiciousAutoApproveFlag = true
                continue
            }
            if let value = item.value {
                queryMap[item.name] = value
            }
        }

        switch host {
        case "session":
            guard let sessionId = sanitizeQueryParam(queryMap["sessionId"]) else {
                return nil
            }
            let source = EngineSource.fromWire(sanitizeQueryParam(queryMap["source"], maxLength: 32)).rawValue
            return .openSession(sessionId: sessionId, source: source)

        case "approvals":
            return .openApprovalsDashboard

        case "approval":
            guard let approvalId = sanitizeQueryParam(queryMap["approvalId"]) else {
                return nil
            }
            // If sessionId was explicitly provided but exceeds max length or is control-char garbage, reject malformed URL
            let sessionId: String
            if let rawSid = queryMap["sessionId"], !rawSid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let validSid = sanitizeQueryParam(rawSid) else { return nil }
                sessionId = validSid
            } else {
                sessionId = ""
            }
            let source = EngineSource.fromWire(sanitizeQueryParam(queryMap["source"], maxLength: 32)).rawValue
            // Security Defense:
            // 1) DeepLink NEVER auto-approves anything — it only opens the interactive prompt.
            // 2) If any suspicious query parameter (`autoApprove=1`, `pinVerified=true`, etc.) was injected,
            //    force Fail-Closed escalation to `.high` even if `?risk=low` was spoofed!
            let risk: RiskLevel = (!hasSuspiciousAutoApproveFlag && queryMap["risk"]?.lowercased() == RiskLevel.low.rawValue)
                ? .low
                : .high
            let action = ApprovalDeepLinkAction(rawValue: queryMap["action"] ?? "") ?? .approveWithPin
            return .approvalPrompt(
                approvalId: approvalId,
                sessionId: sessionId,
                source: source,
                riskLevel: risk,
                requestedAction: action
            )

        case "share-enqueue":
            if let rawBatch = queryMap["batchId"], !rawBatch.isEmpty, sanitizeSafeBatchIdentifier(rawBatch) == nil {
                return nil
            }
            let safeBatch = sanitizeSafeBatchIdentifier(queryMap["batchId"])
            let safeSession = sanitizeQueryParam(queryMap["sessionId"])
            let safeSource = sanitizeQueryParam(queryMap["source"], maxLength: 32)
                .map { EngineSource.fromWire($0).rawValue }
            return .consumeShareQueue(
                batchId: safeBatch,
                targetSessionId: safeSession,
                targetSource: safeSource
            )

        case "quick-command":
            guard let sessionId = sanitizeQueryParam(queryMap["sessionId"]),
                  let keyRaw = sanitizeQueryParam(queryMap["commandKey"], maxLength: 32),
                  let commandKey = QuickCommandKey(rawValue: keyRaw)
            else {
                return nil
            }
            let source = EngineSource.fromWire(sanitizeQueryParam(queryMap["source"], maxLength: 32)).rawValue
            return .quickCommandGate(sessionId: sessionId, source: source, commandKey: commandKey)

        case "settings":
            return .openSettings(section: sanitizeQueryParam(queryMap["section"], maxLength: 64))

        default:
            return nil
        }
    }
}

// MARK: - App Group Notification & Security Summary Preferences

public struct PlatformNotificationPreferences: Codable, Sendable, Equatable {
    public var notificationsEnabled: Bool
    public var taskDoneNotifyEnabled: Bool
    public var dndEnabled: Bool
    public var dndStart: String
    public var dndEnd: String
    public var requirePinForSend: Bool
    public var biometricUnlockEnabled: Bool
    public var hasPinConfigured: Bool

    public init(
        notificationsEnabled: Bool = true,
        taskDoneNotifyEnabled: Bool = true,
        dndEnabled: Bool = false,
        dndStart: String = AppGroupConstants.defaultDndStart,
        dndEnd: String = AppGroupConstants.defaultDndEnd,
        requirePinForSend: Bool = false,
        biometricUnlockEnabled: Bool = true,
        hasPinConfigured: Bool = false
    ) {
        self.notificationsEnabled = notificationsEnabled
        self.taskDoneNotifyEnabled = taskDoneNotifyEnabled
        self.dndEnabled = dndEnabled
        self.dndStart = dndStart
        self.dndEnd = dndEnd
        self.requirePinForSend = requirePinForSend
        self.biometricUnlockEnabled = biometricUnlockEnabled
        self.hasPinConfigured = hasPinConfigured
    }
}

// MARK: - Cross-Process Atomic & Self-Healing Ring Buffer (`seen_notify_ids` & `resolved_approval_ids`)

private enum ProcessCrossFileLock {
    private static let inProcessRegistryLock = NSLock()
    private static var pathLocks: [String: NSLock] = [:]

    private static func lockForPath(_ path: String) -> NSLock {
        inProcessRegistryLock.lock()
        defer { inProcessRegistryLock.unlock() }
        if let existing = pathLocks[path] {
            return existing
        }
        let created = NSLock()
        pathLocks[path] = created
        return created
    }

    static func withExclusiveAccess<T>(to fileURL: URL, body: () -> T) -> T {
        let localLock = lockForPath(fileURL.standardizedFileURL.path)
        localLock.lock()
        defer { localLock.unlock() }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        var result: T?
        coordinator.coordinate(writingItemAt: fileURL, options: .forMerging, error: &coordError) { _ in
            result = body()
        }
        if let result {
            return result
        }
        return body()
    }
}

public actor PersistentIdempotencyRingBuffer {
    private let fileURL: URL
    private let capacity: Int
    private var orderedIds: [String] = []
    private var idSet: Set<String> = []

    public init(fileURL: URL, capacity: Int = AppGroupConstants.maxIdempotencyRingSize) {
        self.fileURL = fileURL
        self.capacity = max(1, capacity)
    }

    public func contains(_ rawId: String) -> Bool {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return ProcessCrossFileLock.withExclusiveAccess(to: fileURL) {
            mergeWithDiskLocked()
            return idSet.contains(trimmed)
        }
    }

    /// Atomically merges with disk under cross-process `NSFileCoordinator` + path lock, checks whether `rawId`
    /// is present, and persists if newly inserted. Self-heals automatically if disk JSON was corrupted.
    @discardableResult
    public func insertIfAbsent(_ rawId: String) -> Bool {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return ProcessCrossFileLock.withExclusiveAccess(to: fileURL) {
            mergeWithDiskLocked()
            if idSet.contains(trimmed) {
                return false
            }
            appendInternalLocked(trimmed)
            persistToDiskLocked()
            return true
        }
    }

    public func remove(_ rawId: String) {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ProcessCrossFileLock.withExclusiveAccess(to: fileURL) {
            let diskItems = readValidDiskItemsOrHealLocked()
            var filtered = (diskItems + orderedIds).filter { $0 != trimmed }
            var deduped: [String] = []
            var seen = Set<String>()
            for item in filtered {
                let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && seen.insert(clean).inserted {
                    deduped.append(clean)
                }
            }
            if deduped.count > capacity {
                deduped = Array(deduped.suffix(capacity))
                seen = Set(deduped)
            }
            filtered.removeAll()
            orderedIds = deduped
            idSet = seen
            persistToDiskLocked()
        }
    }

    public func allItems() -> [String] {
        ProcessCrossFileLock.withExclusiveAccess(to: fileURL) {
            mergeWithDiskLocked()
            return orderedIds
        }
    }

    public func clear() {
        ProcessCrossFileLock.withExclusiveAccess(to: fileURL) {
            orderedIds.removeAll()
            idSet.removeAll()
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func appendInternalLocked(_ id: String) {
        orderedIds.append(id)
        idSet.insert(id)
        if orderedIds.count > capacity {
            let overflow = orderedIds.count - capacity
            let evicted = orderedIds.prefix(overflow)
            for item in evicted {
                idSet.remove(item)
            }
            orderedIds.removeFirst(overflow)
        }
    }

    private func readValidDiskItemsOrHealLocked() -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL) else {
            try? fm.removeItem(at: fileURL)
            return []
        }
        if data.isEmpty {
            try? fm.removeItem(at: fileURL)
            return []
        }
        guard let diskList = try? JSONDecoder().decode([String].self, from: data) else {
            // Self-heal corrupted JSON file so future writes/reads never stay wedged
            try? fm.removeItem(at: fileURL)
            return []
        }
        return diskList
    }

    private func mergeWithDiskLocked() {
        let diskList = readValidDiskItemsOrHealLocked()
        var merged: [String] = []
        var seen = Set<String>()
        for item in diskList + orderedIds {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                merged.append(clean)
            }
        }
        if merged.count > capacity {
            merged = Array(merged.suffix(capacity))
            seen = Set(merged)
        }
        orderedIds = merged
        idSet = seen
    }

    private func persistToDiskLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(orderedIds) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}

// MARK: - ShareExtension Staging Models & Queue

public enum ShareStagingError: Error, LocalizedError, Sendable, Equatable {
    case emptyFile(fileName: String)
    case fileExceedsMaxLimit(fileName: String, sizeBytes: Int64, maxBytes: Int64)
    case batchExceedsMaxLimit(totalBytes: Int64, maxBytes: Int64)
    case fileReadFailed(fileName: String, reason: String)
    case containerUnavailable

    public var errorDescription: String? {
        switch self {
        case let .emptyFile(name):
            return "所选文件「\(name)」内容为空，无法发送"
        case let .fileExceedsMaxLimit(name, sizeBytes, maxBytes):
            let mb = Double(sizeBytes) / (1024.0 * 1024.0)
            let maxMb = maxBytes / (1024 * 1024)
            return String(format: "文件「%@」(%.1f MB) 超过 %lld MB 上传上限", name, mb, maxMb)
        case let .batchExceedsMaxLimit(totalBytes, maxBytes):
            let mb = Double(totalBytes) / (1024.0 * 1024.0)
            let maxMb = maxBytes / (1024 * 1024)
            return String(format: "所选多个附件合计大小 (%.1f MB) 超过单批次 %lld MB 上传上限", mb, maxMb)
        case let .fileReadFailed(name, reason):
            return "无法读取文件「\(name)」：\(reason)"
        case .containerUnavailable:
            return "App Group 共享容器不可用"
        }
    }
}

public struct StagedShareAttachment: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let isImage: Bool
    public let relativeFilePath: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        isImage: Bool,
        relativeFilePath: String
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.isImage = isImage
        self.relativeFilePath = relativeFilePath
    }
}

public struct StagedShareBatch: Codable, Sendable, Equatable, Identifiable {
    public var id: String { batchId }
    public let batchId: String
    public let createdAtMs: Int64
    public let targetSessionId: String
    public let targetSource: String
    public let deliverToChat: Bool
    public let promptText: String
    public let attachments: [StagedShareAttachment]

    public init(
        batchId: String = UUID().uuidString.lowercased(),
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        targetSessionId: String,
        targetSource: String = EngineSource.antigravity.rawValue,
        deliverToChat: Bool = true,
        promptText: String = "",
        attachments: [StagedShareAttachment]
    ) {
        self.batchId = batchId
        self.createdAtMs = createdAtMs
        self.targetSessionId = targetSessionId
        self.targetSource = targetSource
        self.deliverToChat = deliverToChat
        self.promptText = promptText
        self.attachments = attachments
    }

    public var totalSizeBytes: Int64 {
        attachments.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }
}

public actor SharedStagingQueue {
    private let rootDirectoryURL: URL
    private let manifestURL: URL

    public init(rootDirectoryURL: URL) {
        self.rootDirectoryURL = rootDirectoryURL.appendingPathComponent("ShareInbox", isDirectory: true)
        self.manifestURL = self.rootDirectoryURL.appendingPathComponent("share_queue.json", isDirectory: false)
    }

    private func existingStagedBytesInBatchDirectory(_ batchDir: URL) -> Int64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: batchDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var sum: Int64 = 0
        for u in urls {
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            sum += max(0, size)
        }
        return sum
    }

    /// Streams a file into the App Group staging directory using 256 KB chunks so ShareExtension
    /// never loads large files (up to 64 MB) into memory at once, enforcing both single-file and cumulative batch 64 MB caps.
    public func stageFileFromURL(
        batchId: String,
        preferredFileName: String?,
        explicitMimeType: String?,
        sourceURL: URL
    ) throws -> StagedShareAttachment {
        let rawName = (preferredFileName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? sourceURL.lastPathComponent
        let safeName = Self.sanitizeFileName(rawName)

        let scopedStarted = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scopedStarted {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let batchDir = rootDirectoryURL.appendingPathComponent(batchId, isDirectory: true)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let priorBatchBytes = existingStagedBytesInBatchDirectory(batchDir)

        let uniqueFileName = "\(UUID().uuidString.prefix(8).lowercased())_\(safeName)"
        let destinationURL = batchDir.appendingPathComponent(uniqueFileName, isDirectory: false)

        let inputStream: FileHandle
        do {
            inputStream = try FileHandle(forReadingFrom: sourceURL)
        } catch {
            throw ShareStagingError.fileReadFailed(fileName: safeName, reason: error.localizedDescription)
        }
        defer { try? inputStream.close() }

        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let outputStream: FileHandle
        do {
            outputStream = try FileHandle(forWritingTo: destinationURL)
        } catch {
            throw ShareStagingError.fileReadFailed(fileName: safeName, reason: error.localizedDescription)
        }
        defer { try? outputStream.close() }

        var totalBytes: Int64 = 0
        let chunkSize = AppGroupConstants.uploadChunkRawBytes
        while true {
            let chunk: Data
            do {
                chunk = try inputStream.read(upToCount: chunkSize) ?? Data()
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                throw ShareStagingError.fileReadFailed(fileName: safeName, reason: error.localizedDescription)
            }
            if chunk.isEmpty {
                break
            }
            totalBytes += Int64(chunk.count)
            if totalBytes > AppGroupConstants.maxUploadFileBytes {
                try? outputStream.close()
                try? FileManager.default.removeItem(at: destinationURL)
                throw ShareStagingError.fileExceedsMaxLimit(
                    fileName: safeName,
                    sizeBytes: totalBytes,
                    maxBytes: AppGroupConstants.maxUploadFileBytes
                )
            }
            if (priorBatchBytes + totalBytes) > AppGroupConstants.maxUploadFileBytes {
                try? outputStream.close()
                try? FileManager.default.removeItem(at: destinationURL)
                throw ShareStagingError.batchExceedsMaxLimit(
                    totalBytes: priorBatchBytes + totalBytes,
                    maxBytes: AppGroupConstants.maxUploadFileBytes
                )
            }
            do {
                try outputStream.write(contentsOf: chunk)
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                throw ShareStagingError.fileReadFailed(fileName: safeName, reason: error.localizedDescription)
            }
        }

        if totalBytes == 0 {
            try? FileManager.default.removeItem(at: destinationURL)
            throw ShareStagingError.emptyFile(fileName: safeName)
        }

        let resolvedMime = explicitMimeType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let mime = (resolvedMime?.isEmpty == false) ? resolvedMime! : Self.inferMimeType(fileName: safeName)
        let isImage = Self.isImageAttachment(fileName: safeName, mimeType: mime)
        let relativePath = "\(batchId)/\(uniqueFileName)"

        return StagedShareAttachment(
            fileName: safeName,
            mimeType: mime,
            sizeBytes: totalBytes,
            isImage: isImage,
            relativeFilePath: relativePath
        )
    }

    public func stageInMemoryData(
        batchId: String,
        fileName: String,
        mimeType: String?,
        data: Data
    ) throws -> StagedShareAttachment {
        let safeName = Self.sanitizeFileName(fileName)
        let byteCount = Int64(data.count)
        if byteCount == 0 {
            throw ShareStagingError.emptyFile(fileName: safeName)
        }
        if byteCount > AppGroupConstants.maxUploadFileBytes {
            throw ShareStagingError.fileExceedsMaxLimit(
                fileName: safeName,
                sizeBytes: byteCount,
                maxBytes: AppGroupConstants.maxUploadFileBytes
            )
        }

        let batchDir = rootDirectoryURL.appendingPathComponent(batchId, isDirectory: true)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let priorBatchBytes = existingStagedBytesInBatchDirectory(batchDir)
        if (priorBatchBytes + byteCount) > AppGroupConstants.maxUploadFileBytes {
            throw ShareStagingError.batchExceedsMaxLimit(
                totalBytes: priorBatchBytes + byteCount,
                maxBytes: AppGroupConstants.maxUploadFileBytes
            )
        }

        let uniqueFileName = "\(UUID().uuidString.prefix(8).lowercased())_\(safeName)"
        let destinationURL = batchDir.appendingPathComponent(uniqueFileName, isDirectory: false)
        try data.write(to: destinationURL, options: [.atomic])

        let resolvedMime = (mimeType?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? Self.inferMimeType(fileName: safeName)
        let isImage = Self.isImageAttachment(fileName: safeName, mimeType: resolvedMime)

        return StagedShareAttachment(
            fileName: safeName,
            mimeType: resolvedMime,
            sizeBytes: byteCount,
            isImage: isImage,
            relativeFilePath: "\(batchId)/\(uniqueFileName)"
        )
    }

    public func resolveStagedFileURL(for attachment: StagedShareAttachment) -> URL {
        rootDirectoryURL.appendingPathComponent(attachment.relativeFilePath, isDirectory: false)
    }

    public func enqueueBatch(_ batch: StagedShareBatch) throws {
        guard !batch.attachments.isEmpty else { return }
        let totalBatchBytes = batch.totalSizeBytes
        if totalBatchBytes > AppGroupConstants.maxUploadFileBytes {
            let batchDir = rootDirectoryURL.appendingPathComponent(batch.batchId, isDirectory: true)
            try? FileManager.default.removeItem(at: batchDir)
            throw ShareStagingError.batchExceedsMaxLimit(
                totalBytes: totalBatchBytes,
                maxBytes: AppGroupConstants.maxUploadFileBytes
            )
        }
        try FileManager.default.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        var writeError: Error?
        ProcessCrossFileLock.withExclusiveAccess(to: manifestURL) {
            var current = self.loadManifestInternalLocked()
            current.removeAll { $0.batchId == batch.batchId }
            current.append(batch)
            do {
                try self.saveManifestInternalLocked(current)
            } catch {
                writeError = error
            }
        }
        if let writeError {
            throw writeError
        }
    }

    public func peekPendingBatches() -> [StagedShareBatch] {
        ProcessCrossFileLock.withExclusiveAccess(to: manifestURL) {
            loadManifestInternalLocked()
        }
    }

    public func peekPendingCount() -> Int {
        peekPendingBatches().count
    }

    public func dequeueBatch(batchId: String) -> StagedShareBatch? {
        ProcessCrossFileLock.withExclusiveAccess(to: manifestURL) {
            var current = loadManifestInternalLocked()
            guard let idx = current.firstIndex(where: { $0.batchId == batchId }) else {
                return nil
            }
            let batch = current.remove(at: idx)
            try? saveManifestInternalLocked(current)
            return batch
        }
    }

    public func dequeueAllPending() -> [StagedShareBatch] {
        ProcessCrossFileLock.withExclusiveAccess(to: manifestURL) {
            let current = loadManifestInternalLocked()
            if !current.isEmpty {
                try? saveManifestInternalLocked([])
            }
            return current
        }
    }

    public func cleanupBatchFiles(batchId: String) {
        ProcessCrossFileLock.withExclusiveAccess(to: manifestURL) {
            var current = loadManifestInternalLocked()
            if current.contains(where: { $0.batchId == batchId }) {
                current.removeAll { $0.batchId == batchId }
                try? saveManifestInternalLocked(current)
            }
        }
        let batchDir = rootDirectoryURL.appendingPathComponent(batchId, isDirectory: true)
        try? FileManager.default.removeItem(at: batchDir)
    }

    private func loadManifestInternalLocked() -> [StagedShareBatch] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifestURL.path) else { return [] }
        guard let data = try? Data(contentsOf: manifestURL), !data.isEmpty,
              let decoded = try? JSONDecoder().decode([StagedShareBatch].self, from: data)
        else {
            // Self-heal corrupted manifest file
            try? fm.removeItem(at: manifestURL)
            return []
        }
        return decoded
    }

    private func saveManifestInternalLocked(_ batches: [StagedShareBatch]) throws {
        try FileManager.default.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(batches)
        try data.write(to: manifestURL, options: [.atomic])
    }

    public static func sanitizeFileName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.replacingOccurrences(
            of: "[<>:\"/\\\\|?*\\x00-\\x1f]",
            with: "_",
            options: .regularExpression
        )
        return cleaned.isEmpty ? "shared_item_\(Int(Date().timeIntervalSince1970)).bin" : cleaned
    }

    public static func inferMimeType(fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "image/jpeg" }
        if lower.hasSuffix(".webp") { return "image/webp" }
        if lower.hasSuffix(".gif") { return "image/gif" }
        if lower.hasSuffix(".heic") { return "image/heic" }
        if lower.hasSuffix(".pdf") { return "application/pdf" }
        if lower.hasSuffix(".apk") { return "application/vnd.android.package-archive" }
        if lower.hasSuffix(".ipa") { return "application/octet-stream" }
        if lower.hasSuffix(".zip") { return "application/zip" }
        if lower.hasSuffix(".json") { return "application/json" }
        if lower.hasSuffix(".md") { return "text/markdown" }
        if lower.hasSuffix(".txt") || lower.hasSuffix(".log") { return "text/plain" }
        if lower.hasSuffix(".swift") || lower.hasSuffix(".kt") || lower.hasSuffix(".py") || lower.hasSuffix(".js") || lower.hasSuffix(".ts") {
            return "text/plain"
        }
        return "application/octet-stream"
    }

    public static func isImageAttachment(fileName: String, mimeType: String) -> Bool {
        if mimeType.lowercased().hasPrefix("image/") { return true }
        let lower = fileName.lowercased()
        return lower.hasSuffix(".png")
            || lower.hasSuffix(".jpg")
            || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".webp")
            || lower.hasSuffix(".gif")
            || lower.hasSuffix(".heic")
    }
}

// MARK: - AppGroupSharedContainer Facade

public final class AppGroupSharedContainer: Sendable {
    public static let shared = AppGroupSharedContainer()

    public let containerURL: URL
    public let seenNotifyIds: PersistentIdempotencyRingBuffer
    public let resolvedApprovalIds: PersistentIdempotencyRingBuffer
    public let stagingQueue: SharedStagingQueue
    private let suiteName: String?

    public init(
        customDirectoryURL: URL? = nil,
        userDefaultsSuiteName: String? = AppGroupConstants.suiteName
    ) {
        let resolvedURL: URL
        if let customDirectoryURL {
            resolvedURL = customDirectoryURL
        } else if let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName
        ) {
            resolvedURL = groupURL
        } else {
            resolvedURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("ClawBridgeSharedFallback", isDirectory: true)
        }

        try? FileManager.default.createDirectory(at: resolvedURL, withIntermediateDirectories: true)
        self.containerURL = resolvedURL
        self.suiteName = userDefaultsSuiteName
        self.seenNotifyIds = PersistentIdempotencyRingBuffer(
            fileURL: resolvedURL.appendingPathComponent("seen_notify_ids.json", isDirectory: false),
            capacity: AppGroupConstants.maxIdempotencyRingSize
        )
        self.resolvedApprovalIds = PersistentIdempotencyRingBuffer(
            fileURL: resolvedURL.appendingPathComponent("resolved_approval_ids.json", isDirectory: false),
            capacity: AppGroupConstants.maxIdempotencyRingSize
        )
        self.stagingQueue = SharedStagingQueue(rootDirectoryURL: resolvedURL)
    }

    private var userDefaults: UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    // MARK: Notification & Security Summary Preferences

    private enum PrefKeys {
        static let notificationsEnabled = "notificationsEnabled"
        static let notificationsEnabledSnake = "notifications_enabled"
        static let taskDoneNotifyEnabled = "taskDoneNotifyEnabled"
        static let taskDoneNotifyEnabledSnake = "task_done_notify_enabled"
        static let dndEnabled = "dndEnabled"
        static let dndEnabledSnake = "dnd_enabled"
        static let dndStart = "dndStart"
        static let dndStartSnake = "dnd_start"
        static let dndEnd = "dndEnd"
        static let dndEndSnake = "dnd_end"
        static let requirePinForSend = "requirePinForSend"
        static let requirePinForSendSnake = "require_pin_for_send"
        static let biometricUnlockEnabled = "biometricUnlockEnabled"
        static let biometricUnlockEnabledSnake = "biometric_unlock_enabled"
        static let hasPinConfigured = "hasPinConfigured"
    }

    public func loadNotificationPreferences() -> PlatformNotificationPreferences {
        let defaults = userDefaults
        let notifs = (defaults.object(forKey: PrefKeys.notificationsEnabled) as? Bool)
            ?? (defaults.object(forKey: PrefKeys.notificationsEnabledSnake) as? Bool)
            ?? true
        let taskDone = (defaults.object(forKey: PrefKeys.taskDoneNotifyEnabled) as? Bool)
            ?? (defaults.object(forKey: PrefKeys.taskDoneNotifyEnabledSnake) as? Bool)
            ?? true
        let dnd = (defaults.object(forKey: PrefKeys.dndEnabled) as? Bool)
            ?? (defaults.object(forKey: PrefKeys.dndEnabledSnake) as? Bool)
            ?? false
        let start = defaults.string(forKey: PrefKeys.dndStart)
            ?? defaults.string(forKey: PrefKeys.dndStartSnake)
            ?? AppGroupConstants.defaultDndStart
        let end = defaults.string(forKey: PrefKeys.dndEnd)
            ?? defaults.string(forKey: PrefKeys.dndEndSnake)
            ?? AppGroupConstants.defaultDndEnd
        let reqPinSend = (defaults.object(forKey: PrefKeys.requirePinForSend) as? Bool)
            ?? (defaults.object(forKey: PrefKeys.requirePinForSendSnake) as? Bool)
            ?? false
        let bioEnabled = (defaults.object(forKey: PrefKeys.biometricUnlockEnabled) as? Bool)
            ?? (defaults.object(forKey: PrefKeys.biometricUnlockEnabledSnake) as? Bool)
            ?? true
        let hasPin = defaults.object(forKey: PrefKeys.hasPinConfigured) as? Bool ?? false

        return PlatformNotificationPreferences(
            notificationsEnabled: notifs,
            taskDoneNotifyEnabled: taskDone,
            dndEnabled: dnd,
            dndStart: start,
            dndEnd: end,
            requirePinForSend: reqPinSend,
            biometricUnlockEnabled: bioEnabled,
            hasPinConfigured: hasPin
        )
    }

    public func saveNotificationPreferences(_ prefs: PlatformNotificationPreferences) {
        let defaults = userDefaults
        defaults.set(prefs.notificationsEnabled, forKey: PrefKeys.notificationsEnabled)
        defaults.set(prefs.notificationsEnabled, forKey: PrefKeys.notificationsEnabledSnake)
        defaults.set(prefs.taskDoneNotifyEnabled, forKey: PrefKeys.taskDoneNotifyEnabled)
        defaults.set(prefs.taskDoneNotifyEnabled, forKey: PrefKeys.taskDoneNotifyEnabledSnake)
        defaults.set(prefs.dndEnabled, forKey: PrefKeys.dndEnabled)
        defaults.set(prefs.dndEnabled, forKey: PrefKeys.dndEnabledSnake)
        defaults.set(prefs.dndStart, forKey: PrefKeys.dndStart)
        defaults.set(prefs.dndStart, forKey: PrefKeys.dndStartSnake)
        defaults.set(prefs.dndEnd, forKey: PrefKeys.dndEnd)
        defaults.set(prefs.dndEnd, forKey: PrefKeys.dndEndSnake)
        defaults.set(prefs.requirePinForSend, forKey: PrefKeys.requirePinForSend)
        defaults.set(prefs.requirePinForSend, forKey: PrefKeys.requirePinForSendSnake)
        defaults.set(prefs.biometricUnlockEnabled, forKey: PrefKeys.biometricUnlockEnabled)
        defaults.set(prefs.biometricUnlockEnabled, forKey: PrefKeys.biometricUnlockEnabledSnake)
        defaults.set(prefs.hasPinConfigured, forKey: PrefKeys.hasPinConfigured)
    }

    public func syncHasPinSummary(_ hasPin: Bool) {
        userDefaults.set(hasPin, forKey: PrefKeys.hasPinConfigured)
    }

    // MARK: App Group Self-Healing Read-Only Snapshots (WidgetExtension / AppIntents / ShareExtension)

    private var connectionStatusSnapshotURL: URL {
        containerURL.appendingPathComponent("connection_status_snapshot.json", isDirectory: false)
    }

    private var quotaSnapshotURL: URL {
        containerURL.appendingPathComponent("quota_snapshot.json", isDirectory: false)
    }

    private var pendingApprovalsSnapshotURL: URL {
        containerURL.appendingPathComponent("pending_approvals_snapshot.json", isDirectory: false)
    }

    private var recentSessionsSnapshotURL: URL {
        containerURL.appendingPathComponent("recent_sessions_snapshot.json", isDirectory: false)
    }

    private func writeSnapshotAtomically<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        ProcessCrossFileLock.withExclusiveAccess(to: url) {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: [.atomic])
        }
    }

    private func readSnapshotOrHeal<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        ProcessCrossFileLock.withExclusiveAccess(to: url) {
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else { return nil }
            guard let data = try? Data(contentsOf: url), !data.isEmpty,
                  let decoded = try? JSONDecoder().decode(T.self, from: data)
            else {
                // Self-heal corrupted or truncated JSON snapshot file
                try? fm.removeItem(at: url)
                return nil
            }
            return decoded
        }
    }

    public func saveConnectionSummarySnapshot(_ status: WidgetConnectionSummarySnapshot) {
        writeSnapshotAtomically(status, to: connectionStatusSnapshotURL)
        WidgetTimelineReloader.reloadAll()
    }

    public func loadConnectionSummarySnapshot() -> WidgetConnectionSummarySnapshot? {
        readSnapshotOrHeal(WidgetConnectionSummarySnapshot.self, from: connectionStatusSnapshotURL)
    }

    public func saveQuotaSnapshot(_ quota: QuotaDataPayload) {
        writeSnapshotAtomically(quota, to: quotaSnapshotURL)
        WidgetTimelineReloader.reloadAll()
    }

    public func loadQuotaSnapshot() -> QuotaDataPayload? {
        readSnapshotOrHeal(QuotaDataPayload.self, from: quotaSnapshotURL)
    }

    public func savePendingApprovalsSnapshot(_ approvals: [PendingApproval]) {
        writeSnapshotAtomically(approvals, to: pendingApprovalsSnapshotURL)
        WidgetTimelineReloader.reloadAll()
    }

    public func loadPendingApprovalsSnapshot() -> [PendingApproval] {
        readSnapshotOrHeal([PendingApproval].self, from: pendingApprovalsSnapshotURL) ?? []
    }

    /// Persists ONLY recent session summaries (up to 40) to App Group disk, never full message history (Spec 3.3).
    public func saveRecentSessionsSnapshot(_ sessions: [SessionSummary]) {
        let trimmed = Array(sessions.prefix(AppGroupConstants.maxRecentSessionsSnapshotCount))
        writeSnapshotAtomically(trimmed, to: recentSessionsSnapshotURL)
    }

    public func loadRecentSessionsSnapshot() -> [SessionSummary] {
        readSnapshotOrHeal([SessionSummary].self, from: recentSessionsSnapshotURL) ?? []
    }
}
