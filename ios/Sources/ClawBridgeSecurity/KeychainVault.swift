import Foundation
#if canImport(Security)
import Security
#endif

/// Errors thrown by `KeychainVault` or its underlying storage backend.
public enum KeychainVaultError: Error, Sendable, Equatable, LocalizedError {
    case invalidInput(String)
    case encodingFailed
    case decodingFailed
    case osStatus(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg):
            return "无效的安全凭证参数：\(msg)"
        case .encodingFailed:
            return "安全凭证编码失败"
        case .decodingFailed:
            return "安全凭证解码失败"
        case .osStatus(let status):
            return "iOS Keychain 访问异常 (OSStatus=\(status))"
        }
    }
}

/// Pluggable key-value backend for `KeychainVault` so production uses iOS Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) while unit/E2E tests can inject isolated memory stores.
public protocol KeychainStorageBackend: Sendable {
    func readString(forKey key: String) throws -> String?
    func writeString(_ value: String, forKey key: String) throws
    func deleteValue(forKey key: String) throws
}

/// Production Apple Keychain backend storing items with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// so pairing tokens and PIN hashes never leave the physical device via iCloud or unencrypted backups.
public final class SystemKeychainBackend: KeychainStorageBackend, @unchecked Sendable {
    public let service: String
    public let accessGroup: String?
    private let fallbackMemory = InMemoryKeychainBackend()

    public init(
        service: String = SecurityStoreConstants.keychainServiceName,
        accessGroup: String? = nil
    ) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func readString(forKey key: String) throws -> String? {
        #if canImport(Security)
        var query = baseQuery(forKey: key)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainVaultError.osStatus(status)
        }
        guard let data = item as? Data else {
            return nil
        }
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw KeychainVaultError.decodingFailed
        }
        return decoded
        #else
        return try fallbackMemory.readString(forKey: key)
        #endif
    }

    public func writeString(_ value: String, forKey key: String) throws {
        #if canImport(Security)
        guard let data = value.data(using: .utf8) else {
            throw KeychainVaultError.encodingFailed
        }
        let query = baseQuery(forKey: key)
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainVaultError.osStatus(addStatus)
            }
            return
        }
        throw KeychainVaultError.osStatus(updateStatus)
        #else
        try fallbackMemory.writeString(value, forKey: key)
        #endif
    }

    public func deleteValue(forKey key: String) throws {
        #if canImport(Security)
        let query = baseQuery(forKey: key)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainVaultError.osStatus(status)
        }
        #else
        try fallbackMemory.deleteValue(forKey: key)
        #endif
    }

    #if canImport(Security)
    private func baseQuery(forKey key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        if let group = accessGroup, !group.isEmpty {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }
    #endif
}

/// Deterministic thread-safe in-memory backend for unit tests and isolated E2E test harnesses.
public final class InMemoryKeychainBackend: KeychainStorageBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    public init(initialValues: [String: String] = [:]) {
        self.storage = initialValues
    }

    public func readString(forKey key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func writeString(_ value: String, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }

    public func deleteValue(forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    public func dumpAllForTesting() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Immutable snapshot of WAN Relay pairing credentials.
public struct WanCredentialSnapshot: Sendable, Equatable {
    public let deviceId: String
    public let deviceToken: String
    public let pairedBridgeId: String

    public init(deviceId: String, deviceToken: String, pairedBridgeId: String) {
        self.deviceId = deviceId
        self.deviceToken = deviceToken
        self.pairedBridgeId = pairedBridgeId
    }

    public var isPaired: Bool {
        !deviceToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !pairedBridgeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Stored 4-6 digit PIN salt + SHA-256 hex digest record.
public struct PinCredentialRecord: Sendable, Equatable, Codable {
    public let hashHex: String
    public let saltHex: String

    public init(hashHex: String, saltHex: String) {
        self.hashHex = hashHex
        self.saltHex = saltHex
    }

    public var isValidRecord: Bool {
        hashHex.count == 64 && saltHex.count == 32 && Self.isLowercaseHex(hashHex) && Self.isLowercaseHex(saltHex)
    }

    internal static func isLowercaseHex(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        for b in value.utf8 {
            let isDigit = (b >= 0x30 && b <= 0x39)
            let isLowerHex = (b >= 0x61 && b <= 0x66)
            if !isDigit && !isLowerHex {
                return false
            }
        }
        return true
    }
}

/// Integrity classification for Keychain PIN storage, ensuring byte corruption fail-closes rather than degrading to PIN-less mode.
public enum PinRecordIntegrityState: Sendable, Equatable {
    case unconfigured
    case valid(PinCredentialRecord)
    case corrupted(reason: String)
}

/// Persisted brute-force cooldown tracking state so force-quitting the App cannot reset PIN lockouts.
internal struct PersistedPinLockoutRecord: Sendable, Equatable, Codable {
    var failedAttempts: Int
    var cooldownUntilMs: Int64
}

/// Thread-safe Keychain vault physically isolating WAN Relay credentials (`deviceToken` + `pairedBridgeId`),
/// LAN Direct credentials (`lanToken`), device identity (`deviceId`), and PIN digest records (`pinHash` + `pinSalt`).
///
/// Clearing or re-pairing WAN never touches `lanToken`, and clearing or re-pairing LAN never touches WAN `deviceToken`.
public final class KeychainVault: @unchecked Sendable {
    public enum AccountKeys {
        public static let deviceId = "device.id"
        public static let wanDeviceToken = "wan.device_token"
        public static let wanPairedBridgeId = "wan.paired_bridge_id"
        public static let lanToken = "lan.token"
        public static let pinHash = "pin.hash"
        public static let pinSalt = "pin.salt"
        public static let pinLockoutState = "pin.lockout_state"
        public static let biometricDomainStateDigest = "biometric.domain_state_sha256"
        public static let biometricRebindRequiresPin = "biometric.rebind_requires_pin"
    }

    private let backend: KeychainStorageBackend
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    public init(
        backend: KeychainStorageBackend = SystemKeychainBackend(
            service: SecurityStoreConstants.keychainServiceName,
            accessGroup: nil
        )
    ) {
        self.backend = backend
    }

    // MARK: - Device Identity

    /// Returns the persisted lowercase UUIDv4 `deviceId`, generating and persisting one if absent.
    public func ensureDeviceId() throws -> String {
        lock.lock()
        defer { lock.unlock() }

        if let cached = readCachedOrBackendLocked(forKey: AccountKeys.deviceId)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !cached.isEmpty {
            return cached
        }

        let generated = UUID().uuidString.lowercased()
        try writeThroughLocked(generated, forKey: AccountKeys.deviceId)
        return generated
    }

    /// Reads the current `deviceId` (auto-creating one in memory/Keychain if missing).
    public var currentDeviceId: String {
        (try? ensureDeviceId()) ?? UUID().uuidString.lowercased()
    }

    /// Generates and persists a fresh `deviceId` (invoked when changing `relayUrl`, aligned with Android `SettingsStore.updateRelayConfig`).
    @discardableResult
    public func rotateDeviceId() throws -> String {
        lock.lock()
        defer { lock.unlock() }

        let nextId = UUID().uuidString.lowercased()
        try writeThroughLocked(nextId, forKey: AccountKeys.deviceId)
        return nextId
    }

    // MARK: - WAN Relay Credentials (Isolated from LAN)

    public func wanSnapshot() -> WanCredentialSnapshot {
        lock.lock()
        let devId = readCachedOrBackendLocked(forKey: AccountKeys.deviceId)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let token = readCachedOrBackendLocked(forKey: AccountKeys.wanDeviceToken)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bridgeId = readCachedOrBackendLocked(forKey: AccountKeys.wanPairedBridgeId)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.unlock()

        let resolvedDeviceId = devId.isEmpty ? ((try? ensureDeviceId()) ?? "") : devId
        return WanCredentialSnapshot(
            deviceId: resolvedDeviceId,
            deviceToken: token,
            pairedBridgeId: bridgeId
        )
    }

    public func getWanDeviceToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        return readCachedOrBackendLocked(forKey: AccountKeys.wanDeviceToken)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func getPairedBridgeId() -> String {
        lock.lock()
        defer { lock.unlock() }
        return readCachedOrBackendLocked(forKey: AccountKeys.wanPairedBridgeId)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func saveWanPairing(deviceToken: String, pairedBridgeId: String) throws {
        let cleanToken = deviceToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBridgeId = pairedBridgeId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw KeychainVaultError.invalidInput("deviceToken must not be empty")
        }
        guard !cleanBridgeId.isEmpty else {
            throw KeychainVaultError.invalidInput("pairedBridgeId must not be empty")
        }

        lock.lock()
        defer { lock.unlock() }
        try writeThroughLocked(cleanToken, forKey: AccountKeys.wanDeviceToken)
        try writeThroughLocked(cleanBridgeId, forKey: AccountKeys.wanPairedBridgeId)
    }

    /// Clears ONLY WAN Relay credentials (`deviceToken` & `pairedBridgeId`), leaving `lanToken` completely untouched.
    /// Pass `rotateDeviceId: true` when saving a changed `relayUrl` (matching Android `SettingsStore.kt:280-284`).
    public func clearWanPairing(rotateDeviceId shouldRotateDeviceId: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        try deleteThroughLocked(forKey: AccountKeys.wanDeviceToken)
        try deleteThroughLocked(forKey: AccountKeys.wanPairedBridgeId)
        if shouldRotateDeviceId {
            let nextId = UUID().uuidString.lowercased()
            try writeThroughLocked(nextId, forKey: AccountKeys.deviceId)
        }
    }

    // MARK: - LAN Direct Credentials (Isolated from WAN)

    public func getLanToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        return readCachedOrBackendLocked(forKey: AccountKeys.lanToken)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var hasLanToken: Bool {
        !getLanToken().isEmpty
    }

    public func saveLanToken(_ lanToken: String) throws {
        let clean = lanToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw KeychainVaultError.invalidInput("lanToken must not be empty")
        }
        lock.lock()
        defer { lock.unlock() }
        try writeThroughLocked(clean, forKey: AccountKeys.lanToken)
    }

    /// Clears ONLY LAN `lanToken`, leaving WAN `deviceToken` and `pairedBridgeId` completely untouched.
    public func clearLanToken() throws {
        lock.lock()
        defer { lock.unlock() }
        try deleteThroughLocked(forKey: AccountKeys.lanToken)
    }

    // MARK: - Security PIN Hash & Salt

    /// Inspects Keychain PIN records and distinguishes genuine unconfigured state from corrupted/partial Keychain payloads.
    public func inspectPinRecordIntegrity() -> PinRecordIntegrityState {
        lock.lock()
        defer { lock.unlock() }

        let rawHash: String?
        let rawSalt: String?
        do {
            rawHash = try readStrictOrCachedLocked(forKey: AccountKeys.pinHash)
            rawSalt = try readStrictOrCachedLocked(forKey: AccountKeys.pinSalt)
        } catch {
            return .corrupted(reason: "Keychain read failure: \(error.localizedDescription)")
        }

        let cleanHash = rawHash?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanSalt = rawSalt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if cleanHash.isEmpty && cleanSalt.isEmpty {
            return .unconfigured
        }
        if cleanHash.isEmpty || cleanSalt.isEmpty {
            return .corrupted(reason: "Partial PIN record detected (missing hash or salt)")
        }

        let record = PinCredentialRecord(hashHex: cleanHash.lowercased(), saltHex: cleanSalt.lowercased())
        guard record.isValidRecord else {
            return .corrupted(reason: "Malformed hex length or non-hex bytes in PIN record")
        }
        return .valid(record)
    }

    public func loadPinRecord() -> PinCredentialRecord? {
        if case .valid(let record) = inspectPinRecordIntegrity() {
            return record
        }
        return nil
    }

    public func savePinRecord(hashHex: String, saltHex: String) throws {
        let cleanHash = hashHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanSalt = saltHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidate = PinCredentialRecord(hashHex: cleanHash, saltHex: cleanSalt)
        guard candidate.isValidRecord else {
            throw KeychainVaultError.invalidInput("pinHash must be 64 valid hex chars and pinSalt must be 32 valid hex chars")
        }

        lock.lock()
        defer { lock.unlock() }
        try writeThroughLocked(cleanHash, forKey: AccountKeys.pinHash)
        try writeThroughLocked(cleanSalt, forKey: AccountKeys.pinSalt)
    }

    public func clearPinRecord() throws {
        lock.lock()
        defer { lock.unlock() }
        try deleteThroughLocked(forKey: AccountKeys.pinHash)
        try deleteThroughLocked(forKey: AccountKeys.pinSalt)
        try deleteThroughLocked(forKey: AccountKeys.pinLockoutState)
        try deleteThroughLocked(forKey: AccountKeys.biometricDomainStateDigest)
        try deleteThroughLocked(forKey: AccountKeys.biometricRebindRequiresPin)
    }

    // MARK: - Biometric Domain State Anti-Tamper Storage (`evaluatedPolicyDomainState`)

    /// Returns the SHA-256 hex digest of `LAContext.evaluatedPolicyDomainState` recorded when biometrics were trusted.
    public func loadTrustedBiometricDomainStateDigest() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let digest = readCachedOrBackendLocked(forKey: AccountKeys.biometricDomainStateDigest)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              digest.count == 64 else {
            return nil
        }
        return digest
    }

    /// Saves the SHA-256 hex digest of `LAContext.evaluatedPolicyDomainState`.
    public func saveTrustedBiometricDomainStateDigest(_ digestHex: String) throws {
        let clean = digestHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count == 64 else {
            throw KeychainVaultError.invalidInput("biometricDomainStateDigest must be 64 hex chars")
        }
        lock.lock()
        defer { lock.unlock() }
        try writeThroughLocked(clean, forKey: AccountKeys.biometricDomainStateDigest)
    }

    public func clearTrustedBiometricDomainStateDigest() throws {
        lock.lock()
        defer { lock.unlock() }
        try deleteThroughLocked(forKey: AccountKeys.biometricDomainStateDigest)
        try deleteThroughLocked(forKey: AccountKeys.biometricRebindRequiresPin)
    }

    /// Persisted flag set when `evaluatedPolicyDomainState` changes so killing the App cannot bypass PIN re-verification.
    public var isBiometricRebindPinRequired: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return readCachedOrBackendLocked(forKey: AccountKeys.biometricRebindRequiresPin) == "1"
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if newValue {
                try? writeThroughLocked("1", forKey: AccountKeys.biometricRebindRequiresPin)
            } else {
                try? deleteThroughLocked(forKey: AccountKeys.biometricRebindRequiresPin)
            }
        }
    }

    // MARK: - Persisted Anti-Brute-Force Lockout Record

    internal func loadPinLockoutRecord(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> PersistedPinLockoutRecord {
        lock.lock()
        defer { lock.unlock() }
        let raw: String?
        do {
            raw = try readStrictOrCachedLocked(forKey: AccountKeys.pinLockoutState)
        } catch {
            // Fail-closed if Keychain lockout entry throws read/decode error: enforce max 300s cooldown
            return PersistedPinLockoutRecord(failedAttempts: 9, cooldownUntilMs: nowMs + 300_000)
        }
        guard let raw = raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0)
        }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PersistedPinLockoutRecord.self, from: data),
              decoded.failedAttempts >= 0 else {
            // Corrupted lockout JSON payload -> fail-closed to max cooldown and self-heal record
            let healed = PersistedPinLockoutRecord(failedAttempts: 9, cooldownUntilMs: nowMs + 300_000)
            if let healedData = try? JSONEncoder().encode(healed),
               let healedStr = String(data: healedData, encoding: .utf8) {
                try? writeThroughLocked(healedStr, forKey: AccountKeys.pinLockoutState)
            }
            return healed
        }
        return decoded
    }

    internal func savePinLockoutRecord(_ record: PersistedPinLockoutRecord) {
        lock.lock()
        defer { lock.unlock() }
        if record.failedAttempts <= 0 && record.cooldownUntilMs <= 0 {
            try? deleteThroughLocked(forKey: AccountKeys.pinLockoutState)
            return
        }
        if let data = try? JSONEncoder().encode(record),
           let json = String(data: data, encoding: .utf8) {
            try? writeThroughLocked(json, forKey: AccountKeys.pinLockoutState)
        }
    }

    // MARK: - Live Secret Redaction Feed for SanitizedLocalLogger

    /// Returns non-empty secret strings currently held in the vault so `SanitizedLocalLogger` can scrub exact matches
    /// in addition to regex token scrubbing.
    public func activeRedactionSecrets() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let keys = [
            AccountKeys.wanDeviceToken,
            AccountKeys.lanToken,
            AccountKeys.pinHash,
            AccountKeys.pinSalt
        ]
        var secrets: [String] = []
        for k in keys {
            if let val = readCachedOrBackendLocked(forKey: k)?.trimmingCharacters(in: .whitespacesAndNewlines),
               val.count >= 8 {
                secrets.append(val)
            }
        }
        return secrets
    }

    // MARK: - Private Helpers

    private func readStrictOrCachedLocked(forKey key: String) throws -> String? {
        if let mem = cache[key] {
            return mem
        }
        let loaded = try backend.readString(forKey: key)
        if let loaded = loaded {
            cache[key] = loaded
        }
        return loaded
    }

    private func readCachedOrBackendLocked(forKey key: String) -> String? {
        if let mem = cache[key] {
            return mem
        }
        guard let loaded = try? backend.readString(forKey: key) else {
            return nil
        }
        cache[key] = loaded
        return loaded
    }

    private func writeThroughLocked(_ value: String, forKey key: String) throws {
        try backend.writeString(value, forKey: key)
        cache[key] = value
    }

    private func deleteThroughLocked(forKey key: String) throws {
        try backend.deleteValue(forKey: key)
        cache.removeValue(forKey: key)
    }
}
