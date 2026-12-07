import XCTest
import Foundation
@testable import ClawBridgeCore
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeSecurity

// MARK: - Isolated Mock Transport for Stress & Boundary Torture Suite

private final class TortureMockTransport: ConnectionTransportProtocol, @unchecked Sendable {
    struct RecordedEnvelope: Sendable, Equatable {
        let type: String
        let payloadJSON: String
        let reqId: String
        let policy: OutboundIdempotencyPolicy
    }

    private let lock = NSLock()
    private var state: ConnectionUiState
    private var recorded: [RecordedEnvelope] = []
    var allowSend: Bool = true

    private var uiCont: AsyncStream<ConnectionUiState>.Continuation?
    private var framesCont: AsyncStream<InboundProtocolFrame>.Continuation?
    private var recCont: AsyncStream<ConnectionRecoveryEvent>.Continuation?

    let uiStateStream: AsyncStream<ConnectionUiState>
    let incomingFrames: AsyncStream<InboundProtocolFrame>
    let recoveryEvents: AsyncStream<ConnectionRecoveryEvent>

    init(online: Bool = true) {
        self.state = ConnectionUiState(
            connectionMode: .wan,
            socketStatus: online ? .connected : .disconnected,
            paired: online,
            desktopOnline: online
        )
        var u: AsyncStream<ConnectionUiState>.Continuation!
        self.uiStateStream = AsyncStream { u = $0 }
        self.uiCont = u

        var f: AsyncStream<InboundProtocolFrame>.Continuation!
        self.incomingFrames = AsyncStream { f = $0 }
        self.framesCont = f

        var r: AsyncStream<ConnectionRecoveryEvent>.Continuation!
        self.recoveryEvents = AsyncStream { r = $0 }
        self.recCont = r
    }

    var currentUiState: ConnectionUiState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    var sentEnvelopes: [RecordedEnvelope] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func clearEnvelopes() {
        lock.lock()
        recorded.removeAll()
        lock.unlock()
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
        recorded.append(RecordedEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: policy))
        return true
    }
}

private final class LockedTortureTestClock: @unchecked Sendable {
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

// MARK: - ClawBridgeCore Round 2 Stress, Boundary & Cross-Module SSOT Torture Tests

@MainActor
final class CoreStressAndBoundaryTortureTests: XCTestCase {
    private var tempDir: URL!
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeCoreTorture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.clawbridge.core.torture.\(UUID().uuidString)"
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

    // MARK: 1. Upload Chunk Exact Byte Boundaries (0B, 256KB, 256KB+1B, 64MB, 64MB+1B) & Semantic Key Parity

    func testUploadChunkExactByteBoundariesAndUploadCompleteSemanticKey() async throws {
        // 1) 0 Bytes -> Strictly rejected as emptyFile
        XCTAssertThrowsError(try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(Data())) { err in
            XCTAssertEqual(err as? AttachmentTransferError, .emptyFile)
        }

        // 2) Exact 256 KB (262,144 Bytes) -> Exactly 1 Base64 chunk, byte-exact round-trip
        let exact256KB = Data((0..<262_144).map { UInt8($0 & 0xFF) })
        let chunks256KB = try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(exact256KB)
        XCTAssertEqual(chunks256KB.count, 1)
        XCTAssertFalse(chunks256KB[0].contains("\n"))
        XCTAssertFalse(chunks256KB[0].contains("\r"))
        XCTAssertEqual(Data(base64Encoded: chunks256KB[0]), exact256KB)

        // 3) 256 KB + 1 Byte (262,145 Bytes) -> Exactly 2 Base64 chunks (262,144B + 1B)
        var exact256KBPlus1 = exact256KB
        exact256KBPlus1.append(0xA5)
        XCTAssertEqual(exact256KBPlus1.count, 262_145)
        let chunks256KBPlus1 = try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(exact256KBPlus1)
        XCTAssertEqual(chunks256KBPlus1.count, 2)
        let part0 = try XCTUnwrap(Data(base64Encoded: chunks256KBPlus1[0]))
        let part1 = try XCTUnwrap(Data(base64Encoded: chunks256KBPlus1[1]))
        XCTAssertEqual(part0.count, 262_144)
        XCTAssertEqual(part1.count, 1)
        XCTAssertEqual(part0 + part1, exact256KBPlus1)

        // 4) Exact 64 MB (67,108,864 Bytes) -> Allowed, produces strictly 256 chunks of 256 KB each
        let exact64MB = Data(repeating: 0x5C, count: 67_108_864)
        let chunks64MB = try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(exact64MB)
        XCTAssertEqual(chunks64MB.count, 256)
        XCTAssertEqual(Data(base64Encoded: chunks64MB[0])?.count, 262_144)
        XCTAssertEqual(Data(base64Encoded: chunks64MB[255])?.count, 262_144)

        // 5) 64 MB + 1 Byte (67,108,865 Bytes) -> Strictly rejected with exceedsMaxUploadBytes
        let over64MB = Data(repeating: 0x5C, count: 67_108_865)
        XCTAssertThrowsError(try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(over64MB)) { err in
            XCTAssertEqual(
                err as? AttachmentTransferError,
                .exceedsMaxUploadBytes(actualBytes: 67_108_865, maxBytes: 67_108_864)
            )
        }

        // 6) End-to-End MonitorStore upload dispatches `upload_complete:<uploadId>` semanticKey & targeted upload bubble rollback
        let transport = TortureMockTransport(online: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            uploadChunkDelayNanoseconds: 0,
            nowMsProvider: { 1_800_050_000_000 }
        )

        let session = SessionSummary(
            id: "up-sess",
            source: "antigravity",
            title: "Upload Session",
            project: "Claw",
            updatedAt: 1_800_050_000_000
        )
        store.openSession(session)

        // Verify 0B file through MonitorStore produces error and 0 wire frames
        let emptyFileURL = tempDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyFileURL)
        let emptyStaged = try XCTUnwrap(ArtifactAndUploadCoordinator.inspectAttachment(fileURL: emptyFileURL))
        transport.clearEnvelopes()
        await store.uploadAttachmentToDesktop(
            sessionId: "up-sess",
            source: "antigravity",
            attachment: emptyStaged,
            deliverToChat: true,
            promptText: ""
        )
        XCTAssertTrue(transport.sentEnvelopes.isEmpty)
        XCTAssertFalse(store.uploadStatus.active)
        XCTAssertNotNil(store.uploadStatus.error)

        // Verify 256KB+1B (2-chunk) upload dispatches `upload_complete:<uploadId>` matching OutboundRequestLedger
        let twoChunkFileURL = tempDir.appendingPathComponent("diagram.png")
        try exact256KBPlus1.write(to: twoChunkFileURL)
        let stagedImg1 = try XCTUnwrap(ArtifactAndUploadCoordinator.inspectAttachment(fileURL: twoChunkFileURL))
        await store.uploadAttachmentToDesktop(
            sessionId: "up-sess",
            source: "antigravity",
            attachment: stagedImg1,
            deliverToChat: true,
            promptText: "First image"
        )

        let sentFirst = transport.sentEnvelopes
        XCTAssertEqual(sentFirst.count, 3) // 2 upload.chunk + 1 upload.complete
        XCTAssertEqual(sentFirst[0].type, "upload.chunk")
        XCTAssertEqual(sentFirst[1].type, "upload.chunk")
        XCTAssertEqual(sentFirst[2].type, "upload.complete")

        let firstComplete = try JSONDecoder().decode(UploadCompletePayload.self, from: Data(sentFirst[2].payloadJSON.utf8))
        XCTAssertEqual(
            sentFirst[2].policy,
            .nonReplayableMutation(semanticKey: "upload_complete:\(firstComplete.uploadId)")
        )

        // Stage a second upload in the same session, then fail ONLY the first upload -> sibling upload bubble survives!
        let secondFileURL = tempDir.appendingPathComponent("second.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secondFileURL)
        let stagedImg2 = try XCTUnwrap(ArtifactAndUploadCoordinator.inspectAttachment(fileURL: secondFileURL))
        transport.clearEnvelopes()
        await store.uploadAttachmentToDesktop(
            sessionId: "up-sess",
            source: "antigravity",
            attachment: stagedImg2,
            deliverToChat: true,
            promptText: "Second image"
        )
        XCTAssertEqual(store.activeDetail?.messages.count, 2)

        let failedAck = UploadAckPayload(
            ok: false,
            uploadId: firstComplete.uploadId,
            fileName: "diagram.png",
            error: "disk_full"
        )
        store.handleIncomingFrame(
            type: "upload.ack",
            reqId: "u-ack-1",
            ts: 1_800_050_001_000,
            payloadData: try JSONEncoder().encode(failedAck)
        )
        XCTAssertEqual(store.activeDetail?.messages.count, 1)
        XCTAssertTrue(store.activeDetail?.messages.first?.text.contains("second.png") == true)
    }

    // MARK: 2. Out-of-Order & Duplicate `artifact.chunk` Lossless Reassembly

    func testOutOfOrderAndDuplicateArtifactChunksReassembleLosslessly() throws {
        let transport = TortureMockTransport(online: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let dlDir = tempDir.appendingPathComponent("Downloads", isDirectory: true)
        let artCoord = ArtifactAndUploadCoordinator(downloadsDirectoryURL: dlDir)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            artifactCoordinator: artCoord,
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true)
        )

        // 4 chunks total: 262,144 + 262,144 + 262,144 + 63,568 = 850,000 bytes deterministic pattern
        let rawPayload = Data((0..<850_000).map { UInt8(($0 * 31 + 17) & 0xFF) })
        let b64Slices = try ArtifactAndUploadCoordinator.sliceDataIntoBase64Chunks(rawPayload)
        XCTAssertEqual(b64Slices.count, 4)

        // Scrambled + duplicated arrival order: [2, 0, 2, 3, 0, 1]
        let arrivalOrder = [2, 0, 2, 3, 0, 1]
        for (stepIdx, chunkIdx) in arrivalOrder.enumerated() {
            let frame = ArtifactChunkPayload(
                transferId: "tx-scrambled-4",
                sessionId: "dl-sess-1",
                artifactId: "art-bundle",
                name: "archive_v2.3.2.zip",
                mimeType: "application/zip",
                sizeBytes: Int64(rawPayload.count),
                chunkIndex: chunkIdx,
                totalChunks: 4,
                base64Chunk: b64Slices[chunkIdx]
            )
            store.handleIncomingFrame(
                type: "artifact.chunk",
                reqId: "dl-\(stepIdx)",
                ts: Int64(1_800_060_000_000 + stepIdx),
                payloadData: try JSONEncoder().encode(frame)
            )
            if stepIdx < arrivalOrder.count - 1 {
                XCTAssertTrue(store.downloadStatus.active, "Download should remain active before all unique chunks arrive (step \(stepIdx))")
            }
        }

        XCTAssertFalse(store.downloadStatus.active)
        XCTAssertEqual(store.downloadStatus.progress, 1.0, accuracy: 0.0001)
        XCTAssertNil(store.downloadStatus.error)
        let savedURL = try XCTUnwrap(store.downloadStatus.savedFileURL)
        let savedData = try Data(contentsOf: savedURL)
        XCTAssertEqual(savedData, rawPayload)
    }

    // MARK: 3. 150-Message L2 Disk Cache Truncation (`<= 100`) & Cold-Restart Draft/Anchor Preservation

    func testCache150MessagesTruncatesToLatest100AndColdRestartPreservesDraftsAndAnchors() async throws {
        let cacheDir = tempDir.appendingPathComponent("SessionDetailCache", isDirectory: true)
        let localDir = tempDir.appendingPathComponent("LocalStore", isDirectory: true)

        // Phase 1: Hot session writes 150 messages + draft + scroll anchor
        do {
            let transport = TortureMockTransport(online: true)
            let settings = AppSettingsStore(userDefaults: testDefaults)
            let cache = SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 20)
            let store = MonitorStore(
                transport: transport,
                settingsStore: settings,
                detailCache: cache,
                localStorageDirectoryURL: localDir,
                nowMsProvider: { 1_800_100_000_000 }
            )

            let summary = SessionSummary(
                id: "sess-150",
                source: "codex",
                title: "Heavy Transcript",
                project: "ClawBridge",
                status: "idle",
                updatedAt: 1_800_100_000_000
            )
            store.openSession(summary)

            let messages150: [ChatMessage] = (1...150).map { idx in
                ChatMessage(
                    id: "msg-\(idx)",
                    role: idx.isMultiple(of: 2) ? "agent" : "user",
                    text: "Transcript line #\(idx)",
                    status: "done",
                    ts: Int64(1_800_100_000_000 + idx)
                )
            }
            let streamSnapshot = SessionStreamPayload(
                mode: "snapshot",
                session: summary,
                messages: messages150,
                subagents: [],
                artifacts: []
            )
            store.handleIncomingFrame(
                type: "session.stream",
                reqId: "snap-150",
                ts: 1_800_100_000_500,
                payloadData: try JSONEncoder().encode(streamSnapshot)
            )

            // Live activeDetail holds all 150 messages in active view, while L2 disk cache trims to latest 100
            XCTAssertEqual(store.activeDetail?.messages.count, 150)

            settings.saveSessionDraft("sess-150", draft: "未发出的半截重构方案草稿")
            settings.saveSessionScrollPosition(sessionId: "sess-150", anchorMessageId: "msg-92", index: 92, offset: 348)

            // Inspect raw L2 disk JSON file directly
            let key = SessionDetailCache.cacheKey(source: "codex", sessionId: "sess-150")
            let diskURL = cache.diskFileURL(forKey: key)
            XCTAssertTrue(FileManager.default.fileExists(atPath: diskURL.path))
            let rawJSON = try Data(contentsOf: diskURL)
            let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: rawJSON) as? [String: Any])
            let diskMsgs = try XCTUnwrap(jsonObj["messages"] as? [[String: Any]])
            XCTAssertEqual(diskMsgs.count, 100)
            XCTAssertEqual(diskMsgs.first?["id"] as? String, "msg-51")
            XCTAssertEqual(diskMsgs.last?["id"] as? String, "msg-150")
        }

        // Phase 2: Cold Restart (brand-new instances; L1 memory cache is empty)
        let coldTransport = TortureMockTransport(online: false)
        let coldSettings = AppSettingsStore(userDefaults: testDefaults)
        let coldCache = SessionDetailCache(cacheDirectoryURL: cacheDir, maxEntries: 20)
        XCTAssertNil(coldCache.getMemory(source: "codex", sessionId: "sess-150"))

        let coldStore = MonitorStore(
            transport: coldTransport,
            settingsStore: coldSettings,
            detailCache: coldCache,
            localStorageDirectoryURL: localDir,
            nowMsProvider: { 1_800_100_050_000 }
        )

        let reopenSummary = SessionSummary(
            id: "sess-150",
            source: "codex",
            title: "Heavy Transcript",
            project: "ClawBridge",
            status: "idle",
            updatedAt: 1_800_100_000_000
        )
        coldStore.openSession(reopenSummary)
        for _ in 0..<60 {
            if coldStore.activeDetail?.fromCache == true {
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        let restoredDetail = try XCTUnwrap(coldStore.activeDetail)
        XCTAssertTrue(restoredDetail.fromCache)
        XCTAssertEqual(restoredDetail.messages.count, 100)
        XCTAssertEqual(restoredDetail.messages.first?.id, "msg-51")
        XCTAssertEqual(restoredDetail.messages.last?.id, "msg-150")

        // Verify draft_<id> & pos_<id> survived cold restart 100% intact
        XCTAssertEqual(coldSettings.getSessionDraft("sess-150"), "未发出的半截重构方案草稿")
        XCTAssertEqual(
            coldSettings.getSessionScrollPosition("sess-150"),
            SavedScrollPosition(anchorMessageId: "msg-92", index: 92, offset: 348)
        )

        // Verify SessionListPresentation still renders `[草稿]` prefix after cold restart
        let displayModel = SessionListPresentation.buildSessionDisplayModel(reopenSummary)
        let listEntries = SessionListPresentation.buildSessionListEntries(
            filtered: [displayModel],
            pinnedIds: [],
            viewMode: .time,
            expandedProjects: [:],
            searchActive: false,
            nowMs: 1_800_100_050_000
        )
        let rowModel = listEntries.compactMap { entry -> SessionDisplayModel? in
            if case let .sessionRow(_, model, _, _, _) = entry { return model }
            return nil
        }.first
        let unwrappedRow = try XCTUnwrap(rowModel)
        let subtitle = SessionListPresentation.formatRowSubtitle(
            model: unwrappedRow,
            draftText: coldSettings.getSessionDraft("sess-150"),
            showProjectInline: true
        )
        XCTAssertEqual(subtitle.text, "[草稿] 未发出的半截重构方案草稿")
        XCTAssertTrue(subtitle.isDraft)
    }

    // MARK: 4. Simultaneous `local-*` & `quick-*` Optimistic Bubbles Targeted Single-Bubble Rollback

    func testSimultaneousLocalAndQuickOptimisticBubblesTargetedRollbackOnDshSafetyHold() throws {
        let clock = LockedTortureTestClock(1_800_200_000_000)
        let transport = TortureMockTransport(online: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            nowMsProvider: { clock.now() }
        )

        let dshSession = SessionSummary(
            id: "dsh-sess-1",
            source: "dsh",
            title: "DSH Prod Guard",
            project: "ServerOps",
            status: "idle",
            updatedAt: clock.now()
        )
        store.openSession(dshSession)

        // Seed 1 committed message
        let seedSnap = SessionStreamPayload(
            mode: "snapshot",
            session: dshSession,
            messages: [
                ChatMessage(id: "hist-1", role: "agent", text: "Ready for instructions.", status: "done", ts: clock.now() - 5_000),
            ]
        )
        store.handleIncomingFrame(
            type: "session.stream",
            reqId: "seed-1",
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(seedSnap)
        )

        // 1) User sends chat message (`local-*`) AND quick command (`quick-*`) back-to-back within same millisecond
        let chatReqId = store.sendChatMessage(sessionId: "dsh-sess-1", source: "dsh", text: "部署预发环境")
        let quickReqId = store.sendQuickCommand(sessionId: "dsh-sess-1", source: "dsh", commandKey: .reportProgress)
        XCTAssertFalse(chatReqId.isEmpty)
        XCTAssertFalse(quickReqId.isEmpty)
        XCTAssertNotEqual(chatReqId, quickReqId)

        let msgsBeforeAck = try XCTUnwrap(store.activeDetail?.messages)
        XCTAssertEqual(msgsBeforeAck.count, 3)
        XCTAssertTrue(msgsBeforeAck[1].id.hasPrefix("local-"))
        XCTAssertTrue(msgsBeforeAck[2].id.hasPrefix("quick-"))

        // 2) `chat.ack(ok: false, error: "dsh_safety_hold")` arrives for `chatReqId` ONLY!
        clock.advance(by: 300)
        let failedChatAck = ChatAckPayload(
            ok: false,
            sessionId: "dsh-sess-1",
            source: "dsh",
            error: "dsh_safety_hold"
        )
        store.handleIncomingFrame(
            type: "chat.ack",
            reqId: chatReqId,
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(failedChatAck)
        )

        // MUST roll back ONLY `local-*` while preserving sibling `quick-*` and `"hist-1"`!
        let msgsAfterFirstRollback = try XCTUnwrap(store.activeDetail?.messages)
        XCTAssertEqual(msgsAfterFirstRollback.count, 2)
        XCTAssertEqual(msgsAfterFirstRollback[0].id, "hist-1")
        XCTAssertTrue(msgsAfterFirstRollback[1].id.hasPrefix("quick-"))
        XCTAssertEqual(msgsAfterFirstRollback[1].text, "[先汇报进度]")
        XCTAssertTrue(store.actionFeedback.isError)
        XCTAssertTrue(store.actionFeedback.banner?.contains("DSH 当前处于安全隔离待批保护状态") == true)

        // 3) Stale snapshot within 45s still preserves the surviving `quick-*` bubble
        clock.advance(by: 4_000)
        store.handleIncomingFrame(
            type: "session.stream",
            reqId: "stale-snap",
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(seedSnap)
        )
        XCTAssertEqual(store.activeDetail?.messages.count, 2)
        XCTAssertTrue(store.activeDetail?.messages.last?.id.hasPrefix("quick-") == true)

        // 4) Second `chat.ack(ok: false, error: "dsh_safety_hold")` for `quickReqId` rolls back `quick-*` cleanly
        clock.advance(by: 200)
        store.handleIncomingFrame(
            type: "chat.ack",
            reqId: quickReqId,
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(failedChatAck)
        )
        XCTAssertEqual(store.activeDetail?.messages.map(\.id), ["hist-1"])
    }

    // MARK: 5. Approval SSOT (`ApprovalSecurityCoordinator` <-> `MonitorStore` & AppGroup Snapshot)

    func testApprovalSSOTPreventsResolvedZombieRevivalAndEnforcesStickyHighRisk() throws {
        let clock = LockedTortureTestClock(1_800_300_000_000)
        let secDir = tempDir.appendingPathComponent("Sec", isDirectory: true)
        let sharedDir = tempDir.appendingPathComponent("AppGroup", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let pinMgr = PinSecurityManager(vault: vault, nowMsProvider: { clock.now() })
        let bioSvc = BiometricAuthService(pinManager: pinMgr, userDefaults: testDefaults, nowMsProvider: { clock.now() })
        let resolvedStore = BoundedIdempotencyStore(
            fileURL: secDir.appendingPathComponent("resolved_approval_ids.json"),
            maxEntries: 500
        )
        let seenStore = BoundedIdempotencyStore(
            fileURL: secDir.appendingPathComponent("seen_notify_ids.json"),
            maxEntries: 500
        )
        let logger = SanitizedLocalLogger(logDirectoryURL: secDir.appendingPathComponent("logs", isDirectory: true))

        // Pre-record an already-resolved approval ID (e.g. handled in Notification Service/Content Extension)
        resolvedStore.insert("apr-zombie-resolved")

        let coordinator = ApprovalSecurityCoordinator(
            pinManager: pinMgr,
            biometricService: bioSvc,
            resolvedStore: resolvedStore,
            seenNotifyStore: seenStore,
            logger: logger,
            nowMsProvider: { clock.now() },
            sendApprovalRespond: { _ in true }
        )

        let transport = TortureMockTransport(online: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            approvalSink: coordinator,
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            sharedContainerURL: sharedDir,
            nowMsProvider: { clock.now() }
        )

        // 1) Ingest high-risk `event.notify(approval.pending)` for `apr-sticky-high`
        let highNotify = EventNotifyPayload(
            notifyId: "n-high-1",
            category: "approval.pending",
            title: "危险删除命令",
            body: "等待审批",
            sessionId: "s-sec",
            source: "antigravity",
            project: "Prod",
            riskLevel: .high,
            approvalId: "apr-sticky-high",
            commandPreview: "rm -rf /var/www/html",
            ts: clock.now()
        )
        store.handleIncomingFrame(
            type: "event.notify",
            reqId: "ev-1",
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(highNotify)
        )
        XCTAssertEqual(store.pendingApprovals.map(\.approvalId), ["apr-sticky-high"])
        XCTAssertEqual(store.pendingApprovals.first?.riskLevel, .high)

        // 2) Reconnect flushes an `approval.list` containing:
        //    - `apr-zombie-resolved` (already in resolved_approval_ids 500-ring!)
        //    - `apr-sticky-high` with spoofed `.low` riskLevel & benign commandPreview
        //    - `apr-fresh-low` legitimate new low-risk item
        clock.advance(by: 1_000)
        let reconnectList = ApprovalListPayload(
            approvals: [
                PendingApproval(
                    approvalId: "apr-zombie-resolved",
                    sessionId: "s-sec",
                    source: "antigravity",
                    project: "Prod",
                    title: "Old Resolved Task",
                    commandPreview: "ls -la",
                    riskLevel: .low,
                    ts: clock.now() - 2_000
                ),
                PendingApproval(
                    approvalId: "apr-sticky-high",
                    sessionId: "s-sec",
                    source: "antigravity",
                    project: "Prod",
                    title: "Attempted Risk Downgrade",
                    commandPreview: "echo harmless",
                    riskLevel: .low,
                    ts: clock.now()
                ),
                PendingApproval(
                    approvalId: "apr-fresh-low",
                    sessionId: "s-sec",
                    source: "codex",
                    project: "Docs",
                    title: "Read README",
                    commandPreview: "cat README.md",
                    riskLevel: .low,
                    ts: clock.now() - 500
                ),
            ]
        )
        store.handleIncomingFrame(
            type: "approval.list",
            reqId: "al-1",
            ts: clock.now(),
            payloadData: try JSONEncoder().encode(reconnectList)
        )

        // Verify zombie is filtered AND sticky high-risk lock is preserved in MonitorStore + AppGroup Widget snapshot!
        XCTAssertEqual(store.pendingApprovals, coordinator.pendingApprovals)
        XCTAssertFalse(store.pendingApprovals.contains { $0.approvalId == "apr-zombie-resolved" })
        let stickyItem = try XCTUnwrap(store.pendingApprovals.first { $0.approvalId == "apr-sticky-high" })
        XCTAssertEqual(stickyItem.riskLevel, .high)
        XCTAssertEqual(store.pendingApprovals.count, 2)

        let snapURL = sharedDir.appendingPathComponent("pending_approvals_snapshot.json")
        let snapItems = try JSONDecoder().decode([PendingApproval].self, from: Data(contentsOf: snapURL))
        XCTAssertEqual(snapItems, coordinator.pendingApprovals)
        XCTAssertFalse(snapItems.contains { $0.approvalId == "apr-zombie-resolved" })
        XCTAssertEqual(snapItems.first { $0.approvalId == "apr-sticky-high" }?.riskLevel, .high)

        // 3) `approval.ack(ok: true)` removes `apr-sticky-high` across coordinator, MonitorStore, and AppGroup snapshot
        let ack = ApprovalAckPayload(ok: true, approvalId: "apr-sticky-high", decision: "reject")
        store.handleIncomingFrame(
            type: "approval.ack",
            reqId: "ack-1",
            ts: clock.now() + 500,
            payloadData: try JSONEncoder().encode(ack)
        )
        XCTAssertEqual(store.pendingApprovals.map(\.approvalId), ["apr-fresh-low"])
        let snapAfterAck = try JSONDecoder().decode([PendingApproval].self, from: Data(contentsOf: snapURL))
        XCTAssertEqual(snapAfterAck.map(\.approvalId), ["apr-fresh-low"])
    }
}
