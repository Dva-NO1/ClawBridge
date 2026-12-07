import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Hardware biometry kind detected on the current Apple device (zero-emoji SF Symbol mapping for SwiftUI).
public enum BiometricHardwareKind: String, Sendable, Equatable, Codable {
    case none
    case faceID
    case touchID
    case opticID

    public var sfSymbolName: String {
        switch self {
        case .faceID:
            return "faceid"
        case .touchID:
            return "touchid"
        case .opticID:
            return "opticid"
        case .none:
            return "lock.fill"
        }
    }

    public var displayName: String {
        switch self {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return "生物识别"
        }
    }
}

/// Exact reason why biometric unlock transitioned seamlessly back to the 4-6 digit PIN pad.
public enum BiometricFallbackReason: String, Sendable, Equatable, Codable {
    case disabledByUser
    case cancelledOrUserChosePin
    case biometryUnavailable
    case biometryLockedOut
    case biometryEnrollmentChanged
    case authenticationFailed

    public var userFacingHint: String {
        switch self {
        case .disabledByUser:
            return "已关闭生物识别快捷解锁，请输入 4–6 位安全 PIN"
        case .cancelledOrUserChosePin:
            return "已切换为安全 PIN 验证，请输入 4–6 位数字 PIN"
        case .biometryUnavailable:
            return "当前设备生物识别不可用，请输入 4–6 位安全 PIN"
        case .biometryLockedOut:
            return "生物识别尝试次数过多已锁定，请输入 ClawBridge 安全 PIN 继续"
        case .biometryEnrollmentChanged:
            return "检测到系统 Face ID / 指纹库发生变更，请先输入一次 4–6 位安全 PIN 重新确认信任"
        case .authenticationFailed:
            return "生物识别未匹配，请输入 4–6 位安全 PIN 完成校验"
        }
    }
}

/// Outcome of `BiometricAuthService.authenticateForSecurityGate`.
public enum BiometricAuthOutcome: Sendable, Equatable {
    /// Biometric check succeeded AND `hasPin == true` + `evaluatedPolicyDomainState` integrity were verified.
    case authenticated(SecurityVerificationReceipt)
    /// Hard-blocked because the user has NOT configured a 4-6 digit security PIN yet.
    case requiresPinSetupFirst
    /// Biometrics cancelled, failed, locked out, enrollment-changed, disabled, or unavailable — caller MUST present PIN input seamlessly.
    case fallbackToPin(BiometricFallbackReason)
}

/// Hardware availability & `evaluatedPolicyDomainState` digest snapshot returned by `BiometricContextProtocol`.
public struct BiometricAvailabilitySnapshot: Sendable, Equatable {
    public let isAvailable: Bool
    public let kind: BiometricHardwareKind
    public let unavailabilityReason: BiometricFallbackReason?
    /// Lowercase 64-char SHA-256 hex digest of `LAContext.evaluatedPolicyDomainState` for enrollment tamper detection.
    public let domainStateDigestHex: String?

    public init(
        isAvailable: Bool,
        kind: BiometricHardwareKind,
        unavailabilityReason: BiometricFallbackReason? = nil,
        domainStateDigestHex: String? = nil
    ) {
        self.isAvailable = isAvailable
        self.kind = kind
        self.unavailabilityReason = unavailabilityReason
        self.domainStateDigestHex = domainStateDigestHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func computeDomainStateDigest(_ rawDomainState: Data?) -> String? {
        guard let data = rawDomainState, !data.isEmpty else { return nil }
        let bytes = PinSecurityManager.sha256Bytes(Array(data))
        return PinSecurityManager.hexEncodeLowercase(bytes)
    }
}

/// Normalized low-level evaluation result from `LAContext` or test doubles.
public enum BiometricEvaluationResult: Sendable, Equatable {
    case success
    case failure(BiometricFallbackReason)
}

/// Abstraction over `LocalAuthentication.LAContext` enabling deterministic unit testing of all Face ID / Touch ID edge cases.
public protocol BiometricContextProtocol: Sendable {
    func probeAvailability() -> BiometricAvailabilitySnapshot
    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult
}

/// Production `LocalAuthentication` adapter strictly using `.deviceOwnerAuthenticationWithBiometrics`
/// so fallback always routes to ClawBridge's own 4-6 digit PIN rather than the system device passcode.
public final class SystemBiometricContext: BiometricContextProtocol, @unchecked Sendable {
    public init() {}

    public func probeAvailability() -> BiometricAvailabilitySnapshot {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var authError: NSError?
        let canEval = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        let kind = Self.mapBiometryKind(context.biometryType)
        if canEval {
            let domainDigest = BiometricAvailabilitySnapshot.computeDomainStateDigest(context.evaluatedPolicyDomainState)
            return BiometricAvailabilitySnapshot(
                isAvailable: true,
                kind: kind,
                unavailabilityReason: nil,
                domainStateDigestHex: domainDigest
            )
        }
        let reason = Self.mapLAError(authError)
        return BiometricAvailabilitySnapshot(
            isAvailable: false,
            kind: kind,
            unavailabilityReason: reason,
            domainStateDigestHex: nil
        )
        #else
        return BiometricAvailabilitySnapshot(
            isAvailable: false,
            kind: .none,
            unavailabilityReason: .biometryUnavailable,
            domainStateDigestHex: nil
        )
        #endif
    }

    public func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedFallbackTitle = "使用安全 PIN"

        var canEvalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canEvalError) else {
            return .failure(Self.mapLAError(canEvalError))
        }

        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
                if success {
                    continuation.resume(returning: .success)
                } else {
                    continuation.resume(returning: .failure(Self.mapLAError(error as NSError?)))
                }
            }
        }
        #else
        return .failure(.biometryUnavailable)
        #endif
    }

    #if canImport(LocalAuthentication)
    private static func mapBiometryKind(_ biometryType: LABiometryType) -> BiometricHardwareKind {
        switch biometryType {
        case .faceID:
            return .faceID
        case .touchID:
            return .touchID
        default:
            if #available(iOS 17.0, macOS 14.0, *), biometryType == .opticID {
                return .opticID
            }
            return .none
        }
    }

    private static func mapLAError(_ error: NSError?) -> BiometricFallbackReason {
        guard let error = error, error.domain == LAErrorDomain,
              let code = LAError.Code(rawValue: error.code) else {
            return .authenticationFailed
        }
        switch code {
        case .userCancel, .systemCancel, .appCancel, .userFallback:
            return .cancelledOrUserChosePin
        case .biometryLockout:
            return .biometryLockedOut
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
            return .biometryUnavailable
        case .authenticationFailed:
            return .authenticationFailed
        default:
            return .authenticationFailed
        }
    }
    #endif
}

/// Face ID / Touch ID assisted unlock service enforcing two non-negotiable security iron laws:
///
/// 1. **PIN Baseline Gate**: Biometric unlock is ONLY permitted when `pinManager.hasPin == true`.
/// 2. **Biometric Domain State Tamper Protection (`evaluatedPolicyDomainState`)**: Records the SHA-256 digest of
///    the system's enrolled biometric domain state on initial bind; if new Face ID appearances or Touch ID fingerprints
///    are added/changed on the device, biometric unlock is immediately suspended until the user verifies their 4-6 digit PIN!
public final class BiometricAuthService: @unchecked Sendable {
    private let pinManager: PinSecurityManager
    private let userDefaults: UserDefaults
    private let contextFactory: @Sendable () -> BiometricContextProtocol
    private let nowMsProvider: @Sendable () -> Int64
    private let lock = NSLock()

    public init(
        pinManager: PinSecurityManager,
        userDefaults: UserDefaults = UserDefaults(suiteName: SecurityStoreConstants.appGroupIdentifier) ?? .standard,
        contextFactory: @escaping @Sendable () -> BiometricContextProtocol = { SystemBiometricContext() },
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.pinManager = pinManager
        self.userDefaults = userDefaults
        self.contextFactory = contextFactory
        self.nowMsProvider = nowMsProvider
    }

    /// User preference for Face ID / Touch ID assisted unlock.
    /// Always evaluates to `false` when `pinManager.hasPin == false`, and refuses to enable if no PIN is set.
    /// Defaults to `true` once a security PIN has been configured (aligned with Alignment Spec §4).
    public var isBiometricUnlockEnabled: Bool {
        get {
            guard pinManager.hasPin else { return false }
            lock.lock()
            defer { lock.unlock() }
            if let snakeVal = userDefaults.object(forKey: SecurityStoreConstants.biometricUnlockEnabledDefaultsKey) as? Bool {
                return snakeVal
            }
            if let camelVal = userDefaults.object(forKey: "biometricUnlockEnabled") as? Bool {
                return camelVal
            }
            return true
        }
        set {
            guard pinManager.hasPin else { return }
            lock.lock()
            userDefaults.set(newValue, forKey: SecurityStoreConstants.biometricUnlockEnabledDefaultsKey)
            userDefaults.set(newValue, forKey: "biometricUnlockEnabled")
            lock.unlock()

            if newValue && !pinManager.vault.isBiometricRebindPinRequired,
               pinManager.vault.loadTrustedBiometricDomainStateDigest() == nil,
               let currentDigest = contextFactory().probeAvailability().domainStateDigestHex,
               currentDigest.count == 64 {
                try? pinManager.vault.saveTrustedBiometricDomainStateDigest(currentDigest)
            }
        }
    }

    /// Explicit setter returning `false` if rejected because `hasPin == false`.
    @discardableResult
    public func setBiometricUnlockEnabled(_ enabled: Bool) -> Bool {
        guard pinManager.hasPin else { return false }
        isBiometricUnlockEnabled = enabled
        return true
    }

    /// Detected hardware biometry kind (`faceID`, `touchID`, `opticID`, or `none`).
    public var biometricType: BiometricHardwareKind {
        contextFactory().probeAvailability().kind
    }

    /// Whether the device hardware itself has enrolled biometrics (independent of user toggle, for diagnostics UI).
    public var isHardwareBiometryAvailable: Bool {
        contextFactory().probeAvailability().isAvailable
    }

    /// Returns `true` if `evaluatedPolicyDomainState` has changed since biometrics were bound (or a previous tamper
    /// event has not yet been cleared by entering the 4-6 digit PIN).
    public var isDomainStateTamperedOrPendingPinRebind: Bool {
        guard pinManager.hasPin else { return false }
        if pinManager.vault.isBiometricRebindPinRequired {
            return true
        }
        let probe = contextFactory().probeAvailability()
        if let trusted = pinManager.vault.loadTrustedBiometricDomainStateDigest(),
           let current = probe.domainStateDigestHex {
            if !PinSecurityManager.constantTimeEquals(current, trusted) {
                pinManager.vault.isBiometricRebindPinRequired = true
                return true
            }
        }
        return false
    }

    /// Re-establishes trust in the device's current `evaluatedPolicyDomainState` ONLY after the user proves
    /// possession of the 4-6 digit PIN (`receipt.method == .pinVerified` or `.initialPinSetup`).
    /// Never accepts a biometric receipt to re-bind domain state!
    @discardableResult
    public func rebindCurrentBiometricDomainState(using receipt: SecurityVerificationReceipt) -> Bool {
        guard pinManager.hasPin else { return false }
        guard receipt.method == .pinVerified || receipt.method == .initialPinSetup else {
            return false
        }
        let probe = contextFactory().probeAvailability()
        if let currentDigest = probe.domainStateDigestHex, currentDigest.count == 64 {
            try? pinManager.vault.saveTrustedBiometricDomainStateDigest(currentDigest)
        } else {
            try? pinManager.vault.clearTrustedBiometricDomainStateDigest()
        }
        pinManager.vault.isBiometricRebindPinRequired = false
        return true
    }

    /// True ONLY when `pinManager.hasPin == true`, user preference is enabled, hardware biometrics are ready,
    /// AND `evaluatedPolicyDomainState` has NOT been tampered with / altered.
    public var canUseBiometricsNow: Bool {
        guard pinManager.hasPin else { return false }
        guard isBiometricUnlockEnabled else { return false }
        let probe = contextFactory().probeAvailability()
        guard probe.isAvailable else { return false }
        if isDomainStateTamperedOrPendingPinRebind {
            return false
        }
        return true
    }

    /// Alias matching Module E (`ClawBridgeUI`) binding expectation.
    public var canEvaluate: Bool {
        canUseBiometricsNow
    }

    /// Primary biometric gate evaluator with dual `hasPin` baseline assertions AND `evaluatedPolicyDomainState` tamper guard.
    public func authenticateForSecurityGate(reason: String) async -> BiometricAuthOutcome {
        // HARD ASSERTION #1: Never evaluate or accept biometrics when PIN baseline is not configured!
        guard pinManager.hasPin else {
            return .requiresPinSetupFirst
        }

        guard isBiometricUnlockEnabled else {
            return .fallbackToPin(.disabledByUser)
        }

        let context = contextFactory()
        let availability = context.probeAvailability()
        guard availability.isAvailable else {
            return .fallbackToPin(availability.unavailabilityReason ?? .biometryUnavailable)
        }

        // DOMAIN STATE TAMPER GUARD #1 (Pre-Evaluation):
        if pinManager.vault.isBiometricRebindPinRequired {
            return .fallbackToPin(.biometryEnrollmentChanged)
        }
        if let currentDigest = availability.domainStateDigestHex, currentDigest.count == 64 {
            if let trustedDigest = pinManager.vault.loadTrustedBiometricDomainStateDigest() {
                if !PinSecurityManager.constantTimeEquals(currentDigest, trustedDigest) {
                    pinManager.vault.isBiometricRebindPinRequired = true
                    return .fallbackToPin(.biometryEnrollmentChanged)
                }
            } else {
                // First biometric bind while PIN is active: persist initial `evaluatedPolicyDomainState` digest
                try? pinManager.vault.saveTrustedBiometricDomainStateDigest(currentDigest)
            }
        }

        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "验证身份以执行敏感操作"
            : reason

        let evalResult = await context.evaluateBiometrics(reason: cleanReason)

        // HARD ASSERTION #2: Re-verify `hasPin` after async suspension so concurrent PIN clear cannot slip through!
        guard pinManager.hasPin else {
            return .requiresPinSetupFirst
        }

        // DOMAIN STATE TAMPER GUARD #2 (Post-Evaluation): Verify enrollment did not mutate during suspension!
        if pinManager.vault.isBiometricRebindPinRequired {
            return .fallbackToPin(.biometryEnrollmentChanged)
        }
        let postProbe = context.probeAvailability()
        if let postDigest = postProbe.domainStateDigestHex,
           let trustedDigest = pinManager.vault.loadTrustedBiometricDomainStateDigest(),
           !PinSecurityManager.constantTimeEquals(postDigest, trustedDigest) {
            pinManager.vault.isBiometricRebindPinRequired = true
            return .fallbackToPin(.biometryEnrollmentChanged)
        }

        switch evalResult {
        case .success:
            return .authenticated(
                SecurityVerificationReceipt(
                    method: .biometricWithPinBaseline,
                    verifiedAtMs: nowMsProvider()
                )
            )
        case .failure(let fallbackReason):
            return .fallbackToPin(fallbackReason)
        }
    }

    /// Convenience wrapper for high-risk approval sheets (`ClawBridgeUI`).
    public func authenticateForApproval(reason: String = "验证身份以批准高风险命令执行") async -> BiometricAuthOutcome {
        await authenticateForSecurityGate(reason: reason)
    }
}
