import XCTest
import ClawBridgeProtocol
@testable import ClawBridgeSecurity

final class IdempotencyAndSanitizedLoggerTests: XCTestCase {

    // MARK: - 1. 500-Entry Bounded Idempotency Ring Buffer & Corrupt Disk Recovery

    func testBoundedIdempotencyStoreEnforces500RingAndSurvivesColdRestart() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeRingTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("resolved_approval_ids.json")
        let store1 = BoundedIdempotencyStore(fileURL: fileURL, maxEntries: 500)

        for i in 1...520 {
            XCTAssertTrue(store1.insert("appr-\(i)"))
        }
        // Duplicate insert returns false
        XCTAssertFalse(store1.insert("appr-520"))
        XCTAssertEqual(store1.count, 500)
        XCTAssertFalse(store1.contains("appr-1"))
        XCTAssertFalse(store1.contains("appr-20"))
        XCTAssertTrue(store1.contains("appr-21"))
        XCTAssertTrue(store1.contains("appr-520"))

        // Cold restart from disk preserves exact 500-item ring
        let store2 = BoundedIdempotencyStore(fileURL: fileURL, maxEntries: 500)
        XCTAssertEqual(store2.count, 500)
        XCTAssertFalse(store2.contains("appr-20"))
        XCTAssertTrue(store2.contains("appr-21"))
        XCTAssertTrue(store2.contains("appr-520"))

        // Corrupt JSON on disk never crashes and recovers cleanly
        try Data("{corrupted_json".utf8).write(to: fileURL, options: [.atomic])
        let store3 = BoundedIdempotencyStore(fileURL: fileURL, maxEntries: 500)
        XCTAssertEqual(store3.count, 0)
        XCTAssertTrue(store3.insert("appr-recovered"))
        XCTAssertTrue(store3.contains("appr-recovered"))
    }

    // MARK: - 2. Dual-Frame Deduplication & Reconnect Reconciliation Without Replay

    @MainActor
    func testCompanionEventNotifyAndApprovalPendingDeduplicateAndNeverResurrectResolved() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeDedup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinManager = PinSecurityManager(vault: vault)
        let bioService = BiometricAuthService(pinManager: pinManager)
        let resolved = BoundedIdempotencyStore.resolvedApprovalsStore(in: tempDir, maxEntries: 500)
        let seenNotify = BoundedIdempotencyStore.seenNotificationsStore(in: tempDir, maxEntries: 500)
        let logger = SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true))

        var sentCount = 0
        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: resolved,
            seenNotifyStore: seenNotify,
            logger: logger,
            sendApprovalRespond: { _ in
                sentCount += 1
                return true
            }
        )

        // Bridge sends `event.notify(approval.pending)` immediately followed by standalone `approval.pending`
        coordinator.ingestEventNotify(
            EventNotifyPayload(
                notifyId: "notif-100",
                seq: 1,
                category: "approval.pending",
                title: "待确认",
                body: "git status",
                sessionId: "sess-a",
                source: "codex",
                project: "Demo",
                riskLevel: .low,
                approvalId: "codex-a1b2c3d4",
                commandPreview: "git status",
                ts: 1_700_000_100_000
            )
        )
        coordinator.ingestSingleApproval(
            PendingApproval(
                approvalId: "codex-a1b2c3d4",
                sessionId: "sess-a",
                source: "codex",
                project: "Demo",
                title: "待确认",
                commandPreview: "git status",
                riskLevel: .low,
                ts: 1_700_000_100_000
            )
        )
        XCTAssertEqual(coordinator.pendingApprovals.count, 1)

        // User approves low-risk item, then network drops BEFORE `approval.ack` arrives;
        // on reconnect, `approval.list` arrives empty -> reconciled into `resolvedStore` with ZERO replay!
        coordinator.requestApprove("codex-a1b2c3d4")
        XCTAssertEqual(sentCount, 1)
        coordinator.ingestApprovalList([])
        XCTAssertTrue(resolved.contains("codex-a1b2c3d4"))
        XCTAssertEqual(sentCount, 1, "Must NEVER replay approval.respond on reconnect")

        // Subsequent LAN offlineNotifyQueue flush re-delivers the same old `event.notify` -> zombie card MUST NOT resurrect!
        coordinator.ingestEventNotify(
            EventNotifyPayload(
                notifyId: "notif-100",
                seq: 1,
                category: "approval.pending",
                title: "待确认",
                body: "git status",
                sessionId: "sess-a",
                source: "codex",
                project: "Demo",
                riskLevel: .low,
                approvalId: "codex-a1b2c3d4",
                commandPreview: "git status",
                ts: 1_700_000_100_000
            )
        )
        XCTAssertTrue(coordinator.pendingApprovals.isEmpty)
    }

    // MARK: - 3. SanitizedLocalLogger Mandatory Token & Secret Redaction

    func testSanitizedLoggerScrubsAll64HexTokensCredentialsAndVaultSecrets() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeLogTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let wanToken = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
        let lanToken = "f0e1d2c3b4a5968778695a4b3c2d1e0ff0e1d2c3b4a5968778695a4b3c2d1e0f"
        let pinHash = "8ea092a8015b7f4e96d99819caed8bb5ddcd0f636cf2d11aff9a5a3c51cc2ff8"
        let pinSalt = "00112233445566778899aabbccddeeff"

        try vault.saveWanPairing(deviceToken: wanToken, pairedBridgeId: "bridge-prod-99")
        try vault.saveLanToken(lanToken)
        try vault.savePinRecord(hashHex: pinHash, saltHex: pinSalt)

        let logger = SanitizedLocalLogger(
            logDirectoryURL: tempDir,
            retentionDays: 7,
            maxMemoryLines: 50,
            secretProvider: { vault.activeRedactionSecrets() }
        )

        logger.info(
            "Handshake",
            #"Sent hello {"deviceToken":"\#(wanToken)","lanToken":"\#(lanToken)","pinHash":"\#(pinHash)","pin":"246810"} raw=\#(wanToken) salt=\#(pinSalt) Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secret --csrf_token=my_csrf_99"#,
            meta: [
                "deviceToken": wanToken,
                "bridgeId": "bridge-prod-99"
            ]
        )

        let exported = logger.exportSanitizedLogText(headerMeta: [
            "appVersion": "2.3.2",
            "leakedHeaderToken": lanToken
        ])

        XCTAssertFalse(exported.contains(wanToken))
        XCTAssertFalse(exported.contains(lanToken))
        XCTAssertFalse(exported.contains(pinHash))
        XCTAssertFalse(exported.contains(pinSalt))
        XCTAssertFalse(exported.contains("246810"))
        XCTAssertFalse(exported.contains("eyJhbGciOiJIUzI1NiJ9.secret"))
        XCTAssertFalse(exported.contains("my_csrf_99"))
        XCTAssertTrue(exported.contains("bridge-prod-99"))
        XCTAssertTrue(exported.contains("[REDACTED]"))

        let exportedURL = try logger.exportToTemporaryFile(fileName: "test-diag.log")
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        let fileText = try String(contentsOf: exportedURL, encoding: .utf8)
        XCTAssertFalse(fileText.contains(wanToken))
        XCTAssertFalse(fileText.contains(lanToken))
        XCTAssertFalse(fileText.contains(pinHash))
    }
}
