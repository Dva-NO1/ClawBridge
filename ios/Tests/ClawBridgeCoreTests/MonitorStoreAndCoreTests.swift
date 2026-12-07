import XCTest
import Foundation
@testable import ClawBridgeCore
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeSecurity

// MARK: - Mock Transport Recording Outbound Frames & Idempotency Policies

private final class MockCoreTransport: ConnectionTransportProtocol, @unchecked Sendable {
    struct RecordedEnvelope: Sendable, Equatable {
        let type: String
        let payloadJSON: String
        let reqId: String
        let policy: OutboundIdempotencyPolicy
    }

    private let lock = NSLock()
    private var state: ConnectionUiState
    private var sentEnvelopesStorage: [RecordedEnvelope] = []
    var allowSend: Bool = true

    private var uiContinuation: AsyncStream<ConnectionUiState>.Continuation?
    private var framesContinuation: AsyncStream<InboundProtocolFrame>.Continuation?
    private var recoveryContinuation: AsyncStream<ConnectionRecoveryEvent>.Continuation?

    let uiStateStream: AsyncStream<ConnectionUiState>
    let incomingFrames: AsyncStream<InboundProtocolFrame>
    let recoveryEvents: AsyncStream<ConnectionRecoveryEvent>

    init(initialOnline: Bool = true) {
        self.state = ConnectionUiState(
            connectionMode: .wan,
            socketStatus: initialOnline ? .connected : .disconnected,
            paired: initialOnline,
            desktopOnline: initialOnline
        )

        var uiCont: AsyncStream<ConnectionUiState>.Continuation!
        self.uiStateStream = AsyncStream { uiCont = $0 }
        self.uiContinuation = uiCont

        var frameCont: AsyncStream<InboundProtocolFrame>.Continuation!
        self.incomingFrames = AsyncStream { frameCont = $0 }
        self.framesContinuation = frameCont

        var recCont: AsyncStream<ConnectionRecoveryEvent>.Continuation!
        self.recoveryEvents = AsyncStream { recCont = $0 }
        self.recoveryContinuation = recCont
    }

    var currentUiState: ConnectionUiState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    var sentEnvelopes: [RecordedEnvelope] {
        lock.lock()
        defer { lock.unlock() }
        return sentEnvelopesStorage
    }

    func clearRecordedEnvelopes() {
        lock.lock()
        sentEnvelopesStorage.removeAll()
        lock.unlock()
    }

    func emitConnectionState(paired: Bool, desktopOnline: Bool) {
        lock.lock()
        state.paired = paired
        state.desktopOnline = desktopOnline
        state.socketStatus = desktopOnline ? .connected : .disconnected
        let snap = state
        lock.unlock()
        uiContinuation?.yield(snap)
    }

    func emitRecoveryEvent(_ event: ConnectionRecoveryEvent) {
        recoveryContinuation?.yield(event)
    }

    func start() async {}
    func stop(reason: String) async {}
    func reconnectNow() async {}
    func sendPingNow() async {}
    func onForegroundResume() async {}
    func submitPairingCode(_ code: String) async {}
    func unpairAndReset() async {}

    @discardableResult
    func sendEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) async -> SendEnvelopeOutcome {
        let ok = sendRawEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        return ok ? .sent(reqId: reqId) : .rejectedSocketNotConnected
    }

    @discardableResult
    func sendRawEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard allowSend else { return false }
        sentEnvelopesStorage.append(
            RecordedEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy)
        )
        return true
    }
}

private final class LockedCoreTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64

    init(_ initialMs: Int64) {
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

// MARK: - ClawBridgeCore Full Parity & Edge-Case XCTest Suite

@MainActor
final class MonitorStoreAndCoreTests: XCTestCase {
    private var tempDir: URL!
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.clawbridge.core.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        if let suiteName {
            testDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    // MARK: 1. Quota Four-Card State & 15m Staleness

    func testQuotaFourPoolsAnd15MinuteStaleRule() throws {
        let clock = LockedCoreTestClock(1_800_000_000_000)
        let transport = MockCoreTransport(initialOnline: false)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let sharedDir = tempDir.appendingPathComponent("AppGroup", isDirectory: true)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            sharedContainerURL: sharedDir,
            nowMsProvider: { clock.now() }
        )

        let rawJSON = """
        {
          "available": true,
          "planName": "Google AI Ultra",
          "tierCode": "ULTRA",
          "fetchedAt": \(clock.now() - 60_000),
          "fromCache": false,
          "gemini": {
            "title": "Gemini 配额",
            "description": "Gemini 4",
            "window5h": {"bucketId":"g5","window":"5h","remainingPercent":92,"usedPercent":8,"remainingFraction":0.92,"resetAt":\(clock.now() + 7_200_000)},
            "window7d": {"bucketId":"g7","window":"7d","remainingPercent":85,"usedPercent":15,"remainingFraction":0.85,"resetAt":\(clock.now() + 86_400_000)}
          },
          "claudeGpt": {
            "title": "Claude/GPT",
            "description": "Bonus Pool",
            "window5h": {"bucketId":"c5","window":"5h","remainingPercent":70,"usedPercent":30,"remainingFraction":0.70,"resetAt":null},
            "window7d": null
          },
          "codexOpenAi": {
            "available": true,
            "planName": "ChatGPT Plus",
            "planType": "plus",
            "fetchedAt": \(clock.now() - 30_000),
            "resetCreditsCount": 2,
            "window5h": {"bucketId":"cx5","window":"5h","remainingPercent":81,"usedPercent":19,"remainingFraction":0.81,"resetAt":null},
            "window7d": {"bucketId":"cx7","window":"7d","remainingPercent":68,"usedPercent":32,"remainingFraction":0.68,"resetAt":null}
          },
          "dshQuota": {
            "available": false,
            "pausedBySafetyGate": true,
            "planName": "DeepSeek Harness",
            "accountLabel": "官方账户",
            "cnyBalance": "128.50",
            "usdBalance": "10.00",
            "bonusBalance": "¥20.00",
            "fetchedAt": \(clock.now() - 20_000)
          }
        }
        """

        store.handleIncomingFrame(
            type: "quota.data",
            reqId: "q-1",
            ts: clock.now(),
            payloadData: Data(rawJSON.utf8)
        )

        XCTAssertTrue(store.quotaState.available)
        XCTAssertEqual(store.quotaState.tierCode, "ULTRA")
        XCTAssertEqual(store.quotaState.gemini?.window5h?.remainingPercent, 92)
        XCTAssertEqual(store.quotaState.claudeGpt?.window5h?.remainingPercent, 70)
        XCTAssertEqual(store.quotaState.codexOpenAi?.resetCreditsCount, 2)
        XCTAssertEqual(store.quotaState.dshQuota?.pausedBySafetyGate, true)
        XCTAssertEqual(store.quotaState.dshQuota?.cnyBalance, "128.50")
        XCTAssertEqual(QuotaFormatter.formatDshAvailableBalance(store.quotaState.dshQuota!), "¥128.50 · $10.00")

        // Fresh at 1 minute old (< 15m)
        XCTAssertFalse(store.quotaState.isStale(nowMs: clock.now()))
        // Stale after > 15 minutes (900_001 ms)
        clock.advance(by: 15 * 60 * 1000)
        XCTAssertTrue(store.quotaState.isStale(nowMs: clock.now()))

        // Shared App Group snapshot persisted for Siri AppIntents
        let snapFile = sharedDir.appendingPathComponent("quota_snapshot.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapFile.path))
    }

    // MARK: 2. Sessions Center Presentation (56 Sessions Invariants, Search, Grouping, Drafts, Pinning)

    func testSessionPresentationInvariantsGroupingSearchAndDraftHint() {
        let now: Int64 = 1_800_000_000_000
        let hour: Int64 = 3_600_000
        let day: Int64 = 24 * hour

        var sessions: [SessionSummary] = [
            SessionSummary(
                id: "6d70462b-5f6f-4cbd-bce4-f276b6119aed",
                source: "antigravity",
                title: "Antigravity与Codex项目开发",
                project: "mobile-workspace",
                workspacePath: "c:/Users/DevUser/Desktop/mobile-workspace",
                preview: "Antigravity与Codex项目开发",
                status: "running",
                stepCount: 48,
                subagentCount: 2,
                runningSubagentCount: 1,
                updatedAt: now - 120_000,
                currentModelId: "gemini-4-carbon-medium",
                currentModelLabel: "Gemini 4 Carbon (Medium)"
            ),
            SessionSummary(
                id: "01a20cb6-9912-40aa-b881-000000000001",
                source: "codex",
                title: "Codex 会话 01a20cb6",
                project: "mobile-workspace",
                workspacePath: "c:/Users/DevUser/Desktop/mobile-workspace",
                preview: "[gpt-6.2-sol]",
                status: "waiting_approval",
                stepCount: 14,
                updatedAt: now - 480_000,
                currentModelId: "gpt-6.2-sol",
                currentModelLabel: "gpt-6.2-sol"
            ),
            SessionSummary(
                id: "01a2066b-88aa-4421-9c12-000000000002",
                source: "codex",
                title: "Codex 会话 01a2066b",
                project: "demo-project",
                workspacePath: "c:/Users/DevUser/Documents/demo-project",
                preview: "只读审查发现两处实质问题，已发送具体修复建议：1. **轴心螺栓反向旋转**：drawCrank 纵坐标应为 cy - 37*cos",
                status: "done",
                stepCount: 22,
                updatedAt: now - 35 * 60_000,
                currentModelId: "gpt-6.2-astra",
                currentModelLabel: "gpt-6.2-astra"
            ),
            SessionSummary(
                id: "dsh-session-9988aabb",
                source: "dsh",
                title: "DSH 会话 session-9988aabb",
                project: "推理引擎",
                workspacePath: "c:/work/dsh-engine",
                preview: "DSH 会话就绪",
                status: "done",
                stepCount: 9,
                updatedAt: now - 2 * day,
                currentModelId: "deepseek-v4-pro",
                currentModelLabel: "DeepSeek-V4-Pro"
            ),
        ]

        // Fill to 56 sessions with multi-session and single-session projects
        for idx in 0..<52 {
            let hex = String(format: "%08x", 0x01a30000 + idx)
            let proj = (idx < 6) ? "mobile-workspace" : "独立单项目_\(idx)"
            sessions.append(
                SessionSummary(
                    id: "\(hex)-0000-4000-8000-000000000000",
                    source: idx % 3 == 0 ? "antigravity" : "codex",
                    title: "\(proj) 模块测试 #\(idx)",
                    project: proj,
                    workspacePath: "c:/work/\(proj)",
                    preview: "\(proj) 模块测试 #\(idx)",
                    status: "done",
                    stepCount: 10 + idx,
                    updatedAt: now - Int64(3 + idx) * day
                )
            )
        }
        XCTAssertEqual(sessions.count, 56)

        let models = sessions.map { SessionListPresentation.buildSessionDisplayModel($0) }

        // Invariant 1: Zero title == preview duplication across all 56 sessions
        for m in models where !m.previewText.isEmpty {
            XCTAssertNotEqual(
                SessionListPresentation.cleanCompactText(m.displayTitle),
                SessionListPresentation.cleanCompactText(m.previewText),
                "Preview must never duplicate title for \(m.raw.id)"
            )
        }

        // Invariant 2: Generic Codex ID with real preview humanizes title & preserves #01a2066b
        let m066b = models.first { $0.raw.id.hasPrefix("01a2066b") }!
        XCTAssertTrue(m066b.isGenericIdTranslated)
        XCTAssertTrue(m066b.displayTitle.contains("只读审查"))
        XCTAssertTrue(m066b.previewText.contains("#01a2066b"))

        // Invariant 3: Generic Codex ID with `[gpt-6.2-sol]` extracts modelTag & humanizes via project
        let m0cb6 = models.first { $0.raw.id.hasPrefix("01a20cb6") }!
        XCTAssertEqual(m0cb6.modelTag, "gpt-6.2-sol")
        XCTAssertTrue(m0cb6.displayTitle.contains("mobile-workspace"))

        // Invariant 4: Duplicate Antigravity preview replaced by step/subagent metadata
        let mAgy = models.first { $0.raw.id.hasPrefix("6d70462b") }!
        XCTAssertEqual(mAgy.modelTag, "Gemini 4 Carbon")
        XCTAssertTrue(mAgy.previewText.contains("48 步"))
        XCTAssertTrue(mAgy.previewText.contains("子代理 2"))

        // Invariant 5: Multi-keyword search + engine aliases (`agy` / `deepseek`)
        let mDsh = models.first { $0.raw.source == "dsh" }!
        XCTAssertTrue(SessionListPresentation.matchesSessionFilters(model: m066b, sourceFilter: "all", statusFilter: .all, query: "轴心螺栓 demo-project"))
        XCTAssertTrue(SessionListPresentation.matchesSessionFilters(model: mAgy, sourceFilter: "all", statusFilter: .running, query: "agy mobile-workspace"))
        XCTAssertTrue(SessionListPresentation.matchesSessionFilters(model: mDsh, sourceFilter: "dsh", statusFilter: .done, query: "deepseek 推理引擎"))

        // Invariant 6: Project view single-session groups produce ZERO standalone CollapsibleProjectHeader rows
        let projectEntries = SessionListPresentation.buildSessionListEntries(
            filtered: models,
            pinnedIds: ["6d70462b-5f6f-4cbd-bce4-f276b6119aed"],
            viewMode: .project,
            expandedProjects: [:],
            searchActive: false,
            nowMs: now
        )
        if case let .sectionHeader(_, title, count, kind) = projectEntries.first {
            XCTAssertEqual(title, "置顶")
            XCTAssertEqual(count, 1)
            XCTAssertEqual(kind, .pinned)
        } else {
            XCTFail("Expected Pinned section header first")
        }

        for entry in projectEntries {
            if case let .collapsibleProjectHeader(_, _, count, _, _) = entry {
                XCTAssertGreaterThanOrEqual(count, 2, "Single-session group must never emit standalone header")
            }
        }

        // Draft subtitle priority (`[草稿] ...`)
        let sub = SessionListPresentation.formatRowSubtitle(
            model: mAgy,
            draftText: "先检查一下单元测试\n再提交",
            showProjectInline: true
        )
        XCTAssertTrue(sub.isDraft)
        XCTAssertEqual(sub.text, "[草稿] 先检查一下单元测试 再提交")
    }

    // MARK: 3. Optimistic 45s Bubble Guard, `pendingModelSwitch` 6s Guard & `chat.ack` Rollback

    func testOptimisticBubble45sGuardPendingModelSwitchAndChatAckRollback() throws {
        let clock = LockedCoreTestClock(1_800_000_000_000)
        let transport = MockCoreTransport(initialOnline: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let cacheDir = tempDir.appendingPathComponent("DetailCache", isDirectory: true)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            detailCache: SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 20),
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            nowMsProvider: { clock.now() }
        )

        let summary = SessionSummary(
            id: "sess-1",
            source: "codex",
            title: "乐观气泡与防回跳测试",
            project: "ClawBridge",
            status: "done",
            updatedAt: clock.now(),
            currentModelId: "gpt-5.4",
            currentModelLabel: "GPT-5.4"
        )
        store.openSession(summary)
        settings.saveSessionDraft("sess-1", draft: "请继续完善模块 C")
        XCTAssertEqual(settings.getSessionDraft("sess-1"), "请继续完善模块 C")

        // 1. Switch model -> sets 6s pendingModelSwitch
        store.setSessionModel(sessionId: "sess-1", source: "codex", modelId: "gpt-6.2-sol", modelLabel: "GPT-6.2 Sol")
        XCTAssertEqual(store.activeDetail?.session.currentModelId, "gpt-6.2-sol")

        // 2. Send chat message -> clears draft and appends optimistic `local-*` user bubble
        store.sendChatMessage(sessionId: "sess-1", source: "codex", text: "请继续完善模块 C")
        XCTAssertEqual(settings.getSessionDraft("sess-1"), "")
        XCTAssertEqual(store.activeDetail?.messages.last?.text, "请继续完善模块 C")

        // 3. Stale snapshot arrives 500ms later (old model `gpt-5.4` AND missing new user message, with streaming agent tail)
        clock.advance(by: 500)
        let staleSnapshot = SessionStreamPayload(
            ok: true,
            mode: "snapshot",
            session: SessionSummary(
                id: "sess-1",
                source: "codex",
                title: "乐观气泡与防回跳测试",
                project: "ClawBridge",
                status: "running",
                updatedAt: clock.now(),
                currentModelId: "gpt-5.4",
                currentModelLabel: "GPT-5.4"
            ),
            availableModels: nil,
            messages: [
                ChatMessage(id: "u-old", role: "user", text: "上一条历史提问", status: "done", ts: clock.now() - 60_000),
                ChatMessage(id: "a-stream", role: "agent", text: "正在思考...", status: "streaming", ts: clock.now()),
            ],
            subagents: [],
            artifacts: [],
            ts: clock.now()
        )
        store.handleIncomingFrame(
            type: "session.stream",
            reqId: "s-1",
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(staleSnapshot)
        )

        // Pending model switch MUST block rollback to `gpt-5.4`!
        XCTAssertEqual(store.activeDetail?.session.currentModelId, "gpt-6.2-sol")
        XCTAssertEqual(store.activeDetail?.session.currentModelLabel, "GPT-6.2 Sol")

        // Optimistic user bubble (< 45s) MUST be preserved right BEFORE the streaming agent message!
        let mergedTexts = store.activeDetail?.messages.map(\.text) ?? []
        XCTAssertEqual(mergedTexts, ["上一条历史提问", "请继续完善模块 C", "正在思考..."])

        // 4. `live_tail` arrives -> updates tail without duplicating
        let liveTail = SessionStreamPayload(
            mode: "live_tail",
            sessionId: "sess-1",
            source: "codex",
            liveMessage: ChatMessage(id: "cdp-live-tail", role: "agent", text: "正在生成流式增量...", status: "streaming", ts: clock.now() + 100)
        )
        store.handleIncomingFrame(
            type: "session.stream",
            reqId: "s-2",
            ts: clock.now() + 100,
            payloadData: try JSONEncoder().encode(liveTail)
        )
        XCTAssertEqual(store.activeDetail?.messages.last?.text, "正在生成流式增量...")

        // 5. `chat.ack { ok: false, code: "codex_active_writer" }` -> rolls back optimistic `local-*` bubble!
        let failedAck = ChatAckPayload(
            ok: false,
            sessionId: "sess-1",
            source: "codex",
            code: "codex_active_writer",
            error: "thread already has an active writer"
        )
        store.handleIncomingFrame(
            type: "chat.ack",
            reqId: "c-1",
            ts: clock.now() + 200,
            payloadData: try JSONEncoder().encode(failedAck)
        )
        XCTAssertFalse((store.activeDetail?.messages ?? []).contains { $0.id.hasPrefix("local-") })
        XCTAssertTrue(store.actionFeedback.isError)
        XCTAssertTrue(store.actionFeedback.banner?.contains("正在电脑端使用中") == true)
    }

    // MARK: 4. Two-Layer Cache LRU + Corrupted JSON Resilience + Settings / Scroll Anchor / Relay URL Rotation

    func testSessionDetailCacheLruCorruptedJsonAndSettingsRotation() throws {
        let cacheDir = tempDir.appendingPathComponent("CacheLRU", isDirectory: true)
        let cache1 = SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 2)

        let makeDetail = { (id: String, src: String) -> SessionDetailState in
            SessionDetailState(
                session: SessionSummary(id: id, source: src, title: "Title \(id)", project: "Proj", updatedAt: 1000),
                messages: [ChatMessage(id: "m1", role: "user", text: "Hello \(id)", ts: 1000)]
            )
        }

        cache1.put(makeDetail("s1", "antigravity"))
        Thread.sleep(forTimeInterval: 0.02)
        cache1.put(makeDetail("s2", "codex"))

        // L1 0ms memory hit
        let memHit = cache1.getMemory(source: "antigravity", sessionId: "s1")
        XCTAssertNotNil(memHit)
        XCTAssertEqual(memHit?.fromCache, true)

        // Cold restart L2 disk hit
        let cache2 = SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 2)
        XCTAssertNil(cache2.getMemory(source: "codex", sessionId: "s2"))
        let diskHit = cache2.get(source: "codex", sessionId: "s2")
        XCTAssertNotNil(diskHit)
        XCTAssertEqual(diskHit?.session.id, "s2")
        XCTAssertEqual(diskHit?.fromCache, true)

        // LRU eviction beyond maxEntries = 2
        Thread.sleep(forTimeInterval: 0.02)
        cache2.put(makeDetail("s3", "dsh"))
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        XCTAssertLessThanOrEqual(files.count, 2)

        // Corrupted JSON resilience (must never crash)
        if let firstFile = files.first {
            try Data("{ broken json".utf8).write(to: firstFile)
        }
        let cache3 = SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 2)
        _ = cache3.get(source: "dsh", sessionId: "s3")

        // Settings defaults & WAN credential clear + deviceId rotation without touching LAN token
        let memKeychain = InMemoryKeychainBackend()
        let vault = KeychainVault(backend: memKeychain)
        let origDeviceId = try vault.ensureDeviceId()
        try vault.saveWanPairing(
            deviceToken: String(repeating: "a", count: 64),
            pairedBridgeId: "bridge-prod-1"
        )
        try vault.saveLanToken(String(repeating: "b", count: 64))

        let settings = AppSettingsStore(userDefaults: testDefaults)
        XCTAssertEqual(settings.settings.relayUrl, "wss://relay.example.com")
        XCTAssertEqual(settings.settings.dndStart, "23:30")
        XCTAssertEqual(settings.settings.dndEnd, "07:00")

        settings.saveSessionScrollPosition(sessionId: "s2", anchorMessageId: "msg-42", index: 12, offset: 84)
        XCTAssertEqual(
            settings.getSessionScrollPosition("s2"),
            SavedScrollPosition(anchorMessageId: "msg-42", index: 12, offset: 84)
        )

        // Changing relay URL to bare IPv4 auto-enables trustSelfSigned, clears WAN token, rotates deviceId, keeps LAN token!
        let changed = settings.updateRelayConfig(newUrlRaw: "203.0.113.10:8443/", trustSelfSigned: nil, vault: vault)
        XCTAssertTrue(changed)
        XCTAssertEqual(settings.settings.relayUrl, "wss://203.0.113.10:8443")
        XCTAssertTrue(settings.settings.trustSelfSigned)
        XCTAssertEqual(vault.wanSnapshot().deviceToken, "")
        XCTAssertNotEqual(try vault.ensureDeviceId(), origDeviceId)
        XCTAssertEqual(vault.getLanToken(), String(repeating: "b", count: 64))
    }

    // MARK: 5. Metrics Formatting, Sparse `enabled:false`, & Per-Session Isolation

    func testMetricsFormattingAndSessionIsolation() throws {
        let mGenerating = SessionMetricsState(
            enabled: true,
            available: true,
            sessionId: "sess-ag-001",
            source: "antigravity",
            state: "generating",
            ttftMs: 1850,
            ttftEstimated: true,
            decodeTps: 142.3,
            decodeTpsEstimated: true,
            e2eTps: 96.4,
            e2eTpsEstimated: true,
            outputTokens: 1280,
            outputTokensEstimated: true,
            contextUsed: 198_400,
            contextMax: 512_000,
            contextPct: 38.8,
            cacheHitPct: 97.4,
            estCostReply: 0.0234,
            estCostSession: 12.45,
            costEstimated: true,
            priceDefaulted: false
        )
        XCTAssertEqual(MetricsFormatter.formatHeroSpeed(mGenerating), "≈142 t/s")
        XCTAssertEqual(MetricsFormatter.formatOutputTokensBadge(mGenerating), "≈1.3k tok")
        XCTAssertEqual(MetricsFormatter.formatReplyCostBadge(mGenerating), "预估 ≈$0.023")

        let mExact = SessionMetricsState(
            enabled: true,
            available: true,
            sessionId: "sess-ag-001",
            source: "antigravity",
            state: "idle",
            ttftMs: 9205,
            decodeTps: 157.0,
            e2eTps: 110.5,
            outputTokens: 41200,
            contextUsed: 252_000,
            contextMax: 512_000,
            contextPct: 49.2,
            cacheHitPct: nil,
            estCostReply: 1.59,
            estCostSession: 46.78,
            priceDefaulted: true
        )
        XCTAssertEqual(MetricsFormatter.formatTtftCell(mExact), "9.21s")
        XCTAssertEqual(MetricsFormatter.formatE2eTpsCell(mExact), "111 t/s")
        XCTAssertNil(MetricsFormatter.formatCacheHitCell(mExact))
        XCTAssertEqual(MetricsFormatter.formatContextUsage(mExact)?.detailText, "252.0k / 512.0k · 49.2%")
        XCTAssertEqual(MetricsFormatter.formatSessionCostSummary(mExact), "本会话累计预估 $46.78")
        XCTAssertEqual(MetricsFormatter.pricingDisclaimer(mExact), "按公开 API 单价估算(默认)")
        XCTAssertFalse(MetricsFormatter.shouldDisplayMetrics(mExact, forSessionId: "other-session"))
    }

    // MARK: 6. Artifact Preview (`canDownloadFile`), 256KB Chunk Upload/Download, `.apk` Flag, Project Validator & Zero Mutation Replay

    func testChunkTransfersApkFlagProjectValidationAndZeroMutationReplayOnReconnect() async throws {
        let transport = MockCoreTransport(initialOnline: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let dlDir = tempDir.appendingPathComponent("Downloads", isDirectory: true)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            artifactCoordinator: ArtifactAndUploadCoordinator(downloadsDirectoryURL: dlDir),
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            uploadChunkDelayNanoseconds: 0
        )

        // 1. Project folder validation (illegal chars + Windows reserved names)
        store.createNewProject(projectName: "bad/folder", source: "codex")
        XCTAssertEqual(store.projectCreation.error, #"文件夹名不能包含 \ / : * ? " < > | 等特殊符号"#)

        store.createNewProject(projectName: "CON", source: "antigravity")
        XCTAssertEqual(store.projectCreation.error, "该名称为 Windows 系统保留名称，请换一个名字")

        store.createNewProject(projectName: "我的新项目_01", source: "codex", initialPrompt: "搭建骨架")
        XCTAssertTrue(store.projectCreation.creating)

        let createdAck = ProjectCreateAckPayload(
            ok: true,
            session: SessionSummary(
                id: "new-proj-1",
                source: "codex",
                title: "我的新项目_01",
                project: "我的新项目_01",
                workspacePath: "C:/Users/DevUser/Desktop/我的新项目_01",
                updatedAt: 2000
            ),
            workspacePath: "C:/Users/DevUser/Desktop/我的新项目_01",
            projectName: "我的新项目_01",
            source: "codex"
        )
        store.handleIncomingFrame(
            type: "project.create.ack",
            reqId: "p-1",
            ts: 2000,
            payloadData: try JSONEncoder().encode(createdAck)
        )
        // Auto-opens newly created project session
        XCTAssertEqual(store.activeDetail?.session.id, "new-proj-1")

        // 2. Artifact preview wire key `canDownloadFile: false`
        let previewWire = #"{"ok":true,"mode":"preview","artifactId":"art-diff-1","name":"main.swift","kind":"diff","mimeType":"text/x-diff","addLines":12,"delLines":3,"textContent":"+hello","canDownloadFile":false}"#
        store.handleIncomingFrame(
            type: "artifact.data",
            reqId: "a-1",
            ts: 2001,
            payloadData: Data(previewWire.utf8)
        )
        XCTAssertEqual(store.previewState?.canDownload, false)
        XCTAssertEqual(store.previewState?.addLines, 12)

        // 3. Extract `file://` & Windows path links and reassemble `.apk` chunked download with P5 flag
        let prose = "安装包已输出至 [app-debug.apk](file:///C:/build/app-debug.apk#L12) 以及 C:\\build\\notes.pdf"
        let links = DesktopFileLinkExtractor.extractDesktopFileLinks(from: prose)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.first?.rawPath, "C:/build/app-debug.apk")

        let apkBytes = Data(repeating: 0x50, count: 300 * 1024) // 300 KB -> 2 chunks
        let apkB64Chunks = try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(apkBytes)
        XCTAssertEqual(apkB64Chunks.count, 2)

        for (idx, b64) in apkB64Chunks.enumerated() {
            let chunk = ArtifactChunkPayload(
                transferId: "tx-apk-1",
                sessionId: "new-proj-1",
                artifactId: "direct-apk",
                name: "app-debug.apk",
                mimeType: "application/vnd.android.package-archive",
                sizeBytes: Int64(apkBytes.count),
                chunkIndex: idx,
                totalChunks: apkB64Chunks.count,
                base64Chunk: b64
            )
            store.handleIncomingFrame(
                type: "artifact.chunk",
                reqId: "dl-\(idx)",
                ts: 2010 + Int64(idx),
                payloadData: try JSONEncoder().encode(chunk)
            )
        }
        XCTAssertFalse(store.downloadStatus.active)
        XCTAssertTrue(store.downloadStatus.isProhibitedExecutablePackage)
        XCTAssertNotNil(store.downloadStatus.savedFileURL)
        XCTAssertEqual(try Data(contentsOf: store.downloadStatus.savedFileURL!).count, apkBytes.count)

        // 4. 256 KB Chunked Upload (`600 KB` -> 3 chunks, `deliverToChat: false` "仅存电脑")
        let uploadFileURL = tempDir.appendingPathComponent("design.pdf")
        let uploadBytes = Data(repeating: 0x42, count: 600 * 1024)
        try uploadBytes.write(to: uploadFileURL)
        let attachment = try XCTUnwrap(store.inspectAttachment(fileURL: uploadFileURL))
        transport.clearRecordedEnvelopes()

        await store.uploadAttachmentToDesktop(
            sessionId: "new-proj-1",
            source: "codex",
            attachment: attachment,
            deliverToChat: false,
            promptText: ""
        )
        let uploadFrames = transport.sentEnvelopes
        XCTAssertEqual(uploadFrames.filter { $0.type == "upload.chunk" }.count, 3)
        XCTAssertEqual(uploadFrames.filter { $0.type == "upload.complete" }.count, 1)
        XCTAssertFalse(store.hasInFlightTransfers)

        // 5. Reconnect / Recovery MUST send ONLY `.readOnlyQuery` frames, ZERO mutations!
        transport.clearRecordedEnvelopes()
        store.syncAllReadOnlyOnOnline()
        let reconnectFrames = transport.sentEnvelopes
        XCTAssertFalse(reconnectFrames.isEmpty)
        XCTAssertTrue(reconnectFrames.allSatisfy { $0.policy == .readOnlyQuery })
        let forbiddenMutationTypes: Set<String> = [
            "chat.send", "quick.command", "project.create", "upload.chunk", "upload.complete", "approval.respond",
        ]
        XCTAssertTrue(reconnectFrames.allSatisfy { !forbiddenMutationTypes.contains($0.type) })
    }
}
