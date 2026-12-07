import XCTest
import Foundation
@testable import ClawBridgePlatform
import ClawBridgeProtocol

// MARK: - Test Doubles

private final class MockBackgroundExecutionGranter: SystemBackgroundExecutionGranting, @unchecked Sendable {
    private let lock = NSLock()
    private var nextId = 100
    private(set) var begunTasks: [Int] = []
    private(set) var endedTasks: [Int] = []
    private var expirationHandlers: [Int: @Sendable () -> Void] = [:]

    func beginTask(name: String, expirationHandler: @escaping @Sendable () -> Void) -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextId += 1
        begunTasks.append(nextId)
        expirationHandlers[nextId] = expirationHandler
        return nextId
    }

    func endTask(identifier: Int) {
        lock.lock()
        endedTasks.append(identifier)
        lock.unlock()
    }

    func triggerExpiration(for identifier: Int) {
        let handler: (@Sendable () -> Void)? = {
            lock.lock()
            defer { lock.unlock() }
            return expirationHandlers[identifier]
        }()
        handler?()
    }
}

private actor MockNotificationPoster: LocalNotificationPosting {
    private(set) var posted: [PreparedLocalNotification] = []
    private(set) var removedIds: [String] = []

    func post(_ notification: PreparedLocalNotification) async throws {
        posted.append(notification)
    }

    func removeDeliveredNotification(identifier: String) async {
        removedIds.append(identifier)
    }
}

private actor MockLowRiskResponder: LowRiskApprovalBackgroundResponding {
    var nextResult: LowRiskBackgroundApproveResult = .approved
    var simulatedDelayNanoseconds: UInt64 = 0
    private(set) var calls: [(approvalId: String, sessionId: String)] = []

    func setNextResult(_ result: LowRiskBackgroundApproveResult, delayNanoseconds: UInt64 = 0) {
        nextResult = result
        simulatedDelayNanoseconds = delayNanoseconds
    }

    func sendLowRiskApproval(approvalId: String, sessionId: String) async -> LowRiskBackgroundApproveResult {
        calls.append((approvalId, sessionId))
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled {
                return .transportFailed(reason: "cancelled")
            }
        }
        return nextResult
    }
}

private final class MockBackgroundSyncPerformer: BackgroundSyncPerforming, @unchecked Sendable {
    var pullSummary = BackgroundPullSummary()
    private(set) var flushCallCount = 0
    private(set) var pullCallCount = 0
    private(set) var foregroundResumeCount = 0

    func flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: TimeInterval) async -> Bool {
        flushCallCount += 1
        return true
    }

    func performTransientOfflineQueuePull(maxEvents: Int, timeoutSeconds: TimeInterval) async throws -> BackgroundPullSummary {
        pullCallCount += 1
        return pullSummary
    }

    func performForegroundInstantResume() async {
        foregroundResumeCount += 1
    }
}

private final class MockAppIntentsBridge: AppIntentsRuntimeBridging, @unchecked Sendable {
    var freshQuota: QuotaDataPayload?
    var freshApprovals: [PendingApproval]?
    var quickCommandResult: Result<String, Error> = .success("快捷指令已送达")
    private(set) var sentQuickCommands: [(sessionId: String, source: String, key: QuickCommandKey, modelId: String?)] = []
    private(set) var routedDeepLinks: [DeepLinkRoute] = []

    func fetchFreshQuotaIfPossible(timeoutSeconds: TimeInterval) async -> QuotaDataPayload? {
        freshQuota
    }

    func fetchFreshApprovalsIfPossible(timeoutSeconds: TimeInterval) async -> [PendingApproval]? {
        freshApprovals
    }

    func sendQuickCommandFromShortcut(
        sessionId: String,
        source: String,
        commandKey: QuickCommandKey,
        modelId: String?
    ) async -> Result<String, Error> {
        sentQuickCommands.append((sessionId, source, commandKey, modelId))
        return quickCommandResult
    }

    func routeDeepLinkToForegroundApp(_ route: DeepLinkRoute) async {
        routedDeepLinks.append(route)
    }
}

// MARK: - ClawBridgePlatform Unit Test Suite

final class ClawBridgePlatformTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var container: AppGroupSharedContainer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgePlatformTests_\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.group.clawbridge.\(UUID().uuidString.lowercased())"
        container = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: A1 — Background Tasks, Auto-Recovery Write Ban & 500-Item Idempotency

    func testAutoRecoveryFrameWhitelistRejectsAllNonIdempotentWrites() {
        XCTAssertTrue(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.ping))
        XCTAssertTrue(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.quotaGet))
        XCTAssertTrue(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.sessionListGet))
        XCTAssertTrue(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.approvalListGet))
        XCTAssertTrue(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.sessionOpen))

        // Strictly forbidden non-idempotent write frames (Alignment Spec v1.1 §3.4 #7)
        XCTAssertFalse(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.approvalRespond))
        XCTAssertFalse(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.chatSend))
        XCTAssertFalse(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.quickCommand))
        XCTAssertFalse(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.projectCreate))
        XCTAssertFalse(BGTaskCoordinator.isFrameAllowedOnAutoRecovery(.uploadComplete))
    }

    func testIdempotencyRingBufferCapsAt500AndPersistsAcrossProcessReload() async {
        for idx in 1...520 {
            let inserted = await container.seenNotifyIds.insertIfAbsent("notify-\(idx)")
            XCTAssertTrue(inserted)
        }

        // Duplicate insertion must return false
        let duplicate = await container.seenNotifyIds.insertIfAbsent("notify-520")
        XCTAssertFalse(duplicate)

        let items = await container.seenNotifyIds.allItems()
        XCTAssertEqual(items.count, 500)
        XCTAssertFalse(items.contains("notify-1"))
        XCTAssertFalse(items.contains("notify-20"))
        XCTAssertTrue(items.contains("notify-21"))
        XCTAssertTrue(items.contains("notify-520"))

        // Simulate new process / App Extension reloading the same App Group directory
        let reloadedContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let alreadySeen = await reloadedContainer.seenNotifyIds.contains("notify-500")
        XCTAssertTrue(alreadySeen)
    }

    func testBackgroundPullFlushes200OfflineEventsInStrictFifoOrderAndEndsDrainOnce() async {
        let poster = MockNotificationPoster()
        let granter = MockBackgroundExecutionGranter()
        let syncMock = MockBackgroundSyncPerformer()

        let notifCoord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            executionGranter: granter,
            enableBurstSpacingDelay: false
        )
        let bgCoord = BGTaskCoordinator(
            sharedContainer: container,
            notificationCoordinator: notifCoord,
            syncPerformer: syncMock,
            executionGranter: granter
        )

        let drainedOk = await bgCoord.handleSceneDidEnterBackground()
        XCTAssertTrue(drainedOk)
        XCTAssertEqual(syncMock.flushCallCount, 1)
        XCTAssertEqual(granter.begunTasks.count, 1)
        XCTAssertEqual(granter.endedTasks, granter.begunTasks, "endBackgroundTask must be called once")
        XCTAssertEqual(bgCoord.scheduledRefreshCount, 1)
        XCTAssertEqual(bgCoord.scheduledProcessingCount, 1)

        // Simulate 200 buffered FIFO offline notifications + 2 duplicates
        var events: [EventNotifyPayload] = []
        for seq in 1...200 {
            events.append(
                EventNotifyPayload(
                    notifyId: "offline-\(seq)",
                    seq: seq,
                    category: NotifyCategory.taskError.rawValue,
                    title: "告警 #\(seq)",
                    body: "详情 \(seq)",
                    sessionId: "sess-\(seq)",
                    source: "codex",
                    project: "Proj",
                    ts: Int64(1_700_000_000_000 + seq)
                )
            )
        }
        events.append(events[0])
        events.append(events[199])

        syncMock.pullSummary = BackgroundPullSummary(flushedNotifyEvents: events)
        let pullOk = await bgCoord.executeBackgroundPullCycle(isProcessingTask: true)
        XCTAssertTrue(pullOk)

        let delivered = await poster.posted
        XCTAssertEqual(delivered.count, 200)
        XCTAssertEqual(delivered.first?.notifyId, "offline-1")
        XCTAssertEqual(delivered.last?.notifyId, "offline-200")
    }

    func testTaskDone15sCooldownAndCrossMidnightDndWindow() async {
        var prefs = PlatformNotificationPreferences()
        prefs.dndEnabled = true
        prefs.dndStart = "23:30"
        prefs.dndEnd = "07:00"
        container.saveNotificationPreferences(prefs)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let lateNight = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 23, minute: 45))!
        let earlyMorning = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 6, minute: 30))!
        let afternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 14, minute: 0))!

        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: lateNight, calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: earlyMorning, calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: afternoon, calendar: cal))

        let clockBox = LockedClock(initialMs: 1_000_000)
        let poster = MockNotificationPoster()
        let coord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            enableBurstSpacingDelay: false,
            clockNowMs: { clockBox.now() },
            dateProvider: { lateNight },
            calendar: cal
        )

        let firstDone = EventNotifyPayload(
            notifyId: "done-1",
            category: "task.done",
            title: "完成",
            body: "完成 1",
            sessionId: "sess-a",
            source: "antigravity",
            project: "Demo",
            ts: 1_000_000
        )
        let secondWithin15s = EventNotifyPayload(
            notifyId: "done-2",
            category: "task.done",
            title: "完成",
            body: "完成 2",
            sessionId: "sess-a",
            source: "antigravity",
            project: "Demo",
            ts: 1_005_000
        )
        let thirdAfter15s = EventNotifyPayload(
            notifyId: "done-3",
            category: "task.done",
            title: "完成",
            body: "完成 3",
            sessionId: "sess-a",
            source: "antigravity",
            project: "Demo",
            ts: 1_016_000
        )

        let ok1 = await coord.processIncomingEventNotify(firstDone)
        clockBox.advance(by: 5_000)
        let ok2 = await coord.processIncomingEventNotify(secondWithin15s)
        clockBox.advance(by: 11_000)
        let ok3 = await coord.processIncomingEventNotify(thirdAfter15s)

        XCTAssertTrue(ok1)
        XCTAssertFalse(ok2, "Second task.done for same session within 15s must be suppressed")
        XCTAssertTrue(ok3, "task.done after 15s cooldown must be delivered")

        let posted = await poster.posted
        XCTAssertEqual(posted.count, 2)
        XCTAssertTrue(posted[0].isSilentForDnd)
    }

    // MARK: A2 — High-Risk vs Low-Risk Notification Separation & Zero PIN Bypass

    func testHighRiskAndMissingRiskNotificationsNeverExecuteInBackground() async {
        let poster = MockNotificationPoster()
        let responder = MockLowRiskResponder()
        let coord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            lowRiskResponder: responder,
            enableBurstSpacingDelay: false
        )

        // 1. Missing riskLevel -> must Fail-Closed to CLAWBRIDGE_APPROVAL_HIGH
        let missingRiskEvent = EventNotifyPayload(
            notifyId: "appr-notif-missing",
            category: "approval.pending",
            title: "待审批",
            body: "rm -rf ./dist",
            sessionId: "s-1",
            source: "antigravity",
            project: "App",
            riskLevel: nil,
            approvalId: "appr-1",
            commandPreview: "rm -rf ./dist",
            ts: 100
        )
        _ = await coord.processIncomingEventNotify(missingRiskEvent)
        let posted = await poster.posted
        XCTAssertEqual(posted.first?.categoryIdentifier, ClawBridgeNotificationIdentifiers.categoryApprovalHigh)
        XCTAssertEqual(posted.first?.effectiveRiskLevel, .high)

        // 2. Tapping APPROVE_HIGH -> routes to Main App PIN gate, 0 background responder calls
        let highOutcome = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-notif-1",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveHigh,
            userInfo: [
                "approvalId": "appr-1",
                "sessionId": "s-1",
                "source": "antigravity",
                "riskLevel": "high",
            ]
        )
        XCTAssertEqual(
            highOutcome,
            .openDeepLink(
                .approvalPrompt(
                    approvalId: "appr-1",
                    sessionId: "s-1",
                    source: "antigravity",
                    riskLevel: .high,
                    requestedAction: .approveWithPin
                )
            )
        )

        // 3. Even if `APPROVE_LOW` action is spoofed on a high-risk userInfo, it MUST escalate to Main App PIN gate!
        let spoofedOutcome = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-notif-2",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-2",
                "sessionId": "s-1",
                "source": "codex",
                "riskLevel": "high",
            ]
        )
        XCTAssertEqual(
            spoofedOutcome,
            .openDeepLink(
                .approvalPrompt(
                    approvalId: "appr-2",
                    sessionId: "s-1",
                    source: "codex",
                    riskLevel: .high,
                    requestedAction: .approveWithPin
                )
            )
        )
        let responderCalls = await responder.calls
        XCTAssertTrue(responderCalls.isEmpty, "Background responder must NEVER be called for high-risk approvals")
    }

    func testLowRiskBackgroundApproveIdempotencyAndBridgePinRequiredEscalation() async {
        let poster = MockNotificationPoster()
        let responder = MockLowRiskResponder()
        let coord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            lowRiskResponder: responder,
            enableBurstSpacingDelay: false
        )

        let outcome1 = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-low-1",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-low-1",
                "sessionId": "s-low",
                "source": "antigravity",
                "riskLevel": "low",
            ]
        )
        XCTAssertEqual(outcome1, .handledLowRiskApproveInBackground(approvalId: "appr-low-1"))
        let callsAfterFirst = await responder.calls
        XCTAssertEqual(callsAfterFirst.count, 1)

        // Duplicate tap on already-resolved approval must NOT send a second packet
        let outcomeDuplicate = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-low-1",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-low-1",
                "sessionId": "s-low",
                "source": "antigravity",
                "riskLevel": "low",
            ]
        )
        XCTAssertEqual(outcomeDuplicate, .handledLowRiskApproveInBackground(approvalId: "appr-low-1"))
        let callsAfterDup = await responder.calls
        XCTAssertEqual(callsAfterDup.count, 1)

        // Bridge returning `pin_required` must escalate to Main App without marking resolved
        await responder.setNextResult(.bridgeRequiresPinEscalation)
        let escalated = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-low-2",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-escalate",
                "sessionId": "s-low",
                "source": "dsh",
                "riskLevel": "low",
            ]
        )
        XCTAssertEqual(
            escalated,
            .openDeepLink(
                .approvalPrompt(
                    approvalId: "appr-escalate",
                    sessionId: "s-low",
                    source: "dsh",
                    riskLevel: .high,
                    requestedAction: .approveWithPin
                )
            )
        )
        let wasResolved = await container.resolvedApprovalIds.contains("appr-escalate")
        XCTAssertFalse(wasResolved)
    }

    // MARK: A3 & A4 — Share Staging, 256 KB Chunking & Explicit `.apk` Install Block

    func testShareStagingAnd256KBChunkStreaming() async throws {
        let sampleURL = tempDir.appendingPathComponent("design_spec.pdf")
        let rawData = Data(repeating: 0x42, count: 600 * 1024) // 600 KB -> 3 chunks (256 + 256 + 88)
        try rawData.write(to: sampleURL)

        let staged = try await container.stagingQueue.stageFileFromURL(
            batchId: "batch-01",
            preferredFileName: "design_spec.pdf",
            explicitMimeType: "application/pdf",
            sourceURL: sampleURL
        )
        XCTAssertEqual(staged.sizeBytes, Int64(rawData.count))
        XCTAssertFalse(staged.isImage)

        let batch = StagedShareBatch(
            batchId: "batch-01",
            targetSessionId: "sess-99",
            targetSource: "codex",
            deliverToChat: true,
            promptText: "请审阅这份 PDF",
            attachments: [staged]
        )
        try await container.stagingQueue.enqueueBatch(batch)
        let pendingCount = await container.stagingQueue.peekPendingCount()
        XCTAssertEqual(pendingCount, 1)

        let stagedURL = await container.stagingQueue.resolveStagedFileURL(for: staged)
        var receivedChunks: [UploadChunkPayload] = []
        let meta = try await SecurityScopedFileReader.streamUploadChunks(
            fileURL: stagedURL,
            uploadId: "up-1",
            sessionId: "sess-99",
            source: "codex"
        ) { chunk in
            receivedChunks.append(chunk)
        }
        XCTAssertEqual(meta.totalChunks, 3)
        XCTAssertEqual(receivedChunks.count, 3)
        XCTAssertEqual(receivedChunks[0].chunkIndex, 0)
        XCTAssertEqual(receivedChunks[2].chunkIndex, 2)

        // DeepLink round-trip
        let route = DeepLinkRoute.consumeShareQueue(batchId: "batch-01", targetSessionId: "sess-99", targetSource: "codex")
        let url = try XCTUnwrap(route.toURL())
        XCTAssertEqual(DeepLinkRoute.parse(url), route)
    }

    func testArtifactExporterExplicitlyBlocksApkAndAllowsQuickLookForStandardDocs() throws {
        let exporter = ArtifactSystemExporter(customDownloadsDirectoryURL: tempDir.appendingPathComponent("Downloads"))

        let savedApk = try exporter.saveDownloadedArtifact(
            fileName: "app-release.apk",
            mimeType: "application/vnd.android.package-archive",
            data: Data([0x50, 0x4B, 0x03, 0x04])
        )
        let apkDisposition = exporter.evaluateOpenDisposition(for: savedApk)
        if case let .blockedExecutableInstall(_, ext, msg) = apkDisposition {
            XCTAssertEqual(ext, ".apk")
            XCTAssertTrue(msg.contains("禁止"))
            XCTAssertTrue(msg.contains("AirDrop"))
        } else {
            XCTFail("Expected .apk to be explicitly blocked on iOS")
        }

        let savedPdf = try exporter.saveDownloadedArtifact(
            fileName: "report.pdf",
            mimeType: "application/pdf",
            data: Data("%PDF-1.7".utf8)
        )
        XCTAssertEqual(exporter.evaluateOpenDisposition(for: savedPdf), .quickLookPreview(fileURL: savedPdf.fileURL))
    }

    // MARK: A5 — AppIntents (`requirePinForSend` Gate) & Biometric `hasPin` Baseline

    func testAppIntentsQuotaApprovalsAndRequirePinForSendGate() async {
        let nowMs: Int64 = 2_000_000_000
        let staleQuota = QuotaDataPayload(
            available: true,
            planName: "Google AI Ultra",
            tierCode: "ULTRA",
            fetchedAt: nowMs - (20 * 60 * 1000), // 20m old -> stale
            fromCache: true,
            gemini: QuotaGroup(
                title: "Gemini",
                window5h: QuotaBucket(bucketId: "g5", window: "5h", remainingPercent: 84, usedPercent: 16, remainingFraction: 0.84)
            ),
            codexOpenAi: CodexQuota(
                available: true,
                planName: "ChatGPT Pro",
                planType: "pro",
                resetCreditsCount: 2,
                window5h: QuotaBucket(bucketId: "c5", window: "5h", remainingPercent: 91, usedPercent: 9, remainingFraction: 0.91)
            ),
            dshQuota: DshQuota(available: true, pausedBySafetyGate: true, cnyBalance: "¥128.50", bonusBalance: "¥20.00")
        )
        container.saveQuotaSnapshot(staleQuota)
        container.saveRecentSessionsSnapshot([
            SessionSummary(
                id: "sess-latest",
                source: "codex",
                title: "iOS 移植主线",
                project: "mobile-workspace",
                updatedAt: nowMs
            )
        ])
        container.savePendingApprovalsSnapshot([
            PendingApproval(
                approvalId: "a-high",
                sessionId: "sess-latest",
                source: "codex",
                project: "mobile-workspace",
                title: "执行脚本",
                commandPreview: "bash deploy.sh",
                riskLevel: .high,
                ts: nowMs
            )
        ])

        let bridge = MockAppIntentsBridge()
        let engine = AppIntentsExecutionEngine(
            sharedContainer: container,
            runtimeBridge: bridge,
            clockNowMs: { nowMs }
        )

        let quotaText = await engine.executeQueryQuota()
        XCTAssertTrue(quotaText.contains("超过 15 分钟"))
        XCTAssertTrue(quotaText.contains("91%"))
        XCTAssertTrue(quotaText.contains("¥128.50"))
        XCTAssertTrue(quotaText.contains("84%"))

        let (apprSummary, apprList) = await engine.executeListPendingApprovals()
        XCTAssertEqual(apprList.count, 1)
        XCTAssertTrue(apprSummary.contains("需进App输PIN"))

        // Enable `requirePinForSend` -> Shortcut MUST block background dispatch and route to PIN gate!
        var prefs = container.loadNotificationPreferences()
        prefs.requirePinForSend = true
        container.saveNotificationPreferences(prefs)

        let gatedResult = await engine.executeSendQuickCommand(.reportProgress)
        if case let .blockedRequiresPinInApp(route, _) = gatedResult {
            XCTAssertEqual(route, .quickCommandGate(sessionId: "sess-latest", source: "codex", commandKey: .reportProgress))
        } else {
            XCTFail("Expected SendQuickCommandIntent to enforce requirePinForSend")
        }
        XCTAssertTrue(bridge.sentQuickCommands.isEmpty)

        // Disable `requirePinForSend` -> Shortcut dispatches cleanly
        prefs.requirePinForSend = false
        container.saveNotificationPreferences(prefs)
        let sentResult = await engine.executeSendQuickCommand(.continue)
        if case .delivered = sentResult {
            XCTAssertEqual(bridge.sentQuickCommands.count, 1)
            XCTAssertEqual(bridge.sentQuickCommands.first?.key, .continue)
        } else {
            XCTFail("Expected quick command delivery when requirePinForSend is false")
        }
    }

    func testBiometricStateStrictlyRequiresPinBaselineAndCatalogCoversAllSevenItems() {
        let withoutPin = IOSPermissionDiagnostics.evaluateBiometricState(
            hasPinConfigured: false,
            biometricPreferenceEnabled: true,
            systemBiometryAvailable: true,
            biometryLabel: "Face ID",
            unavailableReason: nil
        )
        XCTAssertEqual(withoutPin, .blockedMissingPinBaseline)
        XCTAssertFalse(withoutPin.canPerformBiometricUnlock)

        let withPin = IOSPermissionDiagnostics.evaluateBiometricState(
            hasPinConfigured: true,
            biometricPreferenceEnabled: true,
            systemBiometryAvailable: true,
            biometryLabel: "Face ID",
            unavailableReason: nil
        )
        XCTAssertEqual(withPin, .readyWithPinBaseline(biometryLabel: "Face ID"))
        XCTAssertTrue(withPin.canPerformBiometricUnlock)

        let ids = PlatformRestrictionCatalog.allItems.map(\.id)
        XCTAssertEqual(ids, ["P1", "P2", "P3", "P4", "P5", "P6", "P7"])
    }

    // MARK: A6 — Round 2 Hardening: JSON Corruption Self-Healing, Cross-Process Concurrency & Minute-Exact Boundaries

    func testCorruptedAppGroupJsonFilesSelfHealCleanlyWithoutCrashing() async throws {
        let corruptedBytes = Data("{broken_json_payload_[[[".utf8)
        let targetFiles = [
            tempDir.appendingPathComponent("seen_notify_ids.json"),
            tempDir.appendingPathComponent("resolved_approval_ids.json"),
            tempDir.appendingPathComponent("quota_snapshot.json"),
            tempDir.appendingPathComponent("pending_approvals_snapshot.json"),
            tempDir.appendingPathComponent("recent_sessions_snapshot.json"),
            tempDir.appendingPathComponent("connection_status_snapshot.json"),
        ]
        for fileURL in targetFiles {
            try corruptedBytes.write(to: fileURL, options: [.atomic])
        }

        let shareDir = tempDir.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
        try corruptedBytes.write(to: shareDir.appendingPathComponent("share_queue.json"), options: [.atomic])

        let freshContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)

        // All corrupted files must degrade safely to empty/nil and unlink corrupted disk state
        XCTAssertNil(freshContainer.loadQuotaSnapshot())
        XCTAssertTrue(freshContainer.loadPendingApprovalsSnapshot().isEmpty)
        XCTAssertTrue(freshContainer.loadRecentSessionsSnapshot().isEmpty)
        XCTAssertNil(freshContainer.loadConnectionSummarySnapshot())
        let seenInitial = await freshContainer.seenNotifyIds.allItems()
        XCTAssertTrue(seenInitial.isEmpty)
        let stagedInitial = await freshContainer.stagingQueue.peekPendingBatches()
        XCTAssertTrue(stagedInitial.isEmpty)

        // Subsequent writes must heal and persist normally
        let inserted = await freshContainer.seenNotifyIds.insertIfAbsent("healed-notify-1")
        XCTAssertTrue(inserted)
        let verifyContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let persisted = await verifyContainer.seenNotifyIds.contains("healed-notify-1")
        XCTAssertTrue(persisted)
    }

    func testConcurrentNotificationExtensionAndMainAppWritesToSeenNotifyIdsNeverLoseEntries() async {
        // Simulate Main App process & NotificationServiceExtension process writing simultaneously to same App Group file
        let mainAppContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let extensionContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)

        await withTaskGroup(of: Void.self) { group in
            for idx in 1...35 {
                group.addTask {
                    _ = await mainAppContainer.seenNotifyIds.insertIfAbsent("main-\(idx)")
                    _ = await mainAppContainer.seenNotifyIds.insertIfAbsent("shared-\(idx)")
                }
                group.addTask {
                    _ = await extensionContainer.seenNotifyIds.insertIfAbsent("ext-\(idx)")
                    _ = await extensionContainer.seenNotifyIds.insertIfAbsent("shared-\(idx)")
                }
            }
        }

        let verifier = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let allPersisted = await verifier.seenNotifyIds.allItems()
        // 35 main + 35 ext + 35 shared = 105 unique IDs, zero lost updates
        XCTAssertEqual(allPersisted.count, 105)
        for idx in 1...35 {
            XCTAssertTrue(allPersisted.contains("main-\(idx)"))
            XCTAssertTrue(allPersisted.contains("ext-\(idx)"))
            XCTAssertTrue(allPersisted.contains("shared-\(idx)"))
        }
    }

    func testMultiAttachmentBatchExceeding64MBIsRejectedCleanly() async throws {
        // Each attachment is <= 64 MB individually (36 MB + 30 MB), but combined = 66 MB > 64 MB limit!
        let partA = StagedShareAttachment(
            fileName: "archive_part1.zip",
            mimeType: "application/zip",
            sizeBytes: 36 * 1024 * 1024,
            isImage: false,
            relativeFilePath: "batch-over/part1.zip"
        )
        let partB = StagedShareAttachment(
            fileName: "archive_part2.zip",
            mimeType: "application/zip",
            sizeBytes: 30 * 1024 * 1024,
            isImage: false,
            relativeFilePath: "batch-over/part2.zip"
        )
        let oversizedBatch = StagedShareBatch(
            batchId: "batch-over",
            targetSessionId: "sess-1",
            targetSource: "antigravity",
            deliverToChat: true,
            attachments: [partA, partB]
        )

        do {
            try await container.stagingQueue.enqueueBatch(oversizedBatch)
            XCTFail("Expected batch exceeding 64 MB total size to be rejected")
        } catch let error as ShareStagingError {
            if case let .batchExceedsMaxLimit(totalBytes, maxBytes) = error {
                XCTAssertEqual(totalBytes, 66 * 1024 * 1024)
                XCTAssertEqual(maxBytes, AppGroupConstants.maxUploadFileBytes)
            } else {
                XCTFail("Unexpected ShareStagingError case: \(error)")
            }
        }

        let queuedCount = await container.stagingQueue.peekPendingCount()
        XCTAssertEqual(queuedCount, 0)
    }

    func testExactMinuteBoundariesForDefaultCrossMidnightDnd2330To0700() {
        var prefs = PlatformNotificationPreferences()
        prefs.dndEnabled = true
        prefs.dndStart = "23:30"
        prefs.dndEnd = "07:00"

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        func makeDate(hour: Int, minute: Int, day: Int = 4) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 23, minute: 29), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 23, minute: 30), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 0, minute: 0, day: 5), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 6, minute: 59, day: 5), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 7, minute: 0, day: 5), calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: prefs, now: makeDate(hour: 7, minute: 1, day: 5), calendar: cal))
    }

    func testApproveLowNetworkTimeoutFallsBackSafelyWithoutMarkingResolvedOrRemovingBanner() async {
        let poster = MockNotificationPoster()
        let responder = MockLowRiskResponder()
        let granter = MockBackgroundExecutionGranter()

        // Simulate stalled cellular socket (1.5s hang vs 0.08s timeout)
        await responder.setNextResult(.approved, delayNanoseconds: 1_500_000_000)

        let coord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            lowRiskResponder: responder,
            executionGranter: granter,
            lowRiskTimeoutSeconds: 0.08,
            enableBurstSpacingDelay: false
        )

        let timedOutOutcome = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-timeout-1",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-timeout-1",
                "sessionId": "sess-net",
                "source": "antigravity",
                "riskLevel": "low",
            ]
        )

        if case let .failedInBackground(aid, reason) = timedOutOutcome {
            XCTAssertEqual(aid, "appr-timeout-1")
            XCTAssertTrue(reason.contains("超时"))
        } else {
            XCTFail("Expected .failedInBackground on network timeout, got \(timedOutOutcome)")
        }

        // Critical safety checks: must NOT mark resolved, must NOT dismiss notification banner, MUST end background task!
        let markedResolved = await container.resolvedApprovalIds.contains("appr-timeout-1")
        XCTAssertFalse(markedResolved)
        let removedBanners = await poster.removedIds
        XCTAssertTrue(removedBanners.isEmpty)
        XCTAssertEqual(granter.endedTasks, granter.begunTasks)

        // Subsequent retry when network recovers must succeed cleanly
        await responder.setNextResult(.approved, delayNanoseconds: 0)
        let retryOutcome = await coord.handleNotificationResponse(
            notificationIdentifier: "cb-timeout-1",
            actionIdentifier: ClawBridgeNotificationIdentifiers.actionApproveLow,
            userInfo: [
                "approvalId": "appr-timeout-1",
                "sessionId": "sess-net",
                "source": "antigravity",
                "riskLevel": "low",
            ]
        )
        XCTAssertEqual(retryOutcome, .handledLowRiskApproveInBackground(approvalId: "appr-timeout-1"))
        let resolvedAfterRetry = await container.resolvedApprovalIds.contains("appr-timeout-1")
        XCTAssertTrue(resolvedAfterRetry)
    }

    func testWidgetStatusSummaryBuilderReadOnlyRenderingAndApprovalsDeepLink() async {
        let nowMs: Int64 = 3_000_000_000
        container.saveConnectionSummarySnapshot(
            WidgetConnectionSummarySnapshot(
                connectionMode: .lan,
                isConnected: true,
                isPaired: true,
                desktopOnline: true,
                latencyMs: 6,
                networkLabel: "Wi-Fi",
                lanHost: "192.168.1.88:18791",
                updatedAtMs: nowMs
            )
        )
        container.savePendingApprovalsSnapshot([
            PendingApproval(
                approvalId: "appr-resolved",
                sessionId: "s1",
                source: "antigravity",
                project: "Demo",
                title: "已批复",
                commandPreview: "git status",
                riskLevel: .low,
                ts: nowMs
            ),
            PendingApproval(
                approvalId: "appr-high-live",
                sessionId: "s1",
                source: "codex",
                project: "Demo",
                title: "高危删除",
                commandPreview: "rm -rf ./build",
                riskLevel: .high,
                ts: nowMs
            ),
        ])
        _ = await container.resolvedApprovalIds.insertIfAbsent("appr-resolved")

        container.saveQuotaSnapshot(
            QuotaDataPayload(
                available: true,
                planName: "Ultra",
                tierCode: "ULTRA",
                fetchedAt: nowMs - 60_000,
                fromCache: false,
                gemini: QuotaGroup(
                    title: "Gemini",
                    window5h: QuotaBucket(bucketId: "g", window: "5h", remainingPercent: 88, usedPercent: 12, remainingFraction: 0.88)
                ),
                claudeGpt: QuotaGroup(
                    title: "Claude",
                    window5h: QuotaBucket(bucketId: "cl", window: "5h", remainingPercent: 76, usedPercent: 24, remainingFraction: 0.76)
                ),
                codexOpenAi: CodexQuota(
                    available: true,
                    window5h: QuotaBucket(bucketId: "cx", window: "5h", remainingPercent: 95, usedPercent: 5, remainingFraction: 0.95)
                ),
                dshQuota: DshQuota(available: true, pausedBySafetyGate: false, cnyBalance: "¥99.00")
            )
        )

        let model = await WidgetStatusSummaryBuilder.build(from: container, nowMs: nowMs)
        XCTAssertEqual(model.modeBadge, "内网直连")
        XCTAssertTrue(model.statusHeadline.contains("6ms"))
        XCTAssertEqual(model.pendingTotalCount, 1, "Resolved approvals must be filtered out")
        XCTAssertEqual(model.pendingHighRiskCount, 1)
        XCTAssertEqual(model.codexSummary, "Codex 95%")
        XCTAssertEqual(model.dshSummary, "DSH ¥99.00")
        XCTAssertEqual(model.geminiSummary, "Gemini 88%")
        XCTAssertEqual(model.claudeSummary, "Claude 76%")
        XCTAssertFalse(model.isQuotaStale)
        XCTAssertEqual(model.widgetTapURL.absoluteString, "clawbridge://approvals")
        XCTAssertEqual(DeepLinkRoute.parse(model.widgetTapURL), .openApprovalsDashboard)
    }
}

private final class LockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64

    init(initialMs: Int64) {
        self.currentMs = initialMs
    }

    func now() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return currentMs
    }

    func advance(by deltaMs: Int64) {
        lock.lock()
        currentMs += deltaMs
        lock.unlock()
    }
}
