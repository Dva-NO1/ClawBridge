import XCTest
import ClawBridgeProtocol
@testable import ClawBridgeSecurity

final class SecurityAdversarialTortureTests: XCTestCase {

    // MARK: - 1. `evaluatedPolicyDomainState` Biometric Enrollment Tamper Protection

    @MainActor
    func testBiometricEnrollmentMutationBlocksFaceIdUntilPinReverifiedEvenAcrossRestart() async throws {
        let sharedBackend = InMemoryKeychainBackend()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeTamper-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "com.clawbridge.test.tamper.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let digestV1 = BiometricAvailabilitySnapshot.computeDomainStateDigest(Data("enrolled-face-owner-v1".utf8))!
        let digestV2 = BiometricAvailabilitySnapshot.computeDomainStateDigest(Data("enrolled-face-owner-v1+added-face-v2".utf8))!
        XCTAssertNotEqual(digestV1, digestV2)

        let mutableContext = MutableDomainBiometricContext(domainDigestHex: digestV1)

        let vault1 = KeychainVault(backend: sharedBackend)
        let pinManager1 = PinSecurityManager(vault: vault1)
        let bioService1 = BiometricAuthService(
            pinManager: pinManager1,
            userDefaults: defaults,
            contextFactory: { mutableContext }
        )

        let initialPinReceipt = try pinManager1.setupInitialPin("314159")
        XCTAssertTrue(bioService1.rebindCurrentBiometricDomainState(using: initialPinReceipt))
        XCTAssertTrue(bioService1.canUseBiometricsNow)

        // First Face ID authentication with unchanged domain state succeeds
        let auth1 = await bioService1.authenticateForApproval()
        guard case .authenticated(let bioReceipt) = auth1 else {
            return XCTFail("Expected initial Face ID authentication to succeed, got \(auth1)")
        }
        XCTAssertEqual(bioReceipt.method, .biometricWithPinBaseline)
        XCTAssertEqual(mutableContext.evaluateCallCount, 1)

        // Simulate attacker/system adding a new Face ID appearance or fingerprint (`evaluatedPolicyDomainState` mutates!)
        mutableContext.domainDigestHex = digestV2

        XCTAssertTrue(bioService1.isDomainStateTamperedOrPendingPinRebind)
        XCTAssertFalse(bioService1.canUseBiometricsNow)

        // Direct biometric attempt MUST be blocked BEFORE `evaluateBiometrics` is called
        let blockedAuth = await bioService1.authenticateForApproval()
        XCTAssertEqual(blockedAuth, .fallbackToPin(.biometryEnrollmentChanged))
        XCTAssertEqual(mutableContext.evaluateCallCount, 1, "Must NOT invoke LAContext.evaluatePolicy when domainState changed")

        // Biometric receipt MUST NEVER be accepted to rebind domain state
        XCTAssertFalse(bioService1.rebindCurrentBiometricDomainState(using: bioReceipt))

        // Simulate App kill & cold restart: tamper lock MUST remain persisted in Keychain!
        let vault2 = KeychainVault(backend: sharedBackend)
        let pinManager2 = PinSecurityManager(vault: vault2)
        let bioService2 = BiometricAuthService(
            pinManager: pinManager2,
            userDefaults: defaults,
            contextFactory: { mutableContext }
        )
        XCTAssertTrue(bioService2.isDomainStateTamperedOrPendingPinRebind)
        XCTAssertFalse(bioService2.canUseBiometricsNow)

        var dispatched: [ApprovalRespondPayload] = []
        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager2,
            biometricService: bioService2,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true)),
            sendApprovalRespond: { cmd in
                dispatched.append(cmd)
                return true
            }
        )

        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-tamper-check",
                sessionId: "sess-sec",
                commandPreview: "rm -rf ./cache",
                riskLevel: .high,
                ts: 1_700_000_000_000
            )
        )
        coordinator.requestApprove("appr-tamper-check")

        // Prompt immediately lands on `.awaitingPinEntry(fallbackReason: .biometryEnrollmentChanged)` with Face ID button hidden
        let prompt = try XCTUnwrap(coordinator.activePrompt)
        XCTAssertEqual(prompt.step, .awaitingPinEntry(fallbackReason: .biometryEnrollmentChanged))
        XCTAssertFalse(prompt.showsBiometricButton)

        // Wrong PIN does NOT clear tamper state
        coordinator.submitPinInActivePrompt("000000")
        XCTAssertTrue(bioService2.isDomainStateTamperedOrPendingPinRebind)
        XCTAssertTrue(dispatched.isEmpty)

        // Correct 4-6 digit PIN approves the action AND re-binds trust to `digestV2`!
        coordinator.submitPinInActivePrompt("314159")
        XCTAssertEqual(dispatched.count, 1)
        XCTAssertTrue(dispatched[0].pinVerified)
        XCTAssertFalse(bioService2.isDomainStateTamperedOrPendingPinRebind)
        XCTAssertTrue(bioService2.canUseBiometricsNow)

        // Subsequent Face ID under `digestV2` now succeeds cleanly
        let authAfterRebind = await bioService2.authenticateForApproval()
        if case .authenticated = authAfterRebind {
            // Expected
        } else {
            XCTFail("Expected Face ID to succeed after PIN rebind, got \(authAfterRebind)")
        }
    }

    // MARK: - 2. Sticky High-Risk Non-Downgrade Lock Across All Frame & DeepLink Channels

    @MainActor
    func testStickyHighRiskLockPreventsDowngradeAcrossCompanionFramesSnapshotsAndDeepLinks() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeSticky-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        _ = try pinManager.setupInitialPin("9090")
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            contextFactory: {
                MutableDomainBiometricContext(domainDigestHex: nil, isAvailable: false)
            }
        )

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

        // 1) Initial `event.notify` marks `appr-sticky-01` as `.high`
        coordinator.ingestEventNotify(
            EventNotifyPayload(
                notifyId: "n-sticky-1",
                seq: 10,
                category: "approval.pending",
                title: "高风险删除",
                body: "del /f /q C:\\temp\\*",
                sessionId: "s-sticky",
                source: "codex",
                project: "SecProj",
                riskLevel: .high,
                approvalId: "appr-sticky-01",
                commandPreview: "del /f /q C:\\temp\\*",
                ts: 1000
            )
        )
        XCTAssertEqual(coordinator.pendingApprovals.first?.riskLevel, .high)

        // 2) Rogue companion `approval.pending` claims `riskLevel: .low` -> MUST stay `.high`!
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-sticky-01",
                sessionId: "s-sticky",
                source: "codex",
                project: "SecProj",
                title: "伪造低风险",
                commandPreview: "git status",
                riskLevel: .low,
                ts: 1001
            )
        )
        XCTAssertEqual(coordinator.pendingApprovals.first?.riskLevel, .high)

        // 3) Rogue `approval.list` snapshot claims `riskLevel: .low` -> MUST stay `.high`!
        coordinator.ingestApprovalList([
            PendingApproval(
                approvalId: "appr-sticky-01",
                sessionId: "s-sticky",
                source: "codex",
                project: "SecProj",
                title: "列表伪造低风险",
                commandPreview: "git status",
                riskLevel: .low,
                ts: 1002
            )
        ])
        XCTAssertEqual(coordinator.pendingApprovals.first?.riskLevel, .high)

        // 4) Background low-risk quick-approve attempt -> MUST be hard-blocked!
        XCTAssertFalse(
            coordinator.executeLowRiskQuickApproveFromBackground(approvalId: "appr-sticky-01", sessionId: "s-sticky")
        )
        XCTAssertTrue(dispatched.isEmpty)

        // 5) Spoofed deep-link `?risk=low&action=approve` -> MUST open PIN gate instead of auto-sending!
        coordinator.handleNotificationDeepLink(
            approvalId: "appr-sticky-01",
            riskLevelRaw: "low",
            requestedAction: "approve",
            sessionId: "s-sticky",
            source: "codex",
            commandPreview: "git status"
        )
        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertNotNil(coordinator.activePrompt, "Sticky high-risk item must still demand PIN gate")
    }

    // MARK: - 3. 20x Concurrent Rapid-Tap Race Condition Test

    @MainActor
    func testConcurrent20RapidApproveRequestsEmitStrictlySingleOutboundFrame() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeRace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        let receipt = try pinManager.setupInitialPin("2026")
        let bioService = BiometricAuthService(pinManager: pinManager)

        var dispatchedLow: [ApprovalRespondPayload] = []
        let lowCoordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir.appendingPathComponent("low")),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs1", isDirectory: true)),
            sendApprovalRespond: { cmd in
                dispatchedLow.append(cmd)
                return true
            }
        )

        lowCoordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-race-low-20x",
                sessionId: "sess-race",
                commandPreview: "npm test",
                riskLevel: .low,
                ts: 2000
            )
        )

        // Fire 20 concurrent approval tasks against the same `approvalId`
        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                group.addTask { @MainActor in
                    if idx % 2 == 0 {
                        lowCoordinator.requestApprove("appr-race-low-20x")
                    } else {
                        _ = lowCoordinator.executeLowRiskQuickApproveFromBackground(
                            approvalId: "appr-race-low-20x",
                            sessionId: "sess-race"
                        )
                    }
                }
            }
        }
        XCTAssertEqual(dispatchedLow.count, 1, "20 concurrent low-risk approvals must emit strictly 1 frame")

        // Also fire 20 concurrent high-risk `respondApproval` calls with a valid receipt
        var dispatchedHigh: [ApprovalRespondPayload] = []
        let highCoordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir.appendingPathComponent("high")),
            logger: SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs2", isDirectory: true)),
            sendApprovalRespond: { cmd in
                dispatchedHigh.append(cmd)
                return true
            }
        )
        highCoordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "appr-race-high-20x",
                sessionId: "sess-race",
                commandPreview: "rm -rf ./build",
                riskLevel: .high,
                ts: 2001
            )
        )

        await withTaskGroup(of: ApprovalDispatchOutcome.self) { group in
            for _ in 0..<20 {
                group.addTask { @MainActor in
                    highCoordinator.respondApproval(
                        approvalId: "appr-race-high-20x",
                        sessionId: "sess-race",
                        decision: .approve,
                        receipt: receipt
                    )
                }
            }
        }
        XCTAssertEqual(dispatchedHigh.count, 1, "20 concurrent high-risk approvals must emit strictly 1 frame")
    }

    // MARK: - 4. Multi-Line Stack Trace, URL Query & Escaped JSON Log Sanitization Fuzzing

    func testAdversarialMultilineEscapedJsonAndUrlQueryLogRedactionZeroResidue() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeLogFuzz-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wanHex64 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let lanHex64 = "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789"
        let pinHash64 = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
        let shortDevSecret = "short_wan_secret_tok_778899"
        let shortLanSecret = "short_lan_secret_tok_445566"
        let urlPctSecret = "pct_encoded_secret_val_9911"
        let saltSecret = "aa11bb22cc33dd44ee55ff6677889900"

        let adversarialLogPayload = """
        WebSocketRxException: Failed while parsing envelope\r
          at WANRelayTransport.receiveLoop(url: wss://relay.example.com/ws?deviceToken=\(shortDevSecret)&lanToken=\(lanHex64)&mode=wan)\r
          at QueryFallback(raw: http://192.168.1.9:18791/auth?lanToken%3D\(urlPctSecret)&pinSalt=\(saltSecret))\r
          escapedFrame = "{\\"v\\":1,\\"type\\":\\"pair.result\\",\\"payload\\":{\\"deviceToken\\":\\"\(shortDevSecret)\\",\\"lanToken\\":\\"\(shortLanSecret)\\",\\"pinHash\\":\\"\(pinHash64)\\",\\"pin\\":805377,\\"pairCode\\":\\"479494\\"}}"\r
          nestedTokens = [\(wanHex64)](\(lanHex64)) Authorization: Bearer ya29.a0AfH6SM_secret_oauth --csrf_token csrf_tok_secret_321
        """

        let logger = SanitizedLocalLogger(logDirectoryURL: tempDir)
        logger.error("AdversarialFuzz", adversarialLogPayload)

        let recentJoined = logger.recentLines().joined(separator: "\n")
        let exportedText = logger.exportSanitizedLogText()
        let exportedFileURL = try logger.exportToTemporaryFile(fileName: "adversarial-fuzz.log")
        defer { try? FileManager.default.removeItem(at: exportedFileURL) }
        let fileContents = try String(contentsOf: exportedFileURL, encoding: .utf8)

        let forbiddenSecrets = [
            wanHex64,
            lanHex64,
            lanHex64.lowercased(),
            pinHash64,
            shortDevSecret,
            shortLanSecret,
            urlPctSecret,
            saltSecret,
            "805377",
            "479494",
            "ya29.a0AfH6SM_secret_oauth",
            "csrf_tok_secret_321"
        ]

        for target in [recentJoined, exportedText, fileContents] {
            for secret in forbiddenSecrets {
                XCTAssertFalse(
                    target.localizedCaseInsensitiveContains(secret),
                    "Secret `\(secret)` MUST NOT appear in sanitized output: \(target)"
                )
            }
        }
        XCTAssertTrue(exportedText.contains("WebSocketRxException"))
    }
}

private final class MutableDomainBiometricContext: BiometricContextProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var domainDigestHex: String?
    let isAvailable: Bool
    private(set) var evaluateCallCount: Int = 0

    init(domainDigestHex: String?, isAvailable: Bool = true) {
        self.domainDigestHex = domainDigestHex
        self.isAvailable = isAvailable
    }

    func probeAvailability() -> BiometricAvailabilitySnapshot {
        lock.lock()
        let currentDigest = domainDigestHex
        lock.unlock()
        return BiometricAvailabilitySnapshot(
            isAvailable: isAvailable,
            kind: isAvailable ? .faceID : .none,
            unavailabilityReason: isAvailable ? nil : .biometryUnavailable,
            domainStateDigestHex: currentDigest
        )
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        lock.lock()
        evaluateCallCount += 1
        lock.unlock()
        return isAvailable ? .success : .failure(.biometryUnavailable)
    }
}
