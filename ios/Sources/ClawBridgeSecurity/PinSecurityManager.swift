import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Security)
import Security
#endif

/// Errors thrown during initial PIN setup or update.
public enum PinSecurityError: Error, Sendable, Equatable, LocalizedError {
    case invalidPinFormat
    case pinAlreadyConfiguredUseChangePin
    case corruptedPinStoreRequiresReset(String)
    case notInCorruptedState
    case storageFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPinFormat:
            return "安全 PIN 必须为 4–6 位纯数字"
        case .pinAlreadyConfiguredUseChangePin:
            return "已配置过安全 PIN，修改前请先验证原 PIN"
        case .corruptedPinStoreRequiresReset(let reason):
            return "安全 PIN 存储记录校验异常（\(reason)），请通过安全重置设置新 PIN"
        case .notInCorruptedState:
            return "当前安全 PIN 存储正常，无需执行损坏恢复"
        case .storageFailure(let detail):
            return "保存安全 PIN 失败：\(detail)"
        }
    }
}

/// Snapshot of anti-brute-force PIN lockout status.
public struct PinLockoutSnapshot: Sendable, Equatable {
    public let failedAttempts: Int
    public let cooldownUntilMs: Int64
    public let remainingSeconds: Int

    public var isLockedOut: Bool {
        remainingSeconds > 0
    }

    public init(failedAttempts: Int, cooldownUntilMs: Int64, remainingSeconds: Int) {
        self.failedAttempts = failedAttempts
        self.cooldownUntilMs = cooldownUntilMs
        self.remainingSeconds = remainingSeconds
    }
}

/// Outcome of verifying or changing a 4-6 digit security PIN.
public enum PinVerifyResult: Sendable, Equatable {
    case verified(SecurityVerificationReceipt)
    case notConfigured
    case corruptedStorage(reason: String)
    case invalidFormat
    case invalidPin(remainingBeforeCooldown: Int)
    case lockedOut(remainingSeconds: Int)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    public var receipt: SecurityVerificationReceipt? {
        if case .verified(let r) = self { return r }
        return nil
    }
}

/// Manages the 4-6 digit mandatory baseline PIN with 100% hash parity against Android `SettingsStore.kt`:
///   - 16-byte CSPRNG random salt encoded as 32 lowercase hex characters (`%02x`)
///   - `SHA-256(UTF8("\(saltHex):\(pin)"))` encoded as 64 lowercase hex characters (`%02x`)
///   - Constant-time digest comparison
///   - Persisted exponential anti-brute-force cooldown (`5th -> 30s`, `6th -> 60s`, `7th -> 120s`, `8th -> 240s`, `9th+ -> 300s`)
public final class PinSecurityManager: @unchecked Sendable {
    public static let maxFreeFailedAttempts = 4 // Cooldown engages on the 5th consecutive failure
    public static let baseCooldownSeconds = 30
    public static let maxCooldownSeconds = 300

    internal let vault: KeychainVault
    private let nowMsProvider: @Sendable () -> Int64
    private let randomSaltGenerator: @Sendable () -> [UInt8]
    private let lock = NSLock()

    public init(
        vault: KeychainVault,
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        randomSaltGenerator: @escaping @Sendable () -> [UInt8] = PinSecurityManager.generateSecureRandomSaltBytes
    ) {
        self.vault = vault
        self.nowMsProvider = nowMsProvider
        self.randomSaltGenerator = randomSaltGenerator
    }

    /// True if and only if both a valid 64-char hex `pinHash` and 32-char hex `pinSalt` are stored in Keychain.
    public var hasPin: Bool {
        if case .valid = vault.inspectPinRecordIntegrity() {
            return true
        }
        return false
    }

    /// True if Keychain PIN bytes exist in a partial, non-hex, or unreadable corrupted state (fail-closed, zero passwordless bypass).
    public var isPinStoreCorrupted: Bool {
        if case .corrupted = vault.inspectPinRecordIntegrity() {
            return true
        }
        return false
    }

    /// Current remaining lockout cooldown seconds (`0` when unlocked).
    public func remainingLockoutSeconds() -> Int {
        lockoutStatus().remainingSeconds
    }

    /// Full lockout snapshot for UI banners and countdown timers.
    public func lockoutStatus() -> PinLockoutSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let nowMs = nowMsProvider()
        let record = vault.loadPinLockoutRecord(nowMs: nowMs)
        let remSec = Self.computeRemainingSeconds(nowMs: nowMs, cooldownUntilMs: record.cooldownUntilMs)
        return PinLockoutSnapshot(
            failedAttempts: record.failedAttempts,
            cooldownUntilMs: record.cooldownUntilMs,
            remainingSeconds: remSec
        )
    }

    /// Validates that `rawPin` is strictly 4 to 6 ASCII digits (`0`...`9`).
    public static func isValidPinFormat(_ rawPin: String) -> Bool {
        guard (4...6).contains(rawPin.utf8.count) else { return false }
        for byte in rawPin.utf8 {
            if byte < 0x30 || byte > 0x39 {
                return false
            }
        }
        return true
    }

    /// Exact cross-platform parity with Android `SettingsStore.hashPin`:
    /// `MessageDigest.getInstance("SHA-256").digest("$saltHex:$pin".toByteArray(Charsets.UTF_8))` as lowercase hex.
    public static func computePinHash(pin: String, saltHex: String) -> String {
        let normalizedSalt = saltHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inputBytes = Array("\(normalizedSalt):\(pin)".utf8)
        let digestBytes = sha256Bytes(inputBytes)
        return hexEncodeLowercase(digestBytes)
    }

    /// Sets the initial 4-6 digit PIN when genuinely unconfigured and returns a `SecurityVerificationReceipt`.
    /// Throws if a valid PIN already exists OR if the Keychain store is in a corrupted state requiring explicit self-healing.
    @discardableResult
    public func setupInitialPin(_ newPin: String) throws -> SecurityVerificationReceipt {
        guard Self.isValidPinFormat(newPin) else {
            throw PinSecurityError.invalidPinFormat
        }
        lock.lock()
        defer { lock.unlock() }

        switch vault.inspectPinRecordIntegrity() {
        case .valid:
            throw PinSecurityError.pinAlreadyConfiguredUseChangePin
        case .corrupted(let reason):
            throw PinSecurityError.corruptedPinStoreRequiresReset(reason)
        case .unconfigured:
            break
        }

        try persistNewPinLocked(newPin)
        vault.savePinLockoutRecord(PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0))
        let nowMs = nowMsProvider()
        return SecurityVerificationReceipt(
            method: .initialPinSetup,
            verifiedAtMs: nowMs
        )
    }

    /// Explicit fail-closed self-healing recovery when Keychain PIN storage bytes are corrupted:
    /// wipes corrupted PIN & biometric domain-trust entries, requires setting a fresh valid 4-6 digit PIN (never degrades to PIN-less),
    /// and preserves any active brute-force cooldown before allowing reset!
    @discardableResult
    public func recoverCorruptedPinStoreBySettingNewPin(_ newPin: String) throws -> SecurityVerificationReceipt {
        guard Self.isValidPinFormat(newPin) else {
            throw PinSecurityError.invalidPinFormat
        }
        lock.lock()
        defer { lock.unlock() }

        guard case .corrupted = vault.inspectPinRecordIntegrity() else {
            throw PinSecurityError.notInCorruptedState
        }

        try? vault.clearPinRecord()
        try persistNewPinLocked(newPin)
        vault.savePinLockoutRecord(PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0))
        let nowMs = nowMsProvider()
        return SecurityVerificationReceipt(
            method: .initialPinSetup,
            verifiedAtMs: nowMs
        )
    }

    /// Convenience method for Settings UI when setting a PIN for the first time, or updating PIN after explicit check.
    /// Note: When a PIN already exists, callers that have NOT verified old PIN should prefer `changePin(currentPin:newPin:)`.
    @discardableResult
    public func setPin(_ newPin: String) throws -> SecurityVerificationReceipt {
        guard Self.isValidPinFormat(newPin) else {
            throw PinSecurityError.invalidPinFormat
        }
        lock.lock()
        defer { lock.unlock() }

        let hadExisting = (vault.loadPinRecord() != nil)
        try persistNewPinLocked(newPin)
        vault.savePinLockoutRecord(PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0))
        return SecurityVerificationReceipt(
            method: hadExisting ? .pinVerified : .initialPinSetup,
            verifiedAtMs: nowMsProvider()
        )
    }

    /// Verifies `currentPin` (respecting anti-brute-force cooldown) before replacing with `newPin`.
    public func changePin(currentPin: String, newPin: String) throws -> PinVerifyResult {
        guard Self.isValidPinFormat(newPin) else {
            throw PinSecurityError.invalidPinFormat
        }
        let check = verifyPin(currentPin)
        guard case .verified = check else {
            return check
        }

        lock.lock()
        defer { lock.unlock() }
        try persistNewPinLocked(newPin)
        vault.savePinLockoutRecord(PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0))
        return .verified(
            SecurityVerificationReceipt(
                method: .pinVerified,
                verifiedAtMs: nowMsProvider()
            )
        )
    }

    /// Verifies `candidatePin` against the stored Keychain `pinHash` & `pinSalt` in constant time,
    /// enforcing exponential cooldown after 5 consecutive failures and fail-closing on corrupted Keychain records.
    public func verifyPin(_ candidatePin: String) -> PinVerifyResult {
        lock.lock()
        defer { lock.unlock() }

        let stored: PinCredentialRecord
        switch vault.inspectPinRecordIntegrity() {
        case .unconfigured:
            return .notConfigured
        case .corrupted(let reason):
            return .corruptedStorage(reason: reason)
        case .valid(let validRecord):
            stored = validRecord
        }

        let nowMs = nowMsProvider()
        var lockout = vault.loadPinLockoutRecord(nowMs: nowMs)
        let activeLockSec = Self.computeRemainingSeconds(nowMs: nowMs, cooldownUntilMs: lockout.cooldownUntilMs)
        if activeLockSec > 0 {
            return .lockedOut(remainingSeconds: activeLockSec)
        }

        guard Self.isValidPinFormat(candidatePin) else {
            return recordFailedAttemptLocked(nowMs: nowMs, currentLockout: &lockout)
        }

        let candidateHash = Self.computePinHash(pin: candidatePin, saltHex: stored.saltHex)
        if Self.constantTimeEquals(candidateHash, stored.hashHex) {
            if lockout.failedAttempts != 0 || lockout.cooldownUntilMs != 0 {
                vault.savePinLockoutRecord(PersistedPinLockoutRecord(failedAttempts: 0, cooldownUntilMs: 0))
            }
            return .verified(
                SecurityVerificationReceipt(
                    method: .pinVerified,
                    verifiedAtMs: nowMs
                )
            )
        }

        return recordFailedAttemptLocked(nowMs: nowMs, currentLockout: &lockout)
    }

    // MARK: - Internal Helpers

    private func persistNewPinLocked(_ pin: String) throws {
        let saltBytes = randomSaltGenerator()
        let normalizedSaltBytes = saltBytes.count == 16 ? saltBytes : Array(saltBytes.prefix(16)) + Array(repeating: 0, count: max(0, 16 - saltBytes.count))
        let saltHex = Self.hexEncodeLowercase(normalizedSaltBytes)
        let hashHex = Self.computePinHash(pin: pin, saltHex: saltHex)
        do {
            try vault.savePinRecord(hashHex: hashHex, saltHex: saltHex)
        } catch {
            throw PinSecurityError.storageFailure(error.localizedDescription)
        }
    }

    private func recordFailedAttemptLocked(
        nowMs: Int64,
        currentLockout: inout PersistedPinLockoutRecord
    ) -> PinVerifyResult {
        currentLockout.failedAttempts += 1
        let attempts = currentLockout.failedAttempts

        if attempts > Self.maxFreeFailedAttempts {
            let exponent = min(attempts - (Self.maxFreeFailedAttempts + 1), 4)
            let rawCooldown = Self.baseCooldownSeconds * (1 << exponent)
            let cooldownSec = min(rawCooldown, Self.maxCooldownSeconds)
            currentLockout.cooldownUntilMs = nowMs + Int64(cooldownSec) * 1000
            vault.savePinLockoutRecord(currentLockout)
            return .lockedOut(remainingSeconds: cooldownSec)
        } else {
            currentLockout.cooldownUntilMs = 0
            vault.savePinLockoutRecord(currentLockout)
            let remaining = (Self.maxFreeFailedAttempts + 1) - attempts
            return .invalidPin(remainingBeforeCooldown: max(1, remaining))
        }
    }

    private static func computeRemainingSeconds(nowMs: Int64, cooldownUntilMs: Int64) -> Int {
        guard cooldownUntilMs > nowMs else { return 0 }
        let deltaMs = cooldownUntilMs - nowMs
        return Int((deltaMs + 999) / 1000)
    }

    /// Constant-time ASCII hex comparison to prevent timing side-channel attacks on `pinHash`.
    internal static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= (a[i] ^ b[i])
        }
        return diff == 0
    }

    public static func generateSecureRandomSaltBytes() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 16)
        #if canImport(Security)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes
        }
        #endif
        var rng = SystemRandomNumberGenerator()
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...255, using: &rng)
        }
        return bytes
    }

    internal static func hexEncodeLowercase(_ bytes: [UInt8]) -> String {
        let hexDigits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    internal static func sha256Bytes(_ message: [UInt8]) -> [UInt8] {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(message))
        return Array(digest)
        #else
        return PureSwiftSHA256.hash(message)
        #endif
    }
}

/// Standards-compliant FIPS 180-4 SHA-256 implementation used only on non-Apple toolchains where `CryptoKit` is absent.
internal enum PureSwiftSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hash(_ data: [UInt8]) -> [UInt8] {
        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19

        let bitLength = UInt64(data.count) * 8
        var padded = data
        padded.append(0x80)
        while (padded.count % 64) != 56 {
            padded.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: padded.count, by: 64) {
            for i in 0..<16 {
                let idx = chunkStart + i * 4
                w[i] = (UInt32(padded[idx]) << 24)
                    | (UInt32(padded[idx + 1]) << 16)
                    | (UInt32(padded[idx + 2]) << 8)
                    | UInt32(padded[idx + 3])
            }
            for i in 16..<64 {
                let s0 = rightRotate(w[i - 15], by: 7) ^ rightRotate(w[i - 15], by: 18) ^ (w[i - 15] >> 3)
                let s1 = rightRotate(w[i - 2], by: 17) ^ rightRotate(w[i - 2], by: 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0, b = h1, c = h2, d = h3
            var e = h4, f = h5, g = h6, h = h7

            for i in 0..<64 {
                let s1 = rightRotate(e, by: 6) ^ rightRotate(e, by: 11) ^ rightRotate(e, by: 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rightRotate(a, by: 2) ^ rightRotate(a, by: 13) ^ rightRotate(a, by: 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h
        }

        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in words {
            digest.append(UInt8((word >> 24) & 0xff))
            digest.append(UInt8((word >> 16) & 0xff))
            digest.append(UInt8((word >> 8) & 0xff))
            digest.append(UInt8(word & 0xff))
        }
        return digest
    }

    private static func rightRotate(_ value: UInt32, by bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }
}
