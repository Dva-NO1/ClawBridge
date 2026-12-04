import XCTest
import ClawBridgeProtocol
@testable import ClawBridgeSecurity

final class BiometricAndApprovalGateTests: XCTestCase {

    // MARK: - 1. Highest Security Iron Law: Face ID Strictly Forbidden Without PIN Baseline

    func testBiometricServiceHardBlocksWhenNoPinConfiguredEvenIfHardwareSucceeds() async throws {
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        let suiteName = "com.clawbridge.test.bio.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockContext = MockBiometricContext(
            availability: BiometricAvailabilitySnapshot(isAvailable: true, kind: .faceID),
            nextResult: .success
        )

        let bioService = BiometricAuthService(
            pinManager: pinManager,
            userDefaults: defaults,
            contextFactory: { mockContext }
        )

        XCTAssertFalse(pinManager.hasPin)
        XCTAssertFalse(bioService.isBiometricUnlockEnabled)
        XCTAssertFalse(bioService.setBiometricUnlockEnabled(true))
        XCTAssertFalse(bioService.canUseBiometricsNow)
        XCTAssertFalse(bioService.canEvaluate)

        let outcome = await bioService.authenticateForApproval()
        XCTAssertEqual(outcome, .requiresPinSetupFirst)
        XCTAssertEqual(mockContext.evaluateCallCount, 0, "LAContext must NOT even be invoked when hasPin == false")
    }

    func testBiometricPostAwaitSecondAssertionBlocksConcurrentPinClear() async throws {
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        _ = try pinManager.setupInitialPin("123456")

        let suiteName = "com.clawbridge.test.bio2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clearingContext = ClearingPinDuringBiometricsContext(vault: vault)
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            userDefaults: defaults,
            contextFactory: { clearingContext }
        )

        let outcome = await bioService.authenticateForSecurityGate(reason: "Test concurrent clear")
        XCTAssertEqual(outcome, .requiresPinSetupFirst)
    }

    // MARK: - 2. High-Risk Approval State Machine: Setup PIN -> Biometric Fallback -> PIN Verify -> Bridge `pin_required`

    @MainActor
    func testHighRiskApprovalRequiresPinSetupFirstAndHidesBiometrics() async throws {
        let harness = makeCoordinatorHarness(mockBioResult: .success)
        defer { harness.cleanup() }

        let highItem = PendingApproval(
            approvalId: "appr-high-01",
            sessionId: "sess-1",
            source: "codex",
            project: "Demo",
            title: "高风险删除",
            commandPreview: "rm -rf ./dist",
            riskLevel: .high,
            ts: 1_700_000_000_000
        )
        harness.coordinator.ingestSingleApproval(highItem)
        XCTAssertEqual(harness.coordinator.pendingApprovals.count, 1)

        harness.coordinator.requestApprove("appr-high-01")
        let prompt = try XCTUnwrap(harness.coordinator.activePrompt)
        XCTAssertEqual(prompt.step, .setupPinRequired)
        XCTAssertFalse(prompt.showsBiometricButton)
        XCTAssertTrue(prompt.isSettingNewPin)
        XCTAssertTrue(harness.dispatchedCommands.isEmpty)

        // Setting a valid 4-6 digit PIN immediately satisfies the gate and dispatches `pinVerified: true`
        harness.coordinator.submitPinInActivePrompt("2580")
        XCTAssertNil(harness.coordinator.activePrompt)
        XCTAssertTrue(harness.pinManager.hasPin)
        XCTAssertEqual(harness.dispatchedCommands.count, 1)
        XCTAssertEqual(
            harness.dispatchedCommands.first,
            ApprovalRespondPayload(
                approvalId: "appr-high-01",
                sessionId: "sess-1",
                decision: .approve,
                pinVerified: true
            )
        )
    }

    @MainActor
    func testBiometricCancelSeamlesslyFallsBackToPinPadInSamePrompt() async throws {
        let harness = makeCoordinatorHarness(mockBioResult: .failure(.cancelledOrUserChosePin))
        defer { harness.cleanup() }
        _ = try harness.pinManager.setupInitialPin("4321")

        let highItem = PendingApproval(
            approvalId: "appr-high-02",
            sessionId: "sess-2",
            source: "antigravity",
            project: "App",
            title: "执行安装脚本",
            commandPreview: "powershell -File install.ps1",
            riskLevel: .high,
            ts: 1_700_000_005_000
        )
        harness.coordinator.ingestSingleApproval(highItem)
        harness.coordinator.requestApprove("appr-high-02")

        let initialPrompt = try XCTUnwrap(harness.coordinator.activePrompt)
        XCTAssertEqual(initialPrompt.step, .awaitingBiometricOrPin(biometricKind: .faceID))
        XCTAssertTrue(initialPrompt.showsBiometricButton)

        // User cancels Face ID -> sheet stays open and transitions seamlessly to `.awaitingPinEntry`
        await harness.coordinator.triggerBiometricInActivePrompt()
        let fallbackPrompt = try XCTUnwrap(harness.coordinator.activePrompt)
        XCTAssertEqual(fallbackPrompt.promptId, initialPrompt.promptId)
        XCTAssertEqual(fallbackPrompt.step, .awaitingPinEntry(fallbackReason: .cancelledOrUserChosePin))
        XCTAssertFalse(fallbackPrompt.showsBiometricButton)
        XCTAssertTrue(fallbackPrompt.showsPinPad)
        XCTAssertTrue(harness.dispatchedCommands.isEmpty)

        // Entering PIN completes approval
        harness.coordinator.submitPinInActivePrompt("4321")
        XCTAssertNil(harness.coordinator.activePrompt)
        XCTAssertEqual(harness.dispatchedCommands.count, 1)
        XCTAssertTrue(harness.dispatchedCommands[0].pinVerified)
    }

    @MainActor
    func testBridgePinRequiredAckDoesNotMarkResolvedAndAutoReopensPinGate() throws {
        let harness = makeCoordinatorHarness(mockBioResult: .failure(.biometryUnavailable), bioAvailable: false)
        defer { harness.cleanup() }
        _ = try harness.pinManager.setupInitialPin("654321")

        // Simulate Bridge rejecting an item with `code == "pin_required"`
        harness.coordinator.handleApprovalAck(
            ApprovalAckPayload(
                ok: false,
                approvalId: "appr-bridge-pin-req",
                sessionId: "sess-9",
                decision: "approve",
                code: "pin_required",
                message: "高风险操作必须在 App 内完成 PIN 校验后方可批准"
            )
        )

        XCTAssertFalse(harness.resolvedStore.contains("appr-bridge-pin-req"))
        XCTAssertEqual(harness.coordinator.pendingApprovals.first?.approvalId, "appr-bridge-pin-req")
        XCTAssertEqual(harness.coordinator.pendingApprovals.first?.riskLevel, .high)

        let prompt = try XCTUnwrap(harness.coordinator.activePrompt)
        XCTAssertTrue(prompt.forcedByBridgePinRequired)
        XCTAssertEqual(prompt.step, .awaitingPinEntry(fallbackReason: nil))

        // User enters PIN -> sends `pinVerified: true` -> Bridge acks `ok: true` -> committed to `resolvedStore`
        harness.coordinator.submitPinInActivePrompt("654321")
        XCTAssertEqual(harness.dispatchedCommands.last?.pinVerified, true)

        harness.coordinator.handleApprovalAck(
            ApprovalAckPayload(ok: true, approvalId: "appr-bridge-pin-req", sessionId: "sess-9", decision: "approve")
        )
        XCTAssertTrue(harness.resolvedStore.contains("appr-bridge-pin-req"))
        XCTAssertTrue(harness.coordinator.pendingApprovals.isEmpty)
    }

    // MARK: - 3. Reject Secondary Confirmation & Pre-Send Optional PIN Gate

    @MainActor
    func testRejectRequiresSecondaryConfirmationWithoutPinAndPinGateWithPin() throws {
        let harness = makeCoordinatorHarness(mockBioResult: .failure(.biometryUnavailable), bioAvailable: false)
        defer { harness.cleanup() }

        let item1 = PendingApproval(
            approvalId: "appr-rej-no-pin",
            sessionId: "sess-1",
            source: "dsh",
            project: "Backend",
            title: "危险命令",
            commandPreview: "rm -rf /tmp/test",
            riskLevel: .high,
            ts: 1_700_000_010_000
        )
        harness.coordinator.ingestSingleApproval(item1)
        harness.coordinator.requestReject("appr-rej-no-pin")

        // Without PIN set: opens `.confirmRejectSecondary` so user can safely reject without accidental single tap
        XCTAssertEqual(harness.coordinator.activePrompt?.step, .confirmRejectSecondary)
        XCTAssertTrue(harness.dispatchedCommands.isEmpty)

        harness.coordinator.confirmSecondaryRejectWithoutPin()
        XCTAssertEqual(harness.dispatchedCommands.count, 1)
        XCTAssertEqual(harness.dispatchedCommands[0].decision, .reject)
        XCTAssertEqual(harness.dispatchedCommands[0].pinVerified, false)

        // Now configure PIN: rejecting a second item requires PIN verification (`pinVerified: true`)
        _ = try harness.pinManager.setupInitialPin("1122")
        let item2 = PendingApproval(
            approvalId: "appr-rej-with-pin",
            sessionId: "sess-1",
            source: "dsh",
            project: "Backend",
            title: "待批脚本",
            commandPreview: "npm install left-pad",
            riskLevel: .high,
            ts: 1_700_000_020_000
        )
        harness.coordinator.ingestSingleApproval(item2)
        harness.coordinator.requestReject("appr-rej-with-pin")
        XCTAssertEqual(harness.coordinator.activePrompt?.step, .awaitingPinEntry(fallbackReason: nil))

        harness.coordinator.submitPinInActivePrompt("1122")
        XCTAssertEqual(harness.dispatchedCommands.count, 2)
        XCTAssertEqual(harness.dispatchedCommands[1].decision, .reject)
        XCTAssertEqual(harness.dispatchedCommands[1].pinVerified, true)
    }

    @MainActor
    func testPreSendGateAndBackgroundLowRiskQuickApproveIsolation() throws {
        let harness = makeCoordinatorHarness(mockBioResult: .failure(.biometryUnavailable), bioAvailable: false)
        defer { harness.cleanup() }
        _ = try harness.pinManager.setupInitialPin("7788")

        var authorizedCount = 0
        harness.coordinator.gateOutgoingSend(requirePinForSend: false, summary: "继续") {
            authorizedCount += 1
        }
        XCTAssertEqual(authorizedCount, 1)
        XCTAssertNil(harness.coordinator.activePrompt)

        harness.coordinator.gateOutgoingSend(requirePinForSend: true, summary: "部署生产") {
            authorizedCount += 1
        }
        XCTAssertEqual(authorizedCount, 1)
        XCTAssertNotNil(harness.coordinator.activePrompt)

        harness.coordinator.submitPinInActivePrompt("7788")
        XCTAssertEqual(authorizedCount, 2)

        // Background quick-approve MUST block high-risk items and allow low-risk items once
        harness.coordinator.ingestApprovalList([
            PendingApproval(
                approvalId: "bg-high",
                sessionId: "s1",
                commandPreview: "sudo rm -rf /var/tmp/x",
                riskLevel: .high,
                ts: 100
            ),
            PendingApproval(
                approvalId: "bg-low",
                sessionId: "s1",
                commandPreview: "git status",
                riskLevel: .low,
                ts: 101
            )
        ])

        XCTAssertFalse(
            harness.coordinator.executeLowRiskQuickApproveFromBackground(approvalId: "bg-high", sessionId: "s1")
        )
        XCTAssertTrue(
            harness.coordinator.executeLowRiskQuickApproveFromBackground(approvalId: "bg-low", sessionId: "s1")
        )
        // Duplicate background tap while in-flight is blocked idempotently
        XCTAssertFalse(
            harness.coordinator.executeLowRiskQuickApproveFromBackground(approvalId: "bg-low", sessionId: "s1")
        )
    }

    // MARK: - Helpers

    @MainActor
    private func makeCoordinatorHarness(
        mockBioResult: BiometricEvaluationResult,
        bioAvailable: Bool = true
    ) -> CoordinatorHarness {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeSecTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let suiteName = "com.clawbridge.test.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        let mockBio = MockBiometricContext(
            availability: BiometricAvailabilitySnapshot(
                isAvailable: bioAvailable,
                kind: bioAvailable ? .faceID : .none,
                unavailabilityReason: bioAvailable ? nil : .biometryUnavailable
            ),
            nextResult: mockBioResult
        )
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            userDefaults: defaults,
            contextFactory: { mockBio }
        )
        let resolvedStore = BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir, maxEntries: 500)
        let seenStore = BoundedIdempotencyStore.seenNotificationsStore(in: tempDir, maxEntries: 500)
        let logger = SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true))

        let harness = CoordinatorHarness(
            tempDir: tempDir,
            suiteName: suiteName,
            defaults: defaults,
            pinManager: pinManager,
            resolvedStore: resolvedStore
        )

        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: resolvedStore,
            seenNotifyStore: seenStore,
            logger: logger,
            sendApprovalRespond: { cmd in
                harness.dispatchedCommands.append(cmd)
                return true
            }
        )
        harness.coordinator = coordinator
        return harness
    }
}

@MainActor
private final class CoordinatorHarness {
    let tempDir: URL
    let suiteName: String
    let defaults: UserDefaults
    let pinManager: PinSecurityManager
    let resolvedStore: BoundedIdempotencyStore
    var coordinator: ApprovalSecurityCoordinator!
    var dispatchedCommands: [ApprovalRespondPayload] = []

    init(
        tempDir: URL,
        suiteName: String,
        defaults: UserDefaults,
        pinManager: PinSecurityManager,
        resolvedStore: BoundedIdempotencyStore
    ) {
        self.tempDir = tempDir
        self.suiteName = suiteName
        self.defaults = defaults
        self.pinManager = pinManager
        self.resolvedStore = resolvedStore
    }

    nonisolated func cleanup() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }
}

private final class MockBiometricContext: BiometricContextProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let availability: BiometricAvailabilitySnapshot
    private let nextResult: BiometricEvaluationResult
    private(set) var evaluateCallCount: Int = 0

    init(availability: BiometricAvailabilitySnapshot, nextResult: BiometricEvaluationResult) {
        self.availability = availability
        self.nextResult = nextResult
    }

    func probeAvailability() -> BiometricAvailabilitySnapshot {
        availability
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        lock.lock()
        evaluateCallCount += 1
        lock.unlock()
        return nextResult
    }
}

private final class ClearingPinDuringBiometricsContext: BiometricContextProtocol, @unchecked Sendable {
    private let vault: KeychainVault

    init(vault: KeychainVault) {
        self.vault = vault
    }

    func probeAvailability() -> BiometricAvailabilitySnapshot {
        BiometricAvailabilitySnapshot(isAvailable: true, kind: .faceID)
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        try? vault.clearPinRecord()
        return .success
    }
}
