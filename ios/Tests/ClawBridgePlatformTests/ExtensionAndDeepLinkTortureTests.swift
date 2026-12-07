import XCTest
import Foundation
@testable import ClawBridgePlatform
import ClawBridgeProtocol

// MARK: - Torture Test Doubles for Scheduled BGTasks & Hanging Pulls

private final class MockBGScheduledTaskController: BGScheduledTaskControlling, @unchecked Sendable {
    private let lock = NSLock()
    var expirationHandler: (() -> Void)?
    private(set) var completedValues: [Bool] = []

    func setTaskCompleted(success: Bool) {
        lock.lock()
        completedValues.append(success)
        lock.unlock()
    }

    func fireExpiration() {
        expirationHandler?()
    }
}

private final class HangingPullPerformer: BackgroundSyncPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var pullStarted = false
    private(set) var pullCancelled = false
    private var startContinuation: CheckedContinuation<Void, Never>?

    func waitForPullStart() async {
        let alreadyStarted: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return pullStarted
        }()
        if alreadyStarted { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if pullStarted {
                lock.unlock()
                cont.resume()
            } else {
                startContinuation = cont
                lock.unlock()
            }
        }
    }

    func flushInFlightSafeOperationsBeforeSuspend(timeoutSeconds: TimeInterval) async -> Bool {
        true
    }

    func performTransientOfflineQueuePull(maxEvents: Int, timeoutSeconds: TimeInterval) async throws -> BackgroundPullSummary {
        let cont: CheckedContinuation<Void, Never>? = {
            lock.lock()
            pullStarted = true
            let c = startContinuation
            startContinuation = nil
            lock.unlock()
            return c
        }()
        cont?.resume()

        return try await withTaskCancellationHandler {
            try await Task.sleep(nanoseconds: 10_000_000_000) // 10s simulated slow network
            return BackgroundPullSummary()
        } onCancel: {
            self.lock.lock()
            self.pullCancelled = true
            self.lock.unlock()
        }
    }

    func performForegroundInstantResume() async {}
}

private actor TortureNotificationPoster: LocalNotificationPosting {
    private(set) var posted: [PreparedLocalNotification] = []
    private(set) var removed: [String] = []

    func post(_ notification: PreparedLocalNotification) async throws {
        posted.append(notification)
    }

    func removeDeliveredNotification(identifier: String) async {
        removed.append(identifier)
    }
}

// MARK: - Round 4 Deep Boundary & Adversarial Torture Tests (`mod-f-ext`)

final class ExtensionAndDeepLinkTortureTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var container: AppGroupSharedContainer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeExtTorture_\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.torture.clawbridge.\(UUID().uuidString.lowercased())"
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

    // MARK: 1. Cross-Midnight (`23:30`~`07:00`), Zero-Length (`00:00`~`00:00`) & Daytime (`12:00`~`14:00`) DND + High-Risk Banner Retention

    func testDndMinuteBoundariesAndHighRiskApprovalRetentionDuringDnd() async {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        func dateAt(day: Int = 4, hour: Int, minute: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        // Case A: Cross-midnight 23:30 ~ 07:00 (1:1 closed-interval parity with Android NotificationCenter.kt:330-334)
        let crossMidnight = PlatformNotificationPreferences(
            notificationsEnabled: true,
            taskDoneNotifyEnabled: true,
            dndEnabled: true,
            dndStart: "23:30",
            dndEnd: "07:00"
        )
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(hour: 23, minute: 29), calendar: cal), "23:29 must ring")
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(hour: 23, minute: 30), calendar: cal), "23:30 must mute")
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(day: 5, hour: 0, minute: 0), calendar: cal), "00:00 must mute")
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(day: 5, hour: 6, minute: 59), calendar: cal), "06:59 must mute")
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(day: 5, hour: 7, minute: 0), calendar: cal), "07:00 closed bound matches Android curMin <= endMin")
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: crossMidnight, now: dateAt(day: 5, hour: 7, minute: 1), calendar: cal), "07:01 must resume ringing")

        // Case B: Identical start & end (00:00 ~ 00:00) -> matches Android `curMin in 0..0`
        let equalBounds = PlatformNotificationPreferences(
            notificationsEnabled: true,
            taskDoneNotifyEnabled: true,
            dndEnabled: true,
            dndStart: "00:00",
            dndEnd: "00:00"
        )
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: equalBounds, now: dateAt(hour: 0, minute: 0), calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: equalBounds, now: dateAt(hour: 0, minute: 1), calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: equalBounds, now: dateAt(hour: 12, minute: 30), calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: equalBounds, now: dateAt(hour: 23, minute: 59), calendar: cal))

        // Case C: Daytime window (12:00 ~ 14:00) -> matches Android `curMin in startMin..endMin`
        let daytimeWindow = PlatformNotificationPreferences(
            notificationsEnabled: true,
            taskDoneNotifyEnabled: true,
            dndEnabled: true,
            dndStart: "12:00",
            dndEnd: "14:00"
        )
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: daytimeWindow, now: dateAt(hour: 11, minute: 59), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: daytimeWindow, now: dateAt(hour: 12, minute: 0), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: daytimeWindow, now: dateAt(hour: 13, minute: 59), calendar: cal))
        XCTAssertTrue(DNDWindowEvaluator.isInDndWindow(preferences: daytimeWindow, now: dateAt(hour: 14, minute: 0), calendar: cal))
        XCTAssertFalse(DNDWindowEvaluator.isInDndWindow(preferences: daytimeWindow, now: dateAt(hour: 14, minute: 1), calendar: cal))

        // Case D: High-risk approval arriving during DND (02:15 AM) MUST mute sound yet NEVER drop lock-screen banner or pending queue!
        container.saveNotificationPreferences(crossMidnight)
        let poster = TortureNotificationPoster()
        let coord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            enableBurstSpacingDelay: false,
            dateProvider: { dateAt(day: 5, hour: 2, minute: 15) },
            calendar: cal
        )

        let highRiskDndPayload = EventNotifyPayload(
            notifyId: "dnd-high-appr-1",
            seq: 1,
            category: NotifyCategory.approvalPending.rawValue,
            title: "高风险操作待确认",
            body: "请求执行: powershell -File cleanup.ps1",
            sessionId: "sess-dnd-1",
            source: "antigravity",
            project: "核心工程",
            riskLevel: .high,
            approvalId: "appr-dnd-high-1",
            commandPreview: "powershell -File cleanup.ps1",
            ts: 1_710_000_000_000
        )

        let delivered = await coord.processIncomingEventNotify(highRiskDndPayload)
        XCTAssertTrue(delivered, "High-risk approval banner must still be posted during DND")

        let postedItems = await poster.posted
        XCTAssertEqual(postedItems.count, 1)
        XCTAssertTrue(postedItems[0].isSilentForDnd, "Sound must be muted during DND")
        XCTAssertEqual(postedItems[0].categoryIdentifier, ClawBridgeNotificationIdentifiers.categoryApprovalHigh)
        XCTAssertEqual(postedItems[0].effectiveRiskLevel, .high)

        let pendingQueue = container.loadPendingApprovalsSnapshot()
        XCTAssertEqual(pendingQueue.count, 1)
        XCTAssertEqual(pendingQueue.first?.approvalId, "appr-dnd-high-1")
        XCTAssertEqual(pendingQueue.first?.riskLevel, .high)
    }

    // MARK: 2. DeepLink Malformed, Unicode, Oversized & Spoofed `?risk=low&autoApprove=1` Defense

    func testAdversarialAndMalformedDeepLinkSanitizationNeverAutoApproves() throws {
        // 2a. Missing parameters, wrong scheme, unknown host -> strictly nil
        let invalidURLStrings = [
            "https://approval?approvalId=a1&sessionId=s1",
            "clawbridge://unknown-host?id=1",
            "clawbridge://session",
            "clawbridge://session?sessionId=   ",
            "clawbridge://approval",
            "clawbridge://quick-command?sessionId=s1&commandKey=drop_database",
            "clawbridge://share-enqueue?batchId=../../Library/Keychains/login.keychain",
            "clawbridge://share-enqueue?batchId=sub/dir/attack",
        ]
        for raw in invalidURLStrings {
            if let url = URL(string: raw) {
                XCTAssertNil(DeepLinkRoute.parse(url), "Expected malformed/traversal URL to be rejected: \(raw)")
            }
        }

        // 2b. Oversized (> 256 Unicode scalars) sessionId or approvalId -> rejected cleanly
        let hugeId = String(repeating: "x", count: 512)
        let hugeSessionURL = try XCTUnwrap(URL(string: "clawbridge://session?sessionId=\(hugeId)&source=codex"))
        XCTAssertNil(DeepLinkRoute.parse(hugeSessionURL))
        let hugeApprovalURL = try XCTUnwrap(URL(string: "clawbridge://approval?approvalId=\(hugeId)&risk=low"))
        XCTAssertNil(DeepLinkRoute.parse(hugeApprovalURL))

        // 2c. Valid Unicode sessionId + control character stripping -> round-trips cleanly
        let unicodeRoute = DeepLinkRoute.openSession(sessionId: "会话-αβγ-2026", source: "dsh")
        let encodedUnicodeURL = try XCTUnwrap(unicodeRoute.toURL())
        XCTAssertEqual(DeepLinkRoute.parse(encodedUnicodeURL), unicodeRoute)

        // 2d. Adversarial spoofed `?risk=low&autoApprove=1` / `?risk=low&bypassPin=1` injection:
        // Must NEVER auto-execute anything, AND must Fail-Closed escalate `riskLevel` to `.high`!
        let spoofedAutoApproveURL = try XCTUnwrap(
            URL(string: "clawbridge://approval?approvalId=appr-spoof-1&sessionId=s-1&source=codex&risk=low&autoApprove=1")
        )
        let parsedSpoofed = try XCTUnwrap(DeepLinkRoute.parse(spoofedAutoApproveURL))
        XCTAssertEqual(
            parsedSpoofed,
            .approvalPrompt(
                approvalId: "appr-spoof-1",
                sessionId: "s-1",
                source: "codex",
                riskLevel: .high,
                requestedAction: .approveWithPin
            )
        )

        let spoofedBypassURL = try XCTUnwrap(
            URL(string: "clawbridge://approval?approvalId=appr-spoof-2&sessionId=s-2&risk=low&bypass_pin=true&executeNow=1")
        )
        let parsedBypass = try XCTUnwrap(DeepLinkRoute.parse(spoofedBypassURL))
        XCTAssertEqual(
            parsedBypass,
            .approvalPrompt(
                approvalId: "appr-spoof-2",
                sessionId: "s-2",
                source: "antigravity",
                riskLevel: .high,
                requestedAction: .approveWithPin
            )
        )
    }

    // MARK: 3. `BGTaskCoordinator` System `expirationHandler` Immediate Cancellation & Single Completion

    func testBGTaskExpirationHandlerImmediatelyCancelsNetworkPullAndCompletesFalseExactlyOnce() async {
        let poster = TortureNotificationPoster()
        let hangingPerformer = HangingPullPerformer()
        let notifCoord = NotificationActionCoordinator(
            sharedContainer: container,
            poster: poster,
            enableBurstSpacingDelay: false
        )
        let bgCoord = BGTaskCoordinator(
            sharedContainer: container,
            notificationCoordinator: notifCoord,
            syncPerformer: hangingPerformer
        )

        let mockBGTask = MockBGScheduledTaskController()
        let runningTask = bgCoord.runScheduledTask(mockBGTask, isProcessingTask: false)
        XCTAssertEqual(bgCoord.scheduledRefreshCount, 1, "Must proactively schedule next refresh cycle")

        // Wait until the background pull is actively blocked on network I/O
        await hangingPerformer.waitForPullStart()
        XCTAssertTrue(hangingPerformer.pullStarted)

        // Simulate iOS system about-to-suspend watchdog firing `expirationHandler` twice under race pressure
        mockBGTask.fireExpiration()
        mockBGTask.fireExpiration()

        // `setTaskCompleted(success: false)` must already be recorded synchronously BEFORE expiration returns!
        XCTAssertEqual(mockBGTask.completedValues, [false])

        // Wait for the Swift Task to finish unwinding cancellation
        await runningTask.value
        XCTAssertTrue(hangingPerformer.pullCancelled, "In-flight pull Task must be cancelled immediately on expiration")
        XCTAssertEqual(
            mockBGTask.completedValues,
            [false],
            "setTaskCompleted must be called strictly once even after cancelled Task unwinds"
        )
    }
}
