import Foundation

/// Shared constants for ClawBridge iOS security storage and App Group containers.
public enum SecurityStoreConstants {
    public static let appGroupIdentifier = "group.com.clawbridge.mobile"
    public static let keychainServiceName = "com.clawbridge.mobile.security.v1"
    public static let biometricUnlockEnabledDefaultsKey = "biometric_unlock_enabled"
    public static let resolvedApprovalsFileName = "resolved_approval_ids.json"
    public static let seenNotifyIdsFileName = "seen_notify_ids.json"
    public static let defaultIdempotencyRingCapacity = 500
}

/// Indicates how an in-app security gate was satisfied.
public enum SecurityVerificationMethod: String, Sendable, Equatable, Codable {
    /// Verified by entering the existing 4-6 digit security PIN.
    case pinVerified = "pin_verified"
    /// Verified by setting up a new 4-6 digit security PIN when none existed previously.
    case initialPinSetup = "initial_pin_setup"
    /// Verified via Face ID / Touch ID (`LocalAuthentication`) while `hasPin == true` was enforced.
    case biometricWithPinBaseline = "biometric_with_pin_baseline"
}

/// Unforgeable proof token minted exclusively inside `ClawBridgeSecurity` after passing
/// either 4-6 digit PIN verification/setup or Face ID / Touch ID (strictly gated on `hasPin == true`).
///
/// External modules (`ClawBridgeUI`, `ClawBridgePlatform`, etc.) cannot instantiate this struct directly,
/// making it impossible at compile time to forge `pinVerified: true` on high-risk approvals.
public struct SecurityVerificationReceipt: Sendable, Equatable {
    public static let defaultValidityWindowMs: Int64 = 60_000

    public let receiptId: String
    public let method: SecurityVerificationMethod
    public let verifiedAtMs: Int64
    public let expiresAtMs: Int64

    internal init(
        receiptId: String = UUID().uuidString.lowercased(),
        method: SecurityVerificationMethod,
        verifiedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        expiresAtMs: Int64? = nil
    ) {
        self.receiptId = receiptId
        self.method = method
        self.verifiedAtMs = verifiedAtMs
        self.expiresAtMs = expiresAtMs ?? (verifiedAtMs + Self.defaultValidityWindowMs)
    }

    /// Exact millisecond boundary check: valid when `nowMs < expiresAtMs` (`nowMs == expiresAtMs - 1` passes; `nowMs >= expiresAtMs` expires).
    public func isExpired(at nowMs: Int64) -> Bool {
        nowMs >= expiresAtMs
    }
}
