import XCTest
import Foundation
@testable import ClawBridgeCore
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeSecurity

// MARK: - Mock Transport Recording Symbol Manifest & Read-Only Queries

private final class MockSymbolCoreTransport: ConnectionTransportProtocol, @unchecked Sendable {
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

// MARK: - SymbolManifestStore & MonitorStore Symbol Autocomplete XCTest Suite

@MainActor
final class SymbolManifestStoreTests: XCTestCase {
    private var tempDir: URL!
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeSymbolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "test.clawbridge.symbol.\(UUID().uuidString)"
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

    // MARK: 1. Trigger Detection (Start, After Whitespace/Newline vs Mid-Word & URL Rejection)

    func testTriggerDetectionAtStartAfterSpaceAndNewline() throws {
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: ""))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "/swarm", cursorOffset: 0))

        // Bare trigger symbols at start of input
        let bareSlash = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: "/"))
        XCTAssertEqual(bareSlash.kind, .command)
        XCTAssertEqual(bareSlash.query, "")
        XCTAssertEqual(bareSlash.startOffset, 0)
        XCTAssertEqual(bareSlash.endOffset, 1)
        XCTAssertEqual(bareSlash.signature, "0:/:")

        let bareDollar = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: "$"))
        XCTAssertEqual(bareDollar.kind, .skill)
        XCTAssertEqual(bareDollar.query, "")
        XCTAssertEqual(bareDollar.startOffset, 0)
        XCTAssertEqual(bareDollar.endOffset, 1)

        let bareAt = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: "@"))
        XCTAssertEqual(bareAt.kind, .file)
        XCTAssertEqual(bareAt.query, "")
        XCTAssertEqual(bareAt.startOffset, 0)
        XCTAssertEqual(bareAt.endOffset, 1)

        // Prefix query at start of input with exact String.Index replaceRange
        let startCmdText = "/sw"
        let startCmd = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: startCmdText))
        XCTAssertEqual(startCmd.kind, .command)
        XCTAssertEqual(startCmd.query, "sw")
        XCTAssertEqual(startCmd.startOffset, 0)
        XCTAssertEqual(startCmd.endOffset, 3)
        XCTAssertEqual(startCmd.signature, "0:/:sw")
        let replaceRange = try XCTUnwrap(startCmd.replaceRange)
        XCTAssertEqual(String(startCmdText[replaceRange]), "/sw")

        // Trigger after Chinese text + space
        let afterSpaceText = "请帮我 /go"
        let afterSpace = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: afterSpaceText))
        XCTAssertEqual(afterSpace.kind, .command)
        XCTAssertEqual(afterSpace.query, "go")
        XCTAssertEqual(afterSpace.startOffset, 4)
        XCTAssertEqual(afterSpace.endOffset, 7)
        XCTAssertEqual(String(afterSpaceText[afterSpace.range(in: afterSpaceText)]), "/go")

        // Trigger at start of a new line
        let afterNewlineText = "第一行\n$ui-ux"
        let afterNewline = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: afterNewlineText))
        XCTAssertEqual(afterNewline.kind, .skill)
        XCTAssertEqual(afterNewline.query, "ui-ux")
        XCTAssertEqual(afterNewline.startOffset, 4)
        XCTAssertEqual(afterNewline.endOffset, 10)

        // Trigger after tab
        let afterTabText = "\t@bridge/src"
        let afterTab = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: afterTabText))
        XCTAssertEqual(afterTab.kind, .file)
        XCTAssertEqual(afterTab.query, "bridge/src")
        XCTAssertEqual(afterTab.startOffset, 1)
        XCTAssertEqual(afterTab.endOffset, 12)

        // Cursor positioned in the middle of text
        let midCursorText = "prefix /sw suffix"
        let midCursor = try XCTUnwrap(
            SymbolManifestStore.detectActiveSymbolTrigger(in: midCursorText, cursorOffset: 10)
        )
        XCTAssertEqual(midCursor.kind, .command)
        XCTAssertEqual(midCursor.query, "sw")
        XCTAssertEqual(midCursor.startOffset, 7)
        XCTAssertEqual(midCursor.endOffset, 10)

        // Completed token followed by space must dismiss active trigger
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "/swarm "))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "$ui-ux-pro-max "))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "@README.md "))
    }

    func testTriggerDetectionRejectsMidWordUrlsEmailsAndPlainText() throws {
        // Mid-word slashes and URLs must NEVER trigger command autocomplete
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "foo/bar"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "a/swarm"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "https://example.com/swarm"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "http://127.0.0.1:8080/api"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "file:///C:/Users/test"))

        // Emails and mid-word @ / $ must NEVER trigger file/skill autocomplete
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "user@example.com"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "admin@clawbridge"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "price$usd"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "foo$skill"))

        // Plain prose without trigger symbol
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "hello world"))
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: "swarm"))

        // A valid trigger placed after whitespace following a URL MUST still trigger
        let afterUrlText = "参考 https://example.com/docs @README"
        let afterUrl = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: afterUrlText))
        XCTAssertEqual(afterUrl.kind, .file)
        XCTAssertEqual(afterUrl.query, "README")
    }

    // MARK: 2. Prefix Filtering for `/`, `$`, and `@` (Case-Insensitive, Basename Fallback, Empty -> No Match)

    func testPrefixFilteringForCommandsSkillsAndFiles() throws {
        let manifest = SymbolManifestState(
            sessionId: "sess-filter",
            source: "antigravity",
            workspacePath: "C:/work/demo",
            commands: [
                SymbolManifestItem(name: "swarm", description: "多智能体蜂群模式"),
                SymbolManifestItem(name: "goal", description: "目标持续执行"),
                SymbolManifestItem(name: "grill-me", description: "交互式设计对齐"),
                SymbolManifestItem(name: "skills", description: "查看技能清单"),
            ],
            skills: [
                SymbolManifestItem(name: "ui-ux-pro-max", description: "UI/UX 设计规范"),
                SymbolManifestItem(name: "frontend-design", description: "前端美学设计"),
                SymbolManifestItem(name: "run-workflow", description: "动态工作流编排"),
            ],
            files: [
                "README.md",
                "bridge/src/index.mjs",
                "bridge/src/symbol-manifest.mjs",
                "ios/Sources/ClawBridgeCore/SymbolManifestStore.swift",
                "\\docs\\README_EN.md",
                "/leading/slash.txt",
            ],
            fetchedAt: 1_800_000_000_000,
            fromCache: false,
            isDefaultFallback: false
        )

        // 1. Command (`/`) filtering
        let allCommands = SymbolManifestStore.filterCandidates(kind: .command, query: "", manifest: manifest)
        XCTAssertEqual(allCommands.map(\.token), ["/swarm", "/goal", "/grill-me", "/skills"])
        XCTAssertEqual(allCommands.first?.displayName, "/swarm")
        XCTAssertEqual(allCommands.first?.insertText, "/swarm")
        XCTAssertEqual(allCommands.first?.description, "多智能体蜂群模式")

        let swLower = SymbolManifestStore.filterCandidates(kind: .command, query: "sw", manifest: manifest)
        XCTAssertEqual(swLower.map(\.token), ["/swarm"])

        let swUpper = SymbolManifestStore.filterCandidates(kind: .command, query: "SW", manifest: manifest)
        XCTAssertEqual(swUpper.map(\.token), ["/swarm"])

        let noCmdMatch = SymbolManifestStore.filterCandidates(kind: .command, query: "zzz-missing", manifest: manifest)
        XCTAssertTrue(noCmdMatch.isEmpty, "Non-matching command query must return empty list for 无匹配 state")

        // 2. Skill (`$`) filtering
        let allSkills = SymbolManifestStore.filterCandidates(kind: .skill, query: "", manifest: manifest)
        XCTAssertEqual(allSkills.map(\.token), ["$ui-ux-pro-max", "$frontend-design", "$run-workflow"])

        let uiSkills = SymbolManifestStore.filterCandidates(kind: .skill, query: "UI-", manifest: manifest)
        XCTAssertEqual(uiSkills.map(\.token), ["$ui-ux-pro-max"])
        XCTAssertEqual(uiSkills.first?.displayName, "$ui-ux-pro-max")
        XCTAssertEqual(uiSkills.first?.insertText, "$ui-ux-pro-max")

        let emptySkillsManifest = SymbolManifestState(commands: manifest.commands, skills: [], files: [])
        XCTAssertTrue(SymbolManifestStore.filterCandidates(kind: .skill, query: "", manifest: emptySkillsManifest).isEmpty)
        XCTAssertTrue(SymbolManifestStore.filterCandidates(kind: .skill, query: "nonexistent", manifest: manifest).isEmpty)

        // 3. File (`@`) filtering: normalization, direct path prefix, basename fallback, ranking, cap & empty
        let allFiles = SymbolManifestStore.filterCandidates(kind: .file, query: "", manifest: manifest)
        XCTAssertEqual(
            allFiles.map(\.displayName),
            [
                "README.md",
                "bridge/src/index.mjs",
                "bridge/src/symbol-manifest.mjs",
                "ios/Sources/ClawBridgeCore/SymbolManifestStore.swift",
                "docs/README_EN.md",
                "leading/slash.txt",
            ]
        )
        XCTAssertEqual(allFiles[1].token, "@bridge/src/index.mjs")
        XCTAssertEqual(allFiles[1].insertText, "@bridge/src/index.mjs")
        XCTAssertEqual(allFiles[1].description, "")

        let bridgePrefix = SymbolManifestStore.filterCandidates(kind: .file, query: "bridge/src", manifest: manifest)
        XCTAssertEqual(bridgePrefix.map(\.displayName), ["bridge/src/index.mjs", "bridge/src/symbol-manifest.mjs"])

        // Windows backslash typed in `@` query normalizes identically
        let backslashQuery = SymbolManifestStore.filterCandidates(kind: .file, query: "bridge\\src", manifest: manifest)
        XCTAssertEqual(backslashQuery.map(\.displayName), ["bridge/src/index.mjs", "bridge/src/symbol-manifest.mjs"])

        // Basename prefix match when user types filename directly without `/`
        let basenameMatch = SymbolManifestStore.filterCandidates(kind: .file, query: "SymbolManifest", manifest: manifest)
        XCTAssertEqual(basenameMatch.map(\.displayName), ["ios/Sources/ClawBridgeCore/SymbolManifestStore.swift"])

        // Direct path prefix (`README.md`) precedes basename fallback (`docs/README_EN.md`)
        let readmeMatches = SymbolManifestStore.filterCandidates(kind: .file, query: "README", manifest: manifest)
        XCTAssertEqual(readmeMatches.map(\.displayName), ["README.md", "docs/README_EN.md"])

        // Respects `maxFileItems` limit
        let cappedFiles = SymbolManifestStore.filterCandidates(kind: .file, query: "", manifest: manifest, maxFileItems: 2)
        XCTAssertEqual(cappedFiles.count, 2)

        // Unmatched file returns empty list
        XCTAssertTrue(SymbolManifestStore.filterCandidates(kind: .file, query: "not_found.xyz", manifest: manifest).isEmpty)

        // ActiveSymbolQuery overload matches kind/query overload
        let activeQuery = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: "/sw"))
        XCTAssertEqual(
            SymbolManifestStore.filterCandidates(for: activeQuery, manifest: manifest),
            swLower
        )
    }

    // MARK: 3. Chained Token Insertion (`/swarm` + `/goal` + `$skill` + `@file`) with Trailing Spaces

    func testChainedTokenInsertionWithTrailingSpacesAndAntiDoubleSpace() throws {
        let manifest = SymbolManifestState(
            commands: SymbolManifestStore.defaultBuiltinCommands,
            skills: [
                SymbolManifestItem(name: "ui-ux-pro-max", description: "UI 设计"),
                SymbolManifestItem(name: "frontend-design", description: "前端设计"),
            ],
            files: ["bridge/src/index.mjs", "ios/Package.swift"],
            fetchedAt: 1_800_000_000_000,
            fromCache: false,
            isDefaultFallback: false
        )

        // Step 1: `/sw` -> `/swarm `
        var text = "/sw"
        var cursor = text.count
        let q1 = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: text, cursorOffset: cursor))
        let c1 = try XCTUnwrap(SymbolManifestStore.filterCandidates(for: q1, manifest: manifest).first)
        XCTAssertEqual(c1.token, "/swarm")
        let r1 = SymbolManifestStore.applyCandidateInsertion(text: text, query: q1, candidate: c1)
        XCTAssertEqual(r1.text, "/swarm ")
        XCTAssertEqual(r1.cursorOffset, 7)
        XCTAssertNil(SymbolManifestStore.detectActiveSymbolTrigger(in: r1.text, cursorOffset: r1.cursorOffset))

        // Step 2: Chain `/go` -> `/swarm /goal `
        text = r1.text + "/go"
        cursor = text.count
        let q2 = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: text, cursorOffset: cursor))
        let c2 = try XCTUnwrap(SymbolManifestStore.filterCandidates(for: q2, manifest: manifest).first)
        XCTAssertEqual(c2.token, "/goal")
        let r2 = SymbolManifestStore.applyCandidateInsertion(text: text, query: q2, candidate: c2)
        XCTAssertEqual(r2.text, "/swarm /goal ")
        XCTAssertEqual(r2.cursorOffset, 13)

        // Step 3: Chain `$ui` -> `/swarm /goal $ui-ux-pro-max `
        text = r2.text + "$ui"
        cursor = text.count
        let q3 = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: text, cursorOffset: cursor))
        let c3 = try XCTUnwrap(SymbolManifestStore.filterCandidates(for: q3, manifest: manifest).first)
        XCTAssertEqual(c3.token, "$ui-ux-pro-max")
        let r3 = SymbolManifestStore.applyCandidateInsertion(text: text, query: q3, candidate: c3)
        XCTAssertEqual(r3.text, "/swarm /goal $ui-ux-pro-max ")
        XCTAssertEqual(r3.cursorOffset, 28)

        // Step 4: Chain `@index` -> `/swarm /goal $ui-ux-pro-max @bridge/src/index.mjs `
        text = r3.text + "@index"
        cursor = text.count
        let q4 = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: text, cursorOffset: cursor))
        let c4 = try XCTUnwrap(SymbolManifestStore.filterCandidates(for: q4, manifest: manifest).first)
        XCTAssertEqual(c4.token, "@bridge/src/index.mjs")
        let r4 = SymbolManifestStore.applyCandidateInsertion(text: text, query: q4, candidate: c4)
        XCTAssertEqual(r4.text, "/swarm /goal $ui-ux-pro-max @bridge/src/index.mjs ")
        XCTAssertEqual(r4.cursorOffset, 50)

        // Step 5: Anti-double-space when inserting mid-sentence immediately before an existing space
        let midText = "请 /sw 检查代码"
        let midQuery = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: midText, cursorOffset: 5))
        let midResult = SymbolManifestStore.applyCandidateInsertion(text: midText, query: midQuery, candidate: c1)
        XCTAssertEqual(midResult.text, "请 /swarm 检查代码")
        XCTAssertEqual(midResult.cursorOffset, 9)

        // Step 6: Mid-text before newline keeps newline intact
        let nlText = "/sw\n下一行"
        let nlQuery = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: nlText, cursorOffset: 3))
        let nlResult = SymbolManifestStore.applyCandidateInsertion(text: nlText, query: nlQuery, candidate: c1)
        XCTAssertEqual(nlResult.text, "/swarm \n下一行")
        XCTAssertEqual(nlResult.cursorOffset, 7)
    }

    // MARK: 4. Disk Cache Persistence, Offline Built-In Default Fallback & 3-Tier Precedence

    func testDiskCachePersistenceOfflineDefaultFallbackAndPrecedence() {
        let fixedNow: Int64 = 1_800_000_123_000
        let store1 = SymbolManifestStore(userDefaults: testDefaults, nowMsProvider: { fixedNow })

        // Unrelated UserDefaults key must never be affected by clearAllForTesting()
        testDefaults.set("keep-me", forKey: "unrelated_app_setting")

        // 1. Fresh offline resolve returns built-in 15 default commands
        let offlineFallback = store1.resolve(
            sessionId: "sess-offline-1",
            source: "antigravity",
            workspacePath: "C:\\Users\\Dev\\ProjectA"
        )
        XCTAssertTrue(offlineFallback.isDefaultFallback)
        XCTAssertFalse(offlineFallback.fromCache)
        XCTAssertEqual(offlineFallback.commands.count, SymbolManifestStore.defaultBuiltinCommands.count)
        let defaultNames = Set(offlineFallback.commands.map(\.name))
        for required in ["swarm", "goal", "usage", "mcp", "skills", "plugin", "learn", "plan", "grill-me"] {
            XCTAssertTrue(defaultNames.contains(required), "Missing offline default command: \(required)")
        }
        XCTAssertTrue(offlineFallback.skills.isEmpty)
        XCTAssertTrue(offlineFallback.files.isEmpty)

        // 2. Save live server manifest (with dirty leading prefixes, duplicates, and Windows backslashes)
        let liveInput = SymbolManifestState(
            sessionId: "sess-offline-1",
            source: "Antigravity",
            workspacePath: "C:\\Users\\Dev\\ProjectA\\",
            commands: [
                SymbolManifestItem(name: "/swarm", description: "  蜂群模式  "),
                SymbolManifestItem(name: "SWARM", description: "duplicate ignored"),
                SymbolManifestItem(name: "goal", description: "目标模式"),
                SymbolManifestItem(name: "  ", description: "blank ignored"),
            ],
            skills: [
                SymbolManifestItem(name: "$ui-ux-pro-max", description: "UI 规范"),
                SymbolManifestItem(name: "geo-sleuth", description: "照片定位"),
            ],
            files: [
                "\\ios\\Package.swift",
                "bridge\\src\\index.mjs",
                "bridge/src/index.mjs", // duplicate after normalization
                "   ",
            ],
            fetchedAt: 0,
            fromCache: true,
            isDefaultFallback: true
        )
        let savedLive = store1.saveFromServer(liveInput)
        XCTAssertFalse(savedLive.fromCache)
        XCTAssertFalse(savedLive.isDefaultFallback)
        XCTAssertEqual(savedLive.source, "antigravity")
        XCTAssertEqual(savedLive.fetchedAt, fixedNow)
        XCTAssertEqual(savedLive.commands.map(\.name), ["swarm", "goal"])
        XCTAssertEqual(savedLive.commands.first?.description, "蜂群模式")
        XCTAssertEqual(savedLive.skills.map(\.name), ["ui-ux-pro-max", "geo-sleuth"])
        XCTAssertEqual(savedLive.files, ["ios/Package.swift", "bridge/src/index.mjs"])

        // 3. Cold-restart store reads persisted UserDefaults cache (matching normalized workspace path)
        let store2 = SymbolManifestStore(userDefaults: testDefaults, nowMsProvider: { fixedNow + 5_000 })
        let restoredByWorkspace = store2.resolve(
            sessionId: "sess-new-same-ws",
            source: "antigravity",
            workspacePath: "c:/users/dev/projecta"
        )
        XCTAssertTrue(restoredByWorkspace.fromCache)
        XCTAssertFalse(restoredByWorkspace.isDefaultFallback)
        XCTAssertEqual(restoredByWorkspace.commands.map(\.name), ["swarm", "goal"])
        XCTAssertEqual(restoredByWorkspace.skills.map(\.name), ["ui-ux-pro-max", "geo-sleuth"])
        XCTAssertEqual(restoredByWorkspace.files, ["ios/Package.swift", "bridge/src/index.mjs"])

        // Session-id fallback when workspacePath is omitted
        let restoredBySession = store2.resolve(
            sessionId: "sess-offline-1",
            source: "antigravity",
            workspacePath: ""
        )
        XCTAssertTrue(restoredBySession.fromCache)
        XCTAssertEqual(restoredBySession.files, ["ios/Package.swift", "bridge/src/index.mjs"])

        // Global latest catalog fallback when opening an uncached engine source (`codex`)
        let restoredOtherSource = store2.resolve(
            sessionId: "sess-codex-1",
            source: "codex",
            workspacePath: "C:/other/ws"
        )
        XCTAssertTrue(restoredOtherSource.fromCache)
        XCTAssertFalse(restoredOtherSource.isDefaultFallback)
        XCTAssertEqual(restoredOtherSource.commands.map(\.name), ["swarm", "goal"])
        XCTAssertTrue(restoredOtherSource.files.isEmpty)

        // 4. 3-tier `resolveEffective` precedence: live > cache > default (with session isolation)
        let effectiveLive = store2.resolveEffective(
            liveManifest: savedLive,
            sessionId: "sess-offline-1",
            source: "antigravity",
            workspacePath: "c:/users/dev/projecta"
        )
        XCTAssertFalse(effectiveLive.fromCache)
        XCTAssertEqual(effectiveLive.sessionId, "sess-offline-1")

        let effectiveMismatch = store2.resolveEffective(
            liveManifest: savedLive,
            sessionId: "sess-different",
            source: "antigravity",
            workspacePath: "c:/users/dev/projecta"
        )
        XCTAssertTrue(effectiveMismatch.fromCache, "Foreign live session manifest must fall back to resolved cache")
        XCTAssertEqual(effectiveMismatch.sessionId, "sess-different")

        // 5. Server manifest with empty commands safely keeps built-in defaults
        let emptyCommandsSaved = store2.saveFromServer(
            SymbolManifestState(sessionId: "sess-empty-cmd", source: "dsh", commands: [], skills: [], files: ["a.swift"])
        )
        XCTAssertEqual(emptyCommandsSaved.commands.count, SymbolManifestStore.defaultBuiltinCommands.count)
        XCTAssertEqual(emptyCommandsSaved.files, ["a.swift"])

        // 6. `clearAllForTesting()` clears only symbol manifest keys & returns to default fallback
        store2.clearAllForTesting()
        XCTAssertEqual(testDefaults.string(forKey: "unrelated_app_setting"), "keep-me")
        let afterClear = store2.resolve(sessionId: "sess-offline-1", source: "antigravity", workspacePath: "c:/users/dev/projecta")
        XCTAssertTrue(afterClear.isDefaultFallback)
        XCTAssertFalse(afterClear.fromCache)

        // 7. Corrupted cache JSON never crashes and safely returns built-in default commands
        testDefaults.set(Data("{ broken json".utf8), forKey: "clawbridge_symbol_manifest_v1_catalog_antigravity")
        testDefaults.set(Data("{ broken files".utf8), forKey: "clawbridge_symbol_manifest_v1_files_ws:c:/corrupt")
        let store3 = SymbolManifestStore(userDefaults: testDefaults)
        let corruptResolved = store3.resolve(sessionId: "sess-corrupt", source: "antigravity", workspacePath: "c:/corrupt")
        XCTAssertTrue(corruptResolved.isDefaultFallback)
        XCTAssertEqual(corruptResolved.commands.count, SymbolManifestStore.defaultBuiltinCommands.count)
    }

    // MARK: 5. MonitorStore Handling `symbol.manifest.data`, Open-Session Refresh & Lazy Workspace Refetch

    func testMonitorStoreSymbolManifestDataOpenSessionRefreshAndLazyWorkspaceRefetch() throws {
        let nowMs: Int64 = 1_800_000_500_000
        let transport = MockSymbolCoreTransport(initialOnline: true)
        let settings = AppSettingsStore(userDefaults: testDefaults)
        let symbolStore = SymbolManifestStore(userDefaults: testDefaults, nowMsProvider: { nowMs })
        let store = MonitorStore(
            transport: transport,
            settingsStore: settings,
            detailCache: SessionDetailCache(
                cacheDirectoryURL: tempDir.appendingPathComponent("DetailCache", isDirectory: true),
                maxEntries: 10
            ),
            localStorageDirectoryURL: tempDir.appendingPathComponent("Local", isDirectory: true),
            nowMsProvider: { nowMs },
            symbolManifestStore: symbolStore
        )

        // 1. Opening a session immediately hydrates offline default commands and dispatches read-only `symbol.manifest.get`
        transport.clearRecordedEnvelopes()
        let sessionSummary = SessionSummary(
            id: "sess-sym-1",
            source: "codex",
            title: "符号补全联调",
            project: "ClawBridge",
            workspacePath: "",
            status: "done",
            updatedAt: nowMs
        )
        store.openSession(sessionSummary)

        XCTAssertTrue(store.symbolManifest.isDefaultFallback)
        XCTAssertEqual(store.symbolManifest.sessionId, "sess-sym-1")
        XCTAssertEqual(store.symbolManifest.source, "codex")
        XCTAssertEqual(store.symbolManifest.commands.count, SymbolManifestStore.defaultBuiltinCommands.count)

        let openManifestFrames = transport.sentEnvelopes.filter {
            $0.type == ProtocolMessageType.symbolManifestGet.rawValue
        }
        XCTAssertEqual(openManifestFrames.count, 1)
        let openReqEnvelope = try XCTUnwrap(openManifestFrames.first)
        XCTAssertEqual(openReqEnvelope.policy, .readOnlyQuery)
        let decodedOpenReq = try JSONDecoder().decode(
            SymbolManifestGetPayload.self,
            from: Data(openReqEnvelope.payloadJSON.utf8)
        )
        XCTAssertEqual(decodedOpenReq.sessionId, "sess-sym-1")
        XCTAssertEqual(decodedOpenReq.source, "codex")
        XCTAssertNil(decodedOpenReq.workspacePath)

        // 2. Snapshot arriving with newly discovered `workspacePath` triggers lazy `symbol.manifest.get` refetch
        transport.clearRecordedEnvelopes()
        let snapshotWithWorkspace = SessionStreamPayload(
            ok: true,
            mode: "snapshot",
            session: SessionSummary(
                id: "sess-sym-1",
                source: "codex",
                title: "符号补全联调",
                project: "ClawBridge",
                workspacePath: "C:/work/clawbridge",
                status: "done",
                updatedAt: nowMs + 100
            ),
            messages: [
                ChatMessage(id: "m-1", role: "user", text: "你好", status: "done", ts: nowMs + 100),
            ],
            ts: nowMs + 100
        )
        store.handleIncomingFrame(
            type: ProtocolMessageType.sessionStream.rawValue,
            reqId: "stream-1",
            ts: nowMs + 100,
            payloadData: try JSONEncoder().encode(snapshotWithWorkspace)
        )

        let lazyManifestFrames = transport.sentEnvelopes.filter {
            $0.type == ProtocolMessageType.symbolManifestGet.rawValue
        }
        XCTAssertEqual(lazyManifestFrames.count, 1)
        let lazyEnvelope = try XCTUnwrap(lazyManifestFrames.first)
        let decodedLazyReq = try JSONDecoder().decode(
            SymbolManifestGetPayload.self,
            from: Data(lazyEnvelope.payloadJSON.utf8)
        )
        XCTAssertEqual(decodedLazyReq.workspacePath, "C:/work/clawbridge")

        // 3. Inbound `symbol.manifest.data` updates `symbolManifest`, `activeSymbolManifest`, and persists to disk cache
        let manifestPayload = SymbolManifestDataPayload(
            ok: true,
            sessionId: "sess-sym-1",
            source: "codex",
            workspacePath: "C:/work/clawbridge",
            fetchedAt: nowMs + 200,
            commands: [
                SymbolCandidateEntry(name: "swarm", description: "蜂群模式"),
                SymbolCandidateEntry(name: "goal", description: "目标模式"),
                SymbolCandidateEntry(name: "plan", description: "规划模式"),
            ],
            skills: [
                SymbolCandidateEntry(name: "ui-ux-pro-max", description: "UI 设计系统"),
            ],
            files: [
                "ios/Package.swift",
                "bridge/src/symbol-manifest.mjs",
            ]
        )
        store.handleIncomingFrame(
            type: ProtocolMessageType.symbolManifestData.rawValue,
            reqId: "sym-1",
            ts: nowMs + 200,
            payloadData: try JSONEncoder().encode(manifestPayload)
        )

        XCTAssertFalse(store.symbolManifest.fromCache)
        XCTAssertFalse(store.symbolManifest.isDefaultFallback)
        XCTAssertEqual(store.symbolManifest, store.activeSymbolManifest)
        XCTAssertEqual(store.symbolManifest.workspacePath, "C:/work/clawbridge")
        XCTAssertEqual(store.symbolManifest.commands.map(\.name), ["swarm", "goal", "plan"])
        XCTAssertEqual(store.symbolManifest.skills.map(\.name), ["ui-ux-pro-max"])
        XCTAssertEqual(store.symbolManifest.files, ["ios/Package.swift", "bridge/src/symbol-manifest.mjs"])

        // Verify disk persistence via a brand-new SymbolManifestStore instance
        let coldStore = SymbolManifestStore(userDefaults: testDefaults)
        let persisted = coldStore.resolve(
            sessionId: "sess-sym-1",
            source: "codex",
            workspacePath: "C:/work/clawbridge"
        )
        XCTAssertTrue(persisted.fromCache)
        XCTAssertEqual(persisted.skills.map(\.name), ["ui-ux-pro-max"])
        XCTAssertEqual(persisted.files, ["ios/Package.swift", "bridge/src/symbol-manifest.mjs"])

        // 4. `symbol.manifest.data { ok: false }` must NOT clobber current valid manifest
        let failedPayload = SymbolManifestDataPayload(
            ok: false,
            sessionId: "sess-sym-1",
            source: "codex",
            error: "workspace unreadable"
        )
        store.handleIncomingFrame(
            type: ProtocolMessageType.symbolManifestData.rawValue,
            reqId: "sym-fail",
            ts: nowMs + 300,
            payloadData: try JSONEncoder().encode(failedPayload)
        )
        XCTAssertEqual(store.symbolManifest.commands.map(\.name), ["swarm", "goal", "plan"])

        // 5. Foreign session `symbol.manifest.data` caches for that session without overwriting active session's state
        let foreignPayload = SymbolManifestDataPayload(
            ok: true,
            sessionId: "sess-foreign-99",
            source: "dsh",
            workspacePath: "C:/work/other",
            fetchedAt: nowMs + 400,
            commands: [SymbolCandidateEntry(name: "usage", description: "配额查询")],
            skills: [],
            files: ["other.txt"]
        )
        store.handleIncomingFrame(
            type: ProtocolMessageType.symbolManifestData.rawValue,
            reqId: "sym-foreign",
            ts: nowMs + 400,
            payloadData: try JSONEncoder().encode(foreignPayload)
        )
        XCTAssertEqual(store.symbolManifest.sessionId, "sess-sym-1")
        XCTAssertEqual(store.symbolManifest.files, ["ios/Package.swift", "bridge/src/symbol-manifest.mjs"])
        XCTAssertEqual(
            coldStore.resolve(sessionId: "sess-foreign-99", source: "dsh", workspacePath: "C:/work/other").files,
            ["other.txt"]
        )

        // 6. Manual `refreshCurrentSessionSymbolManifest(force: true)` dispatches read-only `symbol.manifest.get`
        transport.clearRecordedEnvelopes()
        XCTAssertTrue(store.refreshCurrentSessionSymbolManifest(force: true))
        let manualFrames = transport.sentEnvelopes.filter {
            $0.type == ProtocolMessageType.symbolManifestGet.rawValue
        }
        XCTAssertEqual(manualFrames.count, 1)
        XCTAssertEqual(manualFrames.first?.policy, .readOnlyQuery)

        // 7. Reconnect `syncAllReadOnlyOnOnline()` refreshes open session's symbol manifest strictly as `.readOnlyQuery`
        transport.clearRecordedEnvelopes()
        store.syncAllReadOnlyOnOnline()
        let syncFrames = transport.sentEnvelopes
        XCTAssertTrue(syncFrames.contains { $0.type == ProtocolMessageType.symbolManifestGet.rawValue })
        XCTAssertTrue(syncFrames.allSatisfy { $0.policy == .readOnlyQuery })
    }
}
