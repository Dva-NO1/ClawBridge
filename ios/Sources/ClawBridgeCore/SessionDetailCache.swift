import Foundation
import CryptoKit
import ClawBridgeProtocol

/// Two-layer (L1 in-memory `NSCache` + deterministic LRU index, L2 `Caches/session_details/` JSON disk)
/// instant-open cache for recent `SessionDetailState` snapshots.
///
/// Aligned 1:1 with Android `SessionDetailCache.kt`:
/// - `getMemory(source:sessionId:)` delivers 0ms main-thread hits (`fromCache = true`).
/// - `get(source:sessionId:)` falls back to L2 JSON disk cache (`~2–5ms`), resilient to corrupted JSON without throwing.
/// - `put(_:)` trims to last 100 messages & first 100 artifacts, writes atomically via `.tmp` rename, and prunes disk LRU beyond `maxEntries` (default 20).
public final class SessionDetailCache: @unchecked Sendable {
    private final class BoxedDetail: NSObject {
        let state: SessionDetailState
        init(_ state: SessionDetailState) {
            self.state = state
        }
    }

    private struct DiskSnapshotRecord: Codable {
        let cdpAvailable: Bool
        let session: SessionSummary
        let availableModels: [ModelOption]?
        let messages: [ChatMessage]
        let subagents: [Subagent]
        let artifacts: [ArtifactItem]
    }

    public let cacheDirectoryURL: URL
    public let maxEntries: Int

    private let lock = NSLock()
    private let nsCache = NSCache<NSString, BoxedDetail>()
    private var lruKeys: [String] = [] // oldest -> newest
    private var lruBacking: [String: SessionDetailState] = [:]

    public init(cacheDirectoryURL: URL? = nil, maxEntries: Int = 20) {
        let effectiveMax = max(1, maxEntries)
        self.maxEntries = effectiveMax
        self.nsCache.countLimit = effectiveMax

        if let cacheDirectoryURL {
            self.cacheDirectoryURL = cacheDirectoryURL
        } else {
            let baseCaches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectoryURL = baseCaches.appendingPathComponent("session_details", isDirectory: true)
        }
    }

    /// Synchronous L1 in-memory lookup (`0ms`). Returns `nil` on cold launch before L2 disk read.
    public func getMemory(source: String, sessionId: String) -> SessionDetailState? {
        let key = Self.cacheKey(source: source, sessionId: sessionId)
        guard !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        if let hit = lruBacking[key] ?? nsCache.object(forKey: key as NSString)?.state {
            promoteKeyLocked(key, state: hit)
            var out = hit
            out.fromCache = true
            return out
        }
        return nil
    }

    /// Two-layer lookup: checks L1 memory first, then L2 disk JSON (`Caches/session_details/sess_<sha1_24>.json`).
    public func get(source: String, sessionId: String) -> SessionDetailState? {
        if let mem = getMemory(source: source, sessionId: sessionId) {
            return mem
        }
        guard !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let key = Self.cacheKey(source: source, sessionId: sessionId)
        guard let fromDisk = readFromDisk(forKey: key) else { return nil }

        lock.lock()
        promoteKeyLocked(key, state: fromDisk)
        lock.unlock()

        var out = fromDisk
        out.fromCache = true
        return out
    }

    /// Stores a clean snapshot into L1 memory and L2 disk JSON, evicting LRU entries beyond `maxEntries`.
    public func put(_ detail: SessionDetailState) {
        let cleanSessionId = detail.session.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSessionId.isEmpty else { return }

        let key = Self.cacheKey(source: detail.session.source, sessionId: cleanSessionId)
        let clean = SessionDetailState(
            session: detail.session,
            cdpAvailable: detail.cdpAvailable,
            availableModels: detail.availableModels,
            messages: Array(detail.messages.suffix(100)),
            subagents: detail.subagents,
            artifacts: Array(detail.artifacts.prefix(100)),
            loading: false,
            syncing: false,
            fromCache: false
        )

        lock.lock()
        promoteKeyLocked(key, state: clean)
        lock.unlock()

        writeToDisk(forKey: key, detail: clean)
    }

    public func clearAll() {
        lock.lock()
        lruKeys.removeAll()
        lruBacking.removeAll()
        nsCache.removeAllObjects()
        lock.unlock()
        try? FileManager.default.removeItem(at: cacheDirectoryURL)
    }

    // MARK: - Internal LRU & Atomic Disk I/O

    public static func cacheKey(source: String, sessionId: String) -> String {
        "\(source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(sessionId.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    public func diskFileURL(forKey key: String) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let prefix24 = String(hex.prefix(24))
        return cacheDirectoryURL.appendingPathComponent("sess_\(prefix24).json", isDirectory: false)
    }

    private func promoteKeyLocked(_ key: String, state: SessionDetailState) {
        if let existingIdx = lruKeys.firstIndex(of: key) {
            lruKeys.remove(at: existingIdx)
        }
        lruKeys.append(key)
        lruBacking[key] = state
        nsCache.setObject(BoxedDetail(state), forKey: key as NSString)

        while lruKeys.count > maxEntries {
            let oldest = lruKeys.removeFirst()
            lruBacking.removeValue(forKey: oldest)
            nsCache.removeObject(forKey: oldest as NSString)
        }
    }

    private func writeToDisk(forKey key: String, detail: SessionDetailState) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
            let record = DiskSnapshotRecord(
                cdpAvailable: detail.cdpAvailable,
                session: detail.session,
                availableModels: detail.availableModels,
                messages: detail.messages,
                subagents: detail.subagents,
                artifacts: detail.artifacts
            )
            let data = try JSONEncoder().encode(record)
            let targetURL = diskFileURL(forKey: key)
            let tmpURL = cacheDirectoryURL.appendingPathComponent("\(targetURL.lastPathComponent).tmp", isDirectory: false)
            try data.write(to: tmpURL, options: [.atomic])
            if fm.fileExists(atPath: targetURL.path) {
                try? fm.removeItem(at: targetURL)
            }
            do {
                try fm.moveItem(at: tmpURL, to: targetURL)
            } catch {
                try data.write(to: targetURL, options: [.atomic])
                try? fm.removeItem(at: tmpURL)
            }
            // Touch modification timestamp so rapid consecutive puts maintain strict chronological order
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: targetURL.path)
            pruneDiskIfNeeded()
        } catch {
            // Best-effort cache write; never disrupt live session stream
        }
    }

    private func pruneDiskIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let jsonFiles = urls.filter { $0.pathExtension.lowercased() == "json" }
        guard jsonFiles.count > maxEntries else { return }

        let sortedNewestFirst = jsonFiles.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for staleURL in sortedNewestFirst.dropFirst(maxEntries) {
            try? fm.removeItem(at: staleURL)
        }
    }

    private func readFromDisk(forKey key: String) -> SessionDetailState? {
        let targetURL = diskFileURL(forKey: key)
        guard FileManager.default.fileExists(atPath: targetURL.path),
              let data = try? Data(contentsOf: targetURL),
              let record = try? JSONDecoder().decode(DiskSnapshotRecord.self, from: data),
              !record.session.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return SessionDetailState(
            session: record.session,
            cdpAvailable: record.cdpAvailable,
            availableModels: record.availableModels ?? [],
            messages: record.messages,
            subagents: record.subagents,
            artifacts: record.artifacts,
            loading: false,
            syncing: false,
            fromCache: true
        )
    }
}
