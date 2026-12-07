import Foundation

/// Persistent bounded FIFO idempotency ring buffer (default capacity: 500 entries) backed by atomic JSON on disk.
///
/// Shared across `resolved_approval_ids.json` (prevents duplicate execution / zombie card resurrection)
/// and `seen_notify_ids.json` (prevents duplicate notification banners during 200-item WAN & 60-item LAN queue flushes).
public final class BoundedIdempotencyStore: @unchecked Sendable {
    private struct PersistedPayload: Codable {
        let version: Int
        let orderedIds: [String]
    }

    public let fileURL: URL
    public let maxEntries: Int

    private let lock = NSLock()
    private var orderedIds: [String] = []
    private var lookupSet: Set<String> = []

    public init(
        fileURL: URL,
        maxEntries: Int = SecurityStoreConstants.defaultIdempotencyRingCapacity
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        loadFromDiskLocked()
    }

    /// Factory for `resolved_approval_ids.json` inside App Group or Application Support directory.
    public static func resolvedApprovalsStore(
        in directoryURL: URL? = nil,
        maxEntries: Int = SecurityStoreConstants.defaultIdempotencyRingCapacity
    ) -> BoundedIdempotencyStore {
        let baseDir = directoryURL ?? defaultSecurityDirectoryURL()
        return BoundedIdempotencyStore(
            fileURL: baseDir.appendingPathComponent(SecurityStoreConstants.resolvedApprovalsFileName),
            maxEntries: maxEntries
        )
    }

    /// Factory for `seen_notify_ids.json` inside App Group or Application Support directory.
    public static func seenNotificationsStore(
        in directoryURL: URL? = nil,
        maxEntries: Int = SecurityStoreConstants.defaultIdempotencyRingCapacity
    ) -> BoundedIdempotencyStore {
        let baseDir = directoryURL ?? defaultSecurityDirectoryURL()
        return BoundedIdempotencyStore(
            fileURL: baseDir.appendingPathComponent(SecurityStoreConstants.seenNotifyIdsFileName),
            maxEntries: maxEntries
        )
    }

    public static func defaultSecurityDirectoryURL() -> URL {
        if let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SecurityStoreConstants.appGroupIdentifier
        ) {
            return groupURL.appendingPathComponent("ClawBridgeSecurity", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("ClawBridgeSecurity", isDirectory: true)
    }

    /// Returns `true` if `rawId` is non-empty and currently recorded in the ring buffer.
    public func contains(_ rawId: String) -> Bool {
        let clean = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        // Reload opportunistically if another process (e.g., Notification Extension) updated the shared App Group file
        return lookupSet.contains(clean)
    }

    /// Reloads state from disk (useful when bridging between App Extensions and the main App process via App Group).
    public func reloadFromDisk() {
        lock.lock()
        defer { lock.unlock() }
        loadFromDiskLocked()
    }

    /// Inserts `rawId` into the ring buffer and persists atomically to disk.
    /// Returns `true` if newly inserted, or `false` if empty or already present (idempotent duplicate).
    @discardableResult
    public func insert(_ rawId: String) -> Bool {
        let clean = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        if lookupSet.contains(clean) {
            return false
        }

        orderedIds.append(clean)
        lookupSet.insert(clean)

        if orderedIds.count > maxEntries {
            let overflowCount = orderedIds.count - maxEntries
            for idx in 0..<overflowCount {
                lookupSet.remove(orderedIds[idx])
            }
            orderedIds.removeFirst(overflowCount)
        }

        persistToDiskLocked()
        return true
    }

    /// Removes a specific `rawId` (only used if a speculative write must be rolled back on explicit rejection).
    @discardableResult
    public func remove(_ rawId: String) -> Bool {
        let clean = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        guard lookupSet.remove(clean) != nil else {
            return false
        }
        orderedIds.removeAll { $0 == clean }
        persistToDiskLocked()
        return true
    }

    /// Current count of stored IDs (`0 ... maxEntries`).
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return orderedIds.count
    }

    /// Ordered snapshot from oldest to newest.
    public func allIdsSnapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return orderedIds
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        orderedIds.removeAll()
        lookupSet.removeAll()
        persistToDiskLocked()
    }

    // MARK: - Disk Persistence

    private func loadFromDiskLocked() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedPayload.self, from: data) else {
            orderedIds = []
            lookupSet = []
            return
        }

        var deduped: [String] = []
        var seen: Set<String> = []
        for raw in decoded.orderedIds {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                deduped.append(trimmed)
            }
        }
        if deduped.count > maxEntries {
            let tail = Array(deduped.suffix(maxEntries))
            orderedIds = tail
            lookupSet = Set(tail)
        } else {
            orderedIds = deduped
            lookupSet = seen
        }
    }

    private func persistToDiskLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let payload = PersistedPayload(version: 1, orderedIds: orderedIds)
        guard let encoded = try? JSONEncoder().encode(payload) else { return }

        #if os(iOS) || os(tvOS) || os(watchOS)
        try? encoded.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? encoded.write(to: fileURL, options: [.atomic])
        #endif
    }
}
