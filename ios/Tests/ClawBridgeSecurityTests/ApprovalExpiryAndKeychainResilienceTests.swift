import XCTest
import ClawBridgeProtocol
@testable import ClawBridgeSecurity

final class ApprovalExpiryAndKeychainResilienceTests: XCTestCase {

    // MARK: - 1. Millisecond-Exact `expiresAtMs` Boundary (`now == expiresAt - 1` Pass vs `now >= expiresAt` Block)

    @MainActor
    func testMillisecondExactApprovalExpiryBoundaryBlocksZeroPacketsAtOrAfterExpiresAt() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeExpiry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = PreciseMsClock(nowMs: 1_700_000_000_000)
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault, nowMsProvider: { clock.nowMs })
        _ = try pinManager.setupInitialPin("2468")
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            contextFactory: { UnavailableBioContext() },
            nowMsProvider: { clock.nowMs }
        )

        var dispatched: [ApprovalRespondPayload] = []
        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true)),
            nowMsProvider: { clock.nowMs },
            sendApprovalRespond: { cmd in
                dispatched.append(cmd)
                return true
            }
        )

        let expiresAtA: Int64 = 1_700_000_010_000
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-ms-just-in-time",
                sessionId: "sess-exp",
                commandPreview: "rm -rf ./tmp_a",
                riskLevel: .high,
                ts: 1_700_000_000_000
            ),
            expiresAtMs: expiresAtA
        )

        // Advance to `expiresAt - 1` (1_700_000_009_999): MUST still allow execution!
        clock.nowMs = expiresAtA - 1
        XCTAssertFalse(coordinator.isApprovalExpired("appr-ms-just-in-time"))
        coordinator.requestApprove("appr-ms-just-in-time")
        XCTAssertNotNil(coordinator.activePrompt)
        coordinator.submitPinInActivePrompt("2468")
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0].approvalId, "appr-ms-just-in-time")
        XCTAssertTrue(dispatched[0].pinVerified)

        // Case B: User opens prompt at `expiresAtB - 500ms`, then finishes entering PIN at exact `now == expiresAtB` -> MUST block & send 0 frames!
        let expiresAtB: Int64 = 1_700_000_020_000
        clock.nowMs = expiresAtB - 500
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-ms-expired-at-boundary",
                sessionId: "sess-exp",
                commandPreview: "rm -rf ./tmp_b",
                riskLevel: .high,
                ts: 1_700_000_015_000
            ),
            expiresAtMs: expiresAtB
        )
        coordinator.requestApprove("appr-ms-expired-at-boundary")
        XCTAssertNotNil(coordinator.activePrompt)

        // Exact boundary `now == expiresAtB`: blocked!
        clock.nowMs = expiresAtB
        XCTAssertTrue(coordinator.isApprovalExpired("appr-ms-expired-at-boundary"))
        coordinator.submitPinInActivePrompt("2468")
        XCTAssertEqual(dispatched.count, 1, "Must NEVER emit approval.respond when nowMs >= expiresAtMs")
        XCTAssertTrue(coordinator.pendingApprovals.isEmpty)
        XCTAssertNil(coordinator.activePrompt)
        XCTAssertEqual(coordinator.lastFeedbackBanner?.isError, true)

        // Case C: Low-risk background quick-approve at `expiresAtC + 1` -> blocked with 0 frames!
        let expiresAtC: Int64 = 1_700_000_030_000
        clock.nowMs = expiresAtC - 100
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-ms-low-expired",
                sessionId: "sess-exp",
                commandPreview: "git status",
                riskLevel: .low,
                ts: 1_700_000_025_000
            ),
            expiresAtMs: expiresAtC
        )
        clock.nowMs = expiresAtC + 1
        XCTAssertFalse(
            coordinator.executeLowRiskQuickApproveFromBackground(approvalId: "appr-ms-low-expired", sessionId: "sess-exp")
        )
        XCTAssertEqual(dispatched.count, 1, "Background quick-approve must also block at nowMs >= expiresAtMs")
    }

    @MainActor
    func testReceiptMillisecondExpiryAndSingleUseAntiReplayEnforcement() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeReceiptExp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = PreciseMsClock(nowMs: 1_700_100_000_000)
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault, nowMsProvider: { clock.nowMs })
        _ = try pinManager.setupInitialPin("13579")
        let bioService = BiometricAuthService(pinManager: pinManager, nowMsProvider: { clock.nowMs })

        var dispatched: [ApprovalRespondPayload] = []
        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true)),
            nowMsProvider: { clock.nowMs },
            sendApprovalRespond: { cmd in
                dispatched.append(cmd)
                return true
            }
        )

        coordinator.ingestApprovalList([
            PendingApproval(approvalId: "r-1", sessionId: "s1", commandPreview: "rm a", riskLevel: .high, ts: 1),
            PendingApproval(approvalId: "r-2", sessionId: "s1", commandPreview: "rm b", riskLevel: .high, ts: 2),
            PendingApproval(approvalId: "r-3", sessionId: "s1", commandPreview: "rm c", riskLevel: .high, ts: 3)
        ])

        // Receipt 1 minted at T=1_700_100_000_000 -> expiresAt = T + 60_000
        let receipt1 = try XCTUnwrap(pinManager.verifyPin("13579").receipt)
        clock.nowMs = receipt1.expiresAtMs - 1
        let out1 = coordinator.respondApproval(approvalId: "r-1", sessionId: "s1", decision: .approve, receipt: receipt1)
        if case .sent = out1 {} else { XCTFail("Expected r-1 to succeed at expiresAt - 1") }

        // Replaying the SAME `receipt1` for `r-2` at the exact same millisecond MUST be blocked!
        let replayOut = coordinator.respondApproval(approvalId: "r-2", sessionId: "s1", decision: .approve, receipt: receipt1)
        XCTAssertEqual(replayOut, .blockedRequiresSecurityGate(approvalId: "r-2"))
        XCTAssertEqual(dispatched.count, 1)

        // Fresh receipt2 tested at exact `now == receipt2.expiresAtMs` -> MUST be blocked as expired!
        let receipt2 = try XCTUnwrap(pinManager.verifyPin("13579").receipt)
        clock.nowMs = receipt2.expiresAtMs
        XCTAssertTrue(receipt2.isExpired(at: clock.nowMs))
        let expiredReceiptOut = coordinator.respondApproval(approvalId: "r-3", sessionId: "s1", decision: .approve, receipt: receipt2)
        XCTAssertEqual(expiredReceiptOut, .blockedRequiresSecurityGate(approvalId: "r-3"))
        XCTAssertEqual(dispatched.count, 1)
    }

    // MARK: - 2. Full Progressive Anti-Brute-Force Cooldown Ladder (`30s -> 60s -> 120s -> 240s -> 300s` Cap)

    func testFullProgressiveCooldownLadderAndExactMillisecondUnlock() throws {
        let clock = PreciseMsClock(nowMs: 1_700_200_000_000)
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let manager = PinSecurityManager(vault: vault, nowMsProvider: { clock.nowMs })
        _ = try manager.setupInitialPin("8642")

        // Attempts 1..4: free retries counting down 4 -> 1
        for rem in [4, 3, 2, 1] {
            XCTAssertEqual(manager.verifyPin("0000"), .invalidPin(remainingBeforeCooldown: rem))
        }

        // Attempts 5..10: progressive exponential ladder capped at 300s
        let expectedCooldowns = [30, 60, 120, 240, 300, 300]
        for expectedSec in expectedCooldowns {
            let result = manager.verifyPin("0000")
            XCTAssertEqual(result, .lockedOut(remainingSeconds: expectedSec))

            let unlockAtMs = clock.nowMs + Int64(expectedSec) * 1000
            // 1 millisecond before cooldown ends (`unlockAtMs - 1`): STILL locked with 1s remaining!
            clock.nowMs = unlockAtMs - 1
            XCTAssertEqual(manager.verifyPin("8642"), .lockedOut(remainingSeconds: 1))

            // Exact millisecond cooldown expires (`unlockAtMs`): unlocked for next attempt
            clock.nowMs = unlockAtMs
            XCTAssertEqual(manager.remainingLockoutSeconds(), 0)
        }

        // Entering valid PIN after 300s cap expires succeeds and resets failure counter completely
        let ok = manager.verifyPin("8642")
        XCTAssertTrue(ok.isVerified)
        XCTAssertEqual(manager.lockoutStatus().failedAttempts, 0)
        XCTAssertEqual(manager.verifyPin("9999"), .invalidPin(remainingBeforeCooldown: 4))
    }

    // MARK: - 3. Corrupted Keychain Payload Fail-Closed Rejection & Zero-Bypass Self-Healing

    @MainActor
    func testCorruptedKeychainPayloadsFailClosedNeverDegradeToPinlessAndSelfHealOnlyWithNewPin() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeCorruptKC-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Scenario A: Non-hex / truncated `pin.hash` bytes in Keychain
        let corruptedBackend = InMemoryKeychainBackend(initialValues: [
            KeychainVault.AccountKeys.pinHash: "corrupted_non_hex_bytes_!!!!",
            KeychainVault.AccountKeys.pinSalt: "00112233445566778899aabbccddeeff"
        ])
        let vault = KeychainVault(backend: corruptedBackend)
        let pinManager = PinSecurityManager(vault: vault)
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            contextFactory: { AlwaysSuccessBioContext() }
        )

        XCTAssertFalse(pinManager.hasPin)
        XCTAssertTrue(pinManager.isPinStoreCorrupted)

        // 1) PIN verify MUST return `.corruptedStorage`, NEVER `.verified`
        if case .corruptedStorage = pinManager.verifyPin("1234") {
            // Expected fail-closed
        } else {
            XCTFail("Expected .corruptedStorage when pin.hash is malformed")
        }

        // 2) Face ID MUST hard-block even when hardware claims success
        let bioOut = await bioService.authenticateForApproval()
        XCTAssertEqual(bioOut, .requiresPinSetupFirst)
        XCTAssertFalse(bioService.canUseBiometricsNow)

        // 3) Silent `setupInitialPin` MUST throw `.corruptedPinStoreRequiresReset`
        XCTAssertThrowsError(try pinManager.setupInitialPin("5566")) { err in
            guard case PinSecurityError.corruptedPinStoreRequiresReset = err else {
                return XCTFail("Expected corruptedPinStoreRequiresReset, got \(err)")
            }
        }

        // 4) Coordinator NEVER degrades to passwordless on high-risk approve OR reject when PIN store is corrupted;
        //    entering a new valid 4-6 digit PIN in the recovery prompt self-heals Keychain and completes verification!
        var dispatched: [ApprovalRespondPayload] = []
        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true)),
            sendApprovalRespond: { cmd in
                dispatched.append(cmd)
                return true
            }
        )
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-corrupt-heal",
                sessionId: "s-heal",
                commandPreview: "powershell -File deploy.ps1",
                riskLevel: .high,
                ts: 5000
            )
        )
        coordinator.requestReject("appr-corrupt-heal")
        // Because store was corrupted (not genuinely unconfigured), even Reject demands fixing the PIN first!
        XCTAssertEqual(coordinator.activePrompt?.step, .setupPinRequired)
        XCTAssertTrue(dispatched.isEmpty)

        coordinator.submitPinInActivePrompt("789012")
        XCTAssertFalse(pinManager.isPinStoreCorrupted)
        XCTAssertTrue(pinManager.hasPin)
        XCTAssertTrue(pinManager.verifyPin("789012").isVerified)
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched[0].pinVerified, true)

        // Scenario B: Corrupted `pin.lockout_state` JSON during brute-force -> fail-closes to max 300s lockout!
        let clock = PreciseMsClock(nowMs: 1_700_300_000_000)
        let badLockoutBackend = InMemoryKeychainBackend(initialValues: [
            KeychainVault.AccountKeys.pinHash: PinSecurityManager.computePinHash(
                pin: "1234",
                saltHex: "00112233445566778899aabbccddeeff"
            ),
            KeychainVault.AccountKeys.pinSalt: "00112233445566778899aabbccddeeff",
            KeychainVault.AccountKeys.pinLockoutState: "{malformed_lockout_json"
        ])
        let lockoutVault = KeychainVault(backend: badLockoutBackend)
        let lockoutManager = PinSecurityManager(vault: lockoutVault, nowMsProvider: { clock.nowMs })
        XCTAssertEqual(
            lockoutManager.verifyPin("1234"),
            .lockedOut(remainingSeconds: 300),
            "Corrupted lockout JSON must fail-close to 300s cooldown rather than resetting attempts to 0"
        )

        // Scenario C: Keychain backend throwing OSStatus / read failure -> fail-closes as `.corrupted`
        let failingVault = KeychainVault(backend: ThrowingKeychainBackend())
        let failingManager = PinSecurityManager(vault: failingVault)
        XCTAssertFalse(failingManager.hasPin)
        XCTAssertTrue(failingManager.isPinStoreCorrupted)
        if case .corruptedStorage = failingManager.verifyPin("1234") {
            // Expected
        } else {
            XCTFail("Throwing Keychain backend must fail-close as .corruptedStorage")
        }
    }
}

private final class PreciseMsClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _nowMs: Int64

    init(nowMs: Int64) {
        self._nowMs = nowMs
    }

    var nowMs: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _nowMs
        }
        set {
            lock.lock()
            _nowMs = newValue
            lock.unlock()
        }
    }
}

private struct UnavailableBioContext: BiometricContextProtocol {
    func probeAvailability() -> BiometricAvailabilitySnapshot {
        BiometricAvailabilitySnapshot(isAvailable: false, kind: .none, unavailabilityReason: .biometryUnavailable)
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        .failure(.biometryUnavailable)
    }
}

private struct AlwaysSuccessBioContext: BiometricContextProtocol {
    func probeAvailability() -> BiometricAvailabilitySnapshot {
        BiometricAvailabilitySnapshot(
            isAvailable: true,
            kind: .faceID,
            domainStateDigestHex: String(repeating: "a", count: 64)
        )
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        .success
    }
}

private struct ThrowingKeychainBackend: KeychainStorageBackend {
    func readString(forKey key: String) throws -> String? {
        throw KeychainVaultError.osStatus(-25308) // errSecInteractionNotAllowed
    }

    func writeString(_ value: String, forKey key: String) throws {
        throw KeychainVaultError.osStatus(-25308)
    }

    func deleteValue(forKey key: String) throws {
        throw KeychainVaultError.osStatus(-25308)
    }
}
