import Foundation
import Combine
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeSecurity

// MARK: - Approval Coordinator Forwarding Contract

@MainActor public protocol ApprovalEventForwarding: AnyObject {
    var pendingApprovals: [PendingApproval] { get }
    func ingestApprovalListPayload(_ payload: ApprovalListPayload)
    func ingestSingleApproval(_ rawItem: PendingApproval)
    func ingestEventNotify(_ notify: EventNotifyPayload)
    func handleApprovalAck(_ ack: ApprovalAckPayload)
}

extension ApprovalSecurityCoordinator: ApprovalEventForwarding {}

// MARK: - MonitorStore (1:1 Swift Port of Android MonitorRepository.kt)

/// Central `@MainActor` business state store driving Home Quotas, Sessions Center, Session Detail,
/// Real-Time Metrics, Artifact Preview, 256KB Chunked Transfers, and Desktop Project Creation.
///
/// Key Guarantees:
/// - **Zero Non-Idempotent Replay on Reconnect**: Online/resume sync exclusively dispatches `.readOnlyQuery` frames.
/// - **45s Optimistic User Bubble Guard**: Protects `local-*`, `quick-*`, and `local-up-*` bubbles from transient snapshot lag,
///   and rolls back immediately on `chat.ack { ok: false }` or `upload.ack { ok: false }`.
/// - **6s `pendingModelSwitch` Guard**: Prevents in-flight stale `session.stream` snapshots from reverting model selection.
/// - **L1 `NSCache` + L2 Disk Instant Open**: `0ms` memory render + `~2ms` disk fallback while live stream syncs in background.
@MainActor
public final class MonitorStore: ObservableObject {
    // Four-Card Quota Dashboard (Codex OpenAI, DSH Balance/SafetyGate, Antigravity Gemini, Claude/GPT)
    @Published public private(set) var quotaState: QuotaDashboardState = QuotaDashboardState()

    // Three-Engine Sessions & Model Catalogs (`antigravity` / `codex` / `dsh`)
    @Published public private(set) var sessions: [SessionSummary] = []
    @Published public private(set) var cdpNote: String = ""
    @Published public private(set) var antigravityModels: [ModelOption] = []
    @Published public private(set) var codexModels: [ModelOption] = []
    @Published public private(set) var dshModels: [ModelOption] = []

    // Active Open Session Detail, Per-Session Isolated Metrics, Symbol Manifest & Transient 3s Action Banner
    @Published public private(set) var activeDetail: SessionDetailState? = nil
    @Published public private(set) var activeMetrics: SessionMetricsState? = nil
    @Published public private(set) var symbolManifest: SymbolManifestState = SymbolManifestState()
    @Published public private(set) var actionFeedback: ActionFeedbackState = ActionFeedbackState()

    /// Android-aligned read-only alias for `symbolManifest` (`MonitorRepository.activeSymbolManifest`).
    public var activeSymbolManifest: SymbolManifestState { symbolManifest }

    // Artifact Preview & Bidirectional 256KB Chunked Transfer States
    @Published public private(set) var previewState: ArtifactPreviewState? = nil
    @Published public private(set) var downloadStatus: DownloadStatusState = DownloadStatusState()
    @Published public private(set) var uploadStatus: UploadStatusState = UploadStatusState()
    @Published public private(set) var hasInFlightTransfers: Bool = false

    // Desktop Workspace Config & Mobile Project Creation
    @Published public private(set) var workspaceConfig: WorkspaceConfigState = WorkspaceConfigState()
    @Published public private(set) var projectCreation: ProjectCreationState = ProjectCreationState()

    // Mirrored Pending Approvals & DeepLink Approval Prompt (Synchronized with ApprovalSecurityCoordinator)
    @Published public private(set) var pendingApprovals: [PendingApproval] = []
    @Published public private(set) var deepLinkApprovalPrompt: (approvalId: String, riskLevel: String, action: String)? = nil

    public let transport: any ConnectionTransportProtocol
    public let settingsStore: AppSettingsStore
    public let detailCache: SessionDetailCache
    public let artifactCoordinator: ArtifactAndUploadCoordinator
    public let symbolManifestStore: SymbolManifestStore
    public weak var approvalSink: (any ApprovalEventForwarding)?

    public let localStorageDirectoryURL: URL
    public let sharedContainerURL: URL?

    private let nowMsProvider: @Sendable () -> Int64
    private let uploadChunkDelayNanoseconds: UInt64
    private var feedbackSeq: Int64 = 1
    private var inFlightUploadCount: Int = 0

    private struct PendingModelSwitch {
        let sessionId: String
        let source: String
        let modelId: String
        let modelLabel: String
        let expiresAtMs: Int64
    }

    private struct TrackedOptimisticBubble {
        let reqId: String
        let bubbleId: String
        let sessionId: String
        let sentText: String
    }

    private final class StreamTaskBag: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [Task<Void, Never>] = []

        func store(_ newTasks: [Task<Void, Never>]) {
            lock.lock()
            let previous = tasks
            tasks = newTasks
            lock.unlock()
            for task in previous {
                task.cancel()
            }
        }

        func cancelAll() {
            lock.lock()
            let active = tasks
            tasks.removeAll()
            lock.unlock()
            for task in active {
                task.cancel()
            }
        }
    }

    private var pendingModelSwitch: PendingModelSwitch? = nil
    private var optimisticBubbleByReqId: [String: TrackedOptimisticBubble] = [:]
    private var pendingOptimisticOrder: [TrackedOptimisticBubble] = []
    private var optimisticUploadBubbleByUploadId: [String: String] = [:]
    private var metricsCache: [String: SessionMetricsState] = [:]
    private let streamTaskBag = StreamTaskBag()
    private let jsonDecoder = JSONDecoder()
    private let jsonEncoder = JSONEncoder()

    public init(
        transport: any ConnectionTransportProtocol,
        settingsStore: AppSettingsStore,
        detailCache: SessionDetailCache = SessionDetailCache(maxEntries: 20),
        artifactCoordinator: ArtifactAndUploadCoordinator = ArtifactAndUploadCoordinator(),
        approvalSink: (any ApprovalEventForwarding)? = nil,
        localStorageDirectoryURL: URL? = nil,
        sharedContainerURL: URL? = nil,
        uploadChunkDelayNanoseconds: UInt64 = 8_000_000,
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        symbolManifestStore: SymbolManifestStore? = nil
    ) {
        self.transport = transport
        self.settingsStore = settingsStore
        self.detailCache = detailCache
        self.artifactCoordinator = artifactCoordinator
        self.symbolManifestStore = symbolManifestStore
            ?? SymbolManifestStore(userDefaults: settingsStore.userDefaults, nowMsProvider: nowMsProvider)
        self.approvalSink = approvalSink
        self.uploadChunkDelayNanoseconds = uploadChunkDelayNanoseconds
        self.nowMsProvider = nowMsProvider

        if let localStorageDirectoryURL {
            self.localStorageDirectoryURL = localStorageDirectoryURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.localStorageDirectoryURL = base.appendingPathComponent("ClawBridgeCore", isDirectory: true)
        }

        if let sharedContainerURL {
            self.sharedContainerURL = sharedContainerURL
        } else {
            self.sharedContainerURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: ProtocolConstants.appGroupIdentifier
            )
        }

        loadRecentSessionsFromDisk()
        loadWorkspaceConfigFromDisk()
        attachTransportStreams()
    }

    deinit {
        streamTaskBag.cancelAll()
    }

    private func nextSeq() -> Int64 {
        feedbackSeq += 1
        return feedbackSeq
    }

    // MARK: - Transport Observation & Read-Only Auto-Sync

    private func attachTransportStreams() {
        let framesStream = transport.incomingFrames
        let uiStream = transport.uiStateStream
        let recoveryStream = transport.recoveryEvents
        let initialOnline = transport.currentUiState.paired && transport.currentUiState.desktopOnline

        let framesTask = Task { @MainActor [weak self] in
            for await frame in framesStream {
                guard let self, !Task.isCancelled else { break }
                self.handleIncomingFrame(
                    type: frame.type,
                    reqId: frame.reqId,
                    ts: frame.ts,
                    payloadData: frame.payloadData
                )
            }
        }

        let onlineTask = Task { @MainActor [weak self] in
            var wasOnline = initialOnline
            if wasOnline {
                self?.syncAllReadOnlyOnOnline()
            }
            for await state in uiStream {
                guard let self, !Task.isCancelled else { break }
                let nowOnline = state.paired && state.desktopOnline
                if nowOnline && !wasOnline {
                    self.syncAllReadOnlyOnOnline()
                }
                wasOnline = nowOnline
            }
        }

        let recoveryTask = Task { @MainActor [weak self] in
            for await event in recoveryStream {
                guard let self, !Task.isCancelled else { break }
                let st = self.transport.currentUiState
                if st.paired && st.desktopOnline {
                    self.syncAllReadOnlyOnOnline(
                        fallbackSessionId: event.lastOpenSessionId,
                        fallbackSource: event.lastOpenSessionSource
                    )
                }
            }
        }

        streamTaskBag.store([framesTask, onlineTask, recoveryTask])
    }

    /// Triggered on desktop-online rising edge and foreground/network recovery.
    /// Alignment Spec v1.1 §3.4 #7: Dispatches ONLY read-only state queries — NEVER replays mutations!
    public func syncAllReadOnlyOnOnline(
        fallbackSessionId: String? = nil,
        fallbackSource: String? = nil
    ) {
        refreshQuota(force: false)
        refreshSessions()
        refreshModels(force: false)
        refreshApprovals()
        requestProjectsConfig()

        if let open = activeDetail?.session {
            sendReadOnlyEnvelope(
                type: .sessionOpen,
                payload: SessionOpenPayload(sessionId: open.id, source: open.source)
            )
            requestMetricsSnapshot(sessionId: open.id, source: open.source)
            requestSymbolManifest(
                sessionId: open.id,
                source: open.source,
                workspacePath: open.workspacePath,
                force: false
            )
        } else if let sid = fallbackSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sid.isEmpty {
            let src = (fallbackSource?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? EngineSource.antigravity.rawValue
            openSessionById(sid, source: src)
        }
    }

    // MARK: - Read-Only Query Commands

    public func refreshQuota(force: Bool = true) {
        sendReadOnlyEnvelope(type: .quotaGet, payload: QuotaGetPayload(force: force))
    }

    public func refreshSessions() {
        sendReadOnlyEmptyEnvelope(type: .sessionListGet)
    }

    public func refreshApprovals() {
        sendReadOnlyEmptyEnvelope(type: .approvalListGet)
    }

    public func refreshModels(force: Bool = false) {
        sendReadOnlyEnvelope(type: .modelListGet, payload: ModelListGetPayload(force: force))
    }

    public func requestProjectsConfig() {
        sendReadOnlyEmptyEnvelope(type: .projectsConfigGet)
    }

    public func requestMetricsSnapshot(sessionId: String, source: String) {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        sendReadOnlyEnvelope(
            type: .metricsGet,
            payload: MetricsGetPayload(sessionId: cleanId, source: source)
        )
    }

    /// Requests the live desktop symbol manifest (`/` commands, `$` skills, `@` workspace files)
    /// over `.symbolManifestGet` (read-only query). Automatically resolves `workspacePath` from
    /// the open session or session list when omitted, and hydrates cached/default commands if needed.
    @discardableResult
    public func requestSymbolManifest(
        sessionId: String,
        source: String,
        workspacePath: String = "",
        force: Bool = false
    ) -> Bool {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSource = trimmedSource.isEmpty ? EngineSource.antigravity.rawValue : trimmedSource

        let trimmedWs = workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedWorkspace: String
        if !trimmedWs.isEmpty {
            resolvedWorkspace = trimmedWs
        } else if let active = activeDetail?.session,
                  !cleanId.isEmpty,
                  active.id == cleanId,
                  !active.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedWorkspace = active.workspacePath
        } else if !cleanId.isEmpty,
                  let listed = sessions.first(where: { $0.id == cleanId }),
                  !listed.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedWorkspace = listed.workspacePath
        } else {
            resolvedWorkspace = ""
        }

        if !force && (symbolManifest.sessionId != cleanId || symbolManifest.source.lowercased() != resolvedSource.lowercased()) {
            symbolManifest = symbolManifestStore.resolve(
                sessionId: cleanId,
                source: resolvedSource,
                workspacePath: resolvedWorkspace
            )
        }

        return sendReadOnlyEnvelope(
            type: .symbolManifestGet,
            payload: SymbolManifestGetPayload(
                sessionId: cleanId,
                source: resolvedSource,
                workspacePath: resolvedWorkspace.isEmpty ? nil : resolvedWorkspace
            )
        )
    }

    /// Re-fetches the desktop symbol manifest for the currently open session (or last active manifest context).
    @discardableResult
    public func refreshCurrentSessionSymbolManifest(force: Bool = true) -> Bool {
        if let open = activeDetail?.session {
            return requestSymbolManifest(
                sessionId: open.id,
                source: open.source,
                workspacePath: open.workspacePath,
                force: force
            )
        }
        return requestSymbolManifest(
            sessionId: symbolManifest.sessionId,
            source: symbolManifest.source,
            workspacePath: symbolManifest.workspacePath,
            force: force
        )
    }

    public func modelsForSource(_ source: String) -> [ModelOption] {
        switch source.lowercased() {
        case "codex": return codexModels
        case "dsh": return dshModels
        default: return antigravityModels
        }
    }

    // MARK: - Session Open / Close & Instant Two-Layer Cache

    public func openSession(_ summary: SessionSummary) {
        let cachedModels = modelsForSource(summary.source)
        let mKey = "\(summary.source.lowercased()):\(summary.id)"
        // Restore per-session cached metrics (never leak previous session's metrics)
        activeMetrics = metricsCache[mKey]
        // Restore cached (or built-in default) symbol manifest in 0ms so /, $, @ work offline too
        symbolManifest = symbolManifestStore.resolve(
            sessionId: summary.id,
            source: summary.source,
            workspacePath: summary.workspacePath
        )

        // Notify DualModeConnectionCoordinator so cold-kill / network handover can re-subscribe read-only
        if let coordinator = transport as? DualModeConnectionCoordinator {
            coordinator.recordActiveOpenSession(sessionId: summary.id, source: summary.source)
        }

        // L1 in-memory instant hit -> 0ms render!
        if let memCached = detailCache.getMemory(source: summary.source, sessionId: summary.id) {
            let mergedSession = Self.mergeSessionSummary(cached: memCached.session, incoming: summary)
            activeDetail = SessionDetailState(
                session: mergedSession,
                cdpAvailable: memCached.cdpAvailable,
                availableModels: cachedModels.isEmpty ? memCached.availableModels : cachedModels,
                messages: memCached.messages,
                subagents: memCached.subagents,
                artifacts: memCached.artifacts,
                loading: false,
                syncing: true,
                fromCache: true
            )
        } else {
            activeDetail = SessionDetailState(
                session: summary,
                cdpAvailable: summary.cdpAvailable ?? false,
                availableModels: cachedModels,
                messages: [],
                subagents: [],
                artifacts: [],
                loading: true,
                syncing: true,
                fromCache: false
            )

            // L2 disk cache check on detached background task (~2-5ms)
            let cacheRef = detailCache
            let targetSource = summary.source
            let targetId = summary.id
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let diskCached = cacheRef.get(source: targetSource, sessionId: targetId) else { return }
                await MainActor.run { [weak self] in
                    guard let self,
                          let cur = self.activeDetail,
                          cur.session.id == targetId,
                          cur.loading else {
                        return
                    }
                    let latestModels = self.modelsForSource(targetSource)
                    let mergedSession = Self.mergeSessionSummary(cached: diskCached.session, incoming: summary)
                    self.activeDetail = SessionDetailState(
                        session: mergedSession,
                        cdpAvailable: diskCached.cdpAvailable,
                        availableModels: latestModels.isEmpty ? diskCached.availableModels : latestModels,
                        messages: diskCached.messages,
                        subagents: diskCached.subagents,
                        artifacts: diskCached.artifacts,
                        loading: false,
                        syncing: true,
                        fromCache: true
                    )
                }
            }
        }

        sendReadOnlyEnvelope(
            type: .sessionOpen,
            payload: SessionOpenPayload(sessionId: summary.id, source: summary.source)
        )
        requestMetricsSnapshot(sessionId: summary.id, source: summary.source)
        requestSymbolManifest(
            sessionId: summary.id,
            source: summary.source,
            workspacePath: summary.workspacePath,
            force: false
        )
    }

    public func openSessionById(_ sessionId: String, source: String = "antigravity") {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        let existing = sessions.first(where: { $0.id == cleanId }) ?? SessionSummary(
            id: cleanId,
            source: source,
            title: "加载会话中...",
            project: source.uppercased(),
            workspacePath: "",
            preview: "",
            status: "done",
            stepCount: 0,
            subagentCount: 0,
            runningSubagentCount: 0,
            updatedAt: nowMsProvider()
        )
        openSession(existing)
    }

    public func closeActiveSession() {
        activeDetail = nil
        activeMetrics = nil
        previewState = nil
        if let coordinator = transport as? DualModeConnectionCoordinator {
            coordinator.recordActiveOpenSession(sessionId: nil, source: nil)
        }
        sendReadOnlyEmptyEnvelope(type: .sessionClose)
    }

    private static func mergeSessionSummary(cached: SessionSummary, incoming: SessionSummary) -> SessionSummary {
        SessionSummary(
            id: cached.id,
            source: cached.source,
            title: incoming.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cached.title : incoming.title,
            project: incoming.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cached.project : incoming.project,
            workspacePath: incoming.workspacePath.isEmpty ? cached.workspacePath : incoming.workspacePath,
            preview: incoming.preview.isEmpty ? cached.preview : incoming.preview,
            status: incoming.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cached.status : incoming.status,
            stepCount: max(cached.stepCount, incoming.stepCount),
            subagentCount: incoming.subagentCount,
            runningSubagentCount: incoming.runningSubagentCount,
            updatedAt: max(cached.updatedAt, incoming.updatedAt),
            currentModelId: cached.currentModelId.isEmpty ? incoming.currentModelId : cached.currentModelId,
            currentModelLabel: cached.currentModelLabel.isEmpty ? incoming.currentModelLabel : cached.currentModelLabel,
            cdpAvailable: incoming.cdpAvailable ?? cached.cdpAvailable
        )
    }

    // MARK: - Model Switching (`pendingModelSwitch` 6s Anti-Rollback Guard)

    public func setSessionModel(sessionId: String, source: String, modelId: String, modelLabel: String) {
        let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModelId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSid.isEmpty, !cleanModelId.isEmpty else { return }

        let resolvedLabel = modelLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanModelId : modelLabel
        let prevDetail = (activeDetail?.session.id == cleanSid) ? activeDetail : nil
        let prevModelId = prevDetail?.session.currentModelId ?? ""
        let prevModelLabel = prevDetail?.session.currentModelLabel ?? ""

        pendingModelSwitch = PendingModelSwitch(
            sessionId: cleanSid,
            source: source,
            modelId: cleanModelId,
            modelLabel: resolvedLabel,
            expiresAtMs: nowMsProvider() + ProtocolConstants.pendingModelSwitchGuardMs
        )

        if var cur = activeDetail, cur.session.id == cleanSid {
            cur.session = Self.copySessionWithModel(cur.session, modelId: cleanModelId, modelLabel: resolvedLabel)
            activeDetail = cur
            detailCache.put(cur)
        }
        sessions = sessions.map { item in
            if item.id == cleanSid && item.source == source {
                return Self.copySessionWithModel(item, modelId: cleanModelId, modelLabel: resolvedLabel)
            }
            return item
        }

        let sent = sendMutationEnvelope(
            type: .sessionModelSet,
            payload: SessionModelSetPayload(
                sessionId: cleanSid,
                source: source,
                modelId: cleanModelId,
                modelLabel: resolvedLabel
            ),
            semanticKey: nil
        )
        if !sent {
            pendingModelSwitch = nil
            if prevDetail != nil, var cur = activeDetail, cur.session.id == cleanSid {
                cur.session = Self.copySessionWithModel(cur.session, modelId: prevModelId, modelLabel: prevModelLabel)
                activeDetail = cur
            }
            sessions = sessions.map { item in
                if item.id == cleanSid && item.source == source {
                    return Self.copySessionWithModel(item, modelId: prevModelId, modelLabel: prevModelLabel)
                }
                return item
            }
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "桌面未连接，模型切换未保存",
                isError: true,
                seq: nextSeq()
            )
        }
    }

    private static func copySessionWithModel(
        _ s: SessionSummary,
        modelId: String,
        modelLabel: String,
        statusOverride: String? = nil
    ) -> SessionSummary {
        SessionSummary(
            id: s.id,
            source: s.source,
            title: s.title,
            project: s.project,
            workspacePath: s.workspacePath,
            preview: s.preview,
            status: statusOverride ?? s.status,
            stepCount: s.stepCount,
            subagentCount: s.subagentCount,
            runningSubagentCount: s.runningSubagentCount,
            updatedAt: s.updatedAt,
            currentModelId: modelId,
            currentModelLabel: modelLabel,
            cdpAvailable: s.cdpAvailable
        )
    }

    // MARK: - Chat Send & Quick Commands (45s Optimistic Bubble Guard)

    @discardableResult
    public func sendChatMessage(sessionId: String, source: String, text: String) -> String {
        let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSid.isEmpty, !trimmed.isEmpty else { return "" }

        let now = nowMsProvider()
        let seq = nextSeq()
        let reqId = UUID().uuidString.lowercased()
        let optimisticId = "local-\(now)-\(seq)"
        if var cur = activeDetail, cur.session.id == cleanSid {
            let optimistic = ChatMessage(
                id: optimisticId,
                role: "user",
                text: trimmed,
                thinkingSummary: "",
                toolSteps: [],
                status: "done",
                ts: now
            )
            cur.messages.append(optimistic)
            activeDetail = cur
        }

        let selectedModelId = activeDetail
            .flatMap { $0.session.id == cleanSid ? $0.session.currentModelId : nil }
            .flatMap { $0.isEmpty ? nil : $0 }

        actionFeedback = ActionFeedbackState(sending: true, banner: nil, isError: false, seq: seq)
        let sent = sendMutationEnvelope(
            type: .chatSend,
            payload: ChatSendPayload(
                sessionId: cleanSid,
                source: source,
                text: trimmed,
                modelId: selectedModelId
            ),
            semanticKey: nil,
            reqId: reqId
        )
        if sent {
            let tracked = TrackedOptimisticBubble(
                reqId: reqId,
                bubbleId: optimisticId,
                sessionId: cleanSid,
                sentText: trimmed
            )
            optimisticBubbleByReqId[reqId] = tracked
            pendingOptimisticOrder.append(tracked)
            if pendingOptimisticOrder.count > 100 {
                let evicted = pendingOptimisticOrder.removeFirst()
                optimisticBubbleByReqId.removeValue(forKey: evicted.reqId)
            }
            settingsStore.clearSessionDraft(cleanSid)
            return reqId
        } else {
            if var cur = activeDetail, cur.session.id == cleanSid {
                cur.messages.removeAll { $0.id == optimisticId }
                activeDetail = cur
            }
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "桌面未连接，消息未发送",
                isError: true,
                seq: nextSeq()
            )
            return ""
        }
    }

    @discardableResult
    public func sendQuickCommand(sessionId: String, source: String, commandKey: QuickCommandKey) -> String {
        sendQuickCommand(
            sessionId: sessionId,
            source: source,
            commandKey: commandKey,
            displayLabel: commandKey.displayLabel
        )
    }

    @discardableResult
    public func sendQuickCommand(
        sessionId: String,
        source: String,
        commandKey: QuickCommandKey,
        displayLabel: String
    ) -> String {
        let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSid.isEmpty else { return "" }

        let now = nowMsProvider()
        let seq = nextSeq()
        let reqId = UUID().uuidString.lowercased()
        let optimisticId = "quick-\(now)-\(seq)"
        let bubbleText = "[\(displayLabel)]"
        if var cur = activeDetail, cur.session.id == cleanSid {
            let optimistic = ChatMessage(
                id: optimisticId,
                role: "user",
                text: bubbleText,
                thinkingSummary: "",
                toolSteps: [],
                status: "done",
                ts: now
            )
            cur.messages.append(optimistic)
            activeDetail = cur
        }

        let selectedModelId = activeDetail
            .flatMap { $0.session.id == cleanSid ? $0.session.currentModelId : nil }
            .flatMap { $0.isEmpty ? nil : $0 }

        actionFeedback = ActionFeedbackState(sending: true, banner: nil, isError: false, seq: seq)
        let sent = sendMutationEnvelope(
            type: .quickCommand,
            payload: QuickCommandPayload(
                sessionId: cleanSid,
                source: source,
                commandKey: commandKey,
                text: nil,
                modelId: selectedModelId
            ),
            semanticKey: nil,
            reqId: reqId
        )
        if sent {
            let tracked = TrackedOptimisticBubble(
                reqId: reqId,
                bubbleId: optimisticId,
                sessionId: cleanSid,
                sentText: bubbleText
            )
            optimisticBubbleByReqId[reqId] = tracked
            pendingOptimisticOrder.append(tracked)
            if pendingOptimisticOrder.count > 100 {
                let evicted = pendingOptimisticOrder.removeFirst()
                optimisticBubbleByReqId.removeValue(forKey: evicted.reqId)
            }
            return reqId
        } else {
            if var cur = activeDetail, cur.session.id == cleanSid {
                cur.messages.removeAll { $0.id == optimisticId }
                activeDetail = cur
            }
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "桌面未连接，快捷指令未发送",
                isError: true,
                seq: nextSeq()
            )
            return ""
        }
    }

    // MARK: - Approvals Forwarding & Direct Respond Helper

    public func respondApproval(
        approvalId: String,
        sessionId: String,
        decision: ApprovalDecision,
        pinVerified: Bool
    ) {
        actionFeedback = ActionFeedbackState(sending: true, banner: nil, isError: false, seq: nextSeq())
        let sent = sendMutationEnvelope(
            type: .approvalRespond,
            payload: ApprovalRespondPayload(
                approvalId: approvalId,
                sessionId: sessionId,
                decision: decision,
                pinVerified: pinVerified
            ),
            semanticKey: "approval:\(approvalId)"
        )
        if !sent {
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "连接中断，审批发送失败",
                isError: true,
                seq: nextSeq()
            )
        }
    }

    public func triggerDeepLinkApprovalPrompt(approvalId: String, riskLevel: String, action: String) {
        deepLinkApprovalPrompt = (approvalId, riskLevel, action)
    }

    public func clearDeepLinkApprovalPrompt() {
        deepLinkApprovalPrompt = nil
    }

    public func clearActionFeedback() {
        actionFeedback = ActionFeedbackState()
    }

    // MARK: - Workspace Root Directory & Mobile Project Creation

    public func updateProjectsRootDir(_ newDir: String, resetDefault: Bool = false) {
        let trimmed = newDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !resetDefault && !trimmed.isEmpty {
            if case .failure(let err) = WorkspaceProjectValidator.validateWorkspaceRootDir(trimmed) {
                workspaceConfig = WorkspaceConfigState(
                    projectsRootDir: workspaceConfig.projectsRootDir,
                    defaultDesktopDir: workspaceConfig.defaultDesktopDir,
                    saving: false,
                    feedbackMessage: err.localizedDescription,
                    isError: true,
                    seq: nextSeq()
                )
                return
            }
        }

        workspaceConfig.saving = true
        workspaceConfig.feedbackMessage = nil
        workspaceConfig.isError = false

        let sent = sendMutationEnvelope(
            type: .projectsConfigSet,
            payload: ProjectsConfigSetPayload(
                projectsRootDir: trimmed,
                resetDefault: resetDefault ? true : nil
            ),
            semanticKey: nil
        )
        if !sent {
            workspaceConfig = WorkspaceConfigState(
                projectsRootDir: workspaceConfig.projectsRootDir,
                defaultDesktopDir: workspaceConfig.defaultDesktopDir,
                saving: false,
                feedbackMessage: "桌面桥未连接，无法同步修改电脑工作目录",
                isError: true,
                seq: nextSeq()
            )
        }
    }

    public func clearWorkspaceConfigFeedback() {
        workspaceConfig.feedbackMessage = nil
        workspaceConfig.isError = false
    }

    public func createNewProject(
        projectName: String,
        source: String,
        modelId: String = "",
        modelLabel: String = "",
        initialPrompt: String = "",
        customRootDir: String = ""
    ) {
        let validatedName: String
        switch WorkspaceProjectValidator.validateFolderName(projectName) {
        case .success(let valid):
            validatedName = valid
        case .failure(let err):
            projectCreation = ProjectCreationState(
                creating: false,
                error: err.localizedDescription,
                lastCreatedSessionId: nil,
                seq: nextSeq()
            )
            return
        }

        projectCreation = ProjectCreationState(
            creating: true,
            error: nil,
            lastCreatedSessionId: nil,
            seq: nextSeq()
        )

        let cleanModelId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModelLabel = modelLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCustomRoot = customRootDir.trimmingCharacters(in: .whitespacesAndNewlines)

        let sent = sendMutationEnvelope(
            type: .projectCreate,
            payload: ProjectCreatePayload(
                projectName: validatedName,
                source: EngineSource.fromWire(source).rawValue,
                modelId: cleanModelId.isEmpty ? nil : cleanModelId,
                modelLabel: cleanModelLabel.isEmpty ? nil : cleanModelLabel,
                initialPrompt: cleanPrompt.isEmpty ? nil : cleanPrompt,
                customRootDir: cleanCustomRoot.isEmpty ? nil : cleanCustomRoot
            ),
            semanticKey: nil
        )
        if !sent {
            projectCreation = ProjectCreationState(
                creating: false,
                error: "桌面桥未连接，无法在电脑上新建项目文件夹",
                lastCreatedSessionId: nil,
                seq: nextSeq()
            )
        }
    }

    public func clearProjectCreationError() {
        projectCreation.error = nil
    }

    // MARK: - Artifact Preview, Direct `file://` Download & 256 KB Chunked Upload (`<= 64 MB`)

    public func requestArtifactPreview(sessionId: String, item: ArtifactItem) {
        previewState = ArtifactPreviewState(
            loading: true,
            artifactId: item.artifactId,
            name: item.name,
            kind: item.kind,
            mimeType: item.mimeType,
            addLines: item.addLines,
            delLines: item.delLines,
            filePath: item.filePath,
            sizeBytes: item.sizeBytes,
            canDownload: true,
            error: nil
        )
        sendReadOnlyEnvelope(
            type: .artifactGet,
            payload: ArtifactGetPayload(
                sessionId: sessionId,
                artifactId: item.artifactId,
                mode: .preview
            )
        )
    }

    public func dismissPreview() {
        previewState = nil
    }

    public func requestArtifactDownload(sessionId: String, artifactId: String, fileName: String) {
        downloadStatus = DownloadStatusState(
            active: true,
            fileName: fileName,
            progress: 0.02,
            savedMessage: nil,
            savedFileURL: nil,
            mimeType: nil,
            isProhibitedExecutablePackage: ArtifactAndUploadCoordinator.isProhibitedExecutablePackage(
                fileName: fileName,
                mimeType: nil
            ),
            error: nil
        )
        let sent = sendReadOnlyEnvelope(
            type: .artifactGet,
            payload: ArtifactGetPayload(
                sessionId: sessionId,
                artifactId: artifactId,
                mode: .download
            )
        )
        if !sent {
            downloadStatus = DownloadStatusState(
                active: false,
                fileName: fileName,
                error: "桌面未连接，无法下载产物"
            )
        }
    }

    public func requestDirectFileDownload(sessionId: String, filePath: String, displayName: String) {
        let cleanPath = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPath.isEmpty else { return }
        let leaf = cleanPath
            .components(separatedBy: CharacterSet(charactersIn: #"\/"#))
            .last ?? "download.bin"
        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedDisplay.isEmpty ? (leaf.isEmpty ? "download.bin" : leaf) : trimmedDisplay

        downloadStatus = DownloadStatusState(
            active: true,
            fileName: name,
            progress: 0.03,
            savedMessage: nil,
            savedFileURL: nil,
            mimeType: nil,
            isProhibitedExecutablePackage: ArtifactAndUploadCoordinator.isProhibitedExecutablePackage(
                fileName: name,
                mimeType: nil
            ),
            error: nil
        )
        let sent = sendReadOnlyEnvelope(
            type: .fileDownload,
            payload: FileDownloadPayload(sessionId: sessionId, filePath: cleanPath)
        )
        if !sent {
            downloadStatus = DownloadStatusState(
                active: false,
                fileName: name,
                error: "桌面未连接，无法下载文件"
            )
        }
    }

    public func clearDownloadBanner() {
        downloadStatus = DownloadStatusState()
    }

    public func clearUploadBanner() {
        uploadStatus = UploadStatusState()
    }

    public func inspectAttachment(fileURL: URL, forceImageFlag: Bool = false) -> StagedAttachmentUi? {
        ArtifactAndUploadCoordinator.inspectAttachment(fileURL: fileURL, forceImageFlag: forceImageFlag)
    }

    /// Streams a local photo or document to Desktop Bridge in `256 KB` Base64 chunks (`<= 64 MB`),
    /// supporting both `deliverToChat == true` (chat prompt + optimistic bubble) and `deliverToChat == false` (save to PC only).
    public func uploadAttachmentToDesktop(
        sessionId: String,
        source: String,
        attachment: StagedAttachmentUi,
        deliverToChat: Bool,
        promptText: String
    ) async {
        inFlightUploadCount += 1
        hasInFlightTransfers = inFlightUploadCount > 0
        defer {
            inFlightUploadCount = max(0, inFlightUploadCount - 1)
            hasInFlightTransfers = inFlightUploadCount > 0
        }

        do {
            let base64Chunks = try ArtifactAndUploadCoordinator.readAndSliceFile(at: attachment.fileURL)
            let totalChunks = base64Chunks.count
            let uploadId = UUID().uuidString.lowercased()

            uploadStatus = UploadStatusState(
                active: true,
                fileName: attachment.fileName,
                progress: 0.04
            )

            for (idx, b64) in base64Chunks.enumerated() {
                let chunkPayload = UploadChunkPayload(
                    uploadId: uploadId,
                    sessionId: sessionId,
                    source: source,
                    fileName: attachment.fileName,
                    mimeType: attachment.mimeType,
                    chunkIndex: idx,
                    totalChunks: totalChunks,
                    base64Chunk: b64
                )
                let sent = sendMutationEnvelope(
                    type: .uploadChunk,
                    payload: chunkPayload,
                    semanticKey: nil
                )
                if !sent {
                    throw AttachmentTransferError.transportDisconnected
                }
                uploadStatus = UploadStatusState(
                    active: true,
                    fileName: attachment.fileName,
                    progress: (Double(idx + 1) / Double(totalChunks)) * 0.92
                )
                if totalChunks > 1 && uploadChunkDelayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: uploadChunkDelayNanoseconds)
                }
            }

            let selectedModelId = activeDetail
                .flatMap { $0.session.id == sessionId ? $0.session.currentModelId : nil }
                .flatMap { $0.isEmpty ? nil : $0 }

            let cleanPrompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
            var optimisticUploadBubbleId: String? = nil

            if deliverToChat, var cur = activeDetail, cur.session.id == sessionId {
                let now = nowMsProvider()
                let bubbleId = "local-up-\(now)-\(nextSeq())"
                optimisticUploadBubbleId = bubbleId
                optimisticUploadBubbleByUploadId[uploadId] = bubbleId
                let tag = attachment.isImage
                    ? "[发送图片: \(attachment.fileName)]"
                    : "[上传文件: \(attachment.fileName)]"
                let combined = cleanPrompt.isEmpty ? tag : "\(tag)\n\(cleanPrompt)"
                cur.messages.append(
                    ChatMessage(
                        id: bubbleId,
                        role: "user",
                        text: combined,
                        thinkingSummary: "",
                        toolSteps: [],
                        status: "done",
                        ts: now
                    )
                )
                activeDetail = cur
            }

            let completeSent = sendMutationEnvelope(
                type: .uploadComplete,
                payload: UploadCompletePayload(
                    uploadId: uploadId,
                    sessionId: sessionId,
                    source: source,
                    deliverToChat: deliverToChat,
                    promptText: cleanPrompt,
                    modelId: selectedModelId
                ),
                semanticKey: "upload_complete:\(uploadId)"
            )
            if !completeSent {
                optimisticUploadBubbleByUploadId.removeValue(forKey: uploadId)
                if let bubbleId = optimisticUploadBubbleId, var cur = activeDetail, cur.session.id == sessionId {
                    cur.messages.removeAll { $0.id == bubbleId }
                    activeDetail = cur
                }
                throw AttachmentTransferError.transportDisconnected
            }
            if deliverToChat {
                settingsStore.clearSessionDraft(sessionId)
            }
        } catch {
            uploadStatus = UploadStatusState(
                active: false,
                fileName: attachment.fileName,
                error: "上传失败：\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Inbound Protocol Frame Router

    public func handleIncomingFrame(type: String, reqId: String, ts: Int64, payloadData: Data) {
        switch type {
        case ProtocolMessageType.quotaData.rawValue:
            if let payload = try? jsonDecoder.decode(QuotaDataPayload.self, from: payloadData) {
                handleQuotaData(payload)
            }

        case ProtocolMessageType.metricsData.rawValue:
            if let payload = try? jsonDecoder.decode(SessionMetricsPayload.self, from: payloadData) {
                handleMetricsData(payload)
            }

        case ProtocolMessageType.sessionList.rawValue:
            if let payload = try? jsonDecoder.decode(SessionListPayload.self, from: payloadData) {
                handleSessionList(payload)
            }

        case ProtocolMessageType.sessionStream.rawValue:
            if let payload = try? jsonDecoder.decode(SessionStreamPayload.self, from: payloadData) {
                handleSessionStream(payload)
            }

        case ProtocolMessageType.symbolManifestData.rawValue:
            if let payload = try? jsonDecoder.decode(SymbolManifestDataPayload.self, from: payloadData) {
                handleSymbolManifestData(payload)
            }

        case ProtocolMessageType.modelList.rawValue:
            if let payload = try? jsonDecoder.decode(ModelListPayload.self, from: payloadData) {
                handleModelList(payload)
            }

        case ProtocolMessageType.sessionModelAck.rawValue:
            if let payload = try? jsonDecoder.decode(SessionModelAckPayload.self, from: payloadData) {
                handleSessionModelAck(payload)
            }

        case ProtocolMessageType.projectsConfigData.rawValue:
            if let payload = try? jsonDecoder.decode(ProjectsConfigDataPayload.self, from: payloadData) {
                handleProjectsConfigData(payload)
            }

        case ProtocolMessageType.projectCreateAck.rawValue:
            if let payload = try? jsonDecoder.decode(ProjectCreateAckPayload.self, from: payloadData) {
                handleProjectCreateAck(payload)
            }

        case ProtocolMessageType.artifactData.rawValue:
            if let payload = try? jsonDecoder.decode(ArtifactDataPayload.self, from: payloadData) {
                handleArtifactData(payload)
            }

        case ProtocolMessageType.artifactChunk.rawValue:
            if let payload = try? jsonDecoder.decode(ArtifactChunkPayload.self, from: payloadData) {
                handleArtifactChunk(payload)
            }

        case ProtocolMessageType.uploadAck.rawValue:
            if let payload = try? jsonDecoder.decode(UploadAckPayload.self, from: payloadData) {
                handleUploadAck(payload)
            }

        case ProtocolMessageType.chatAck.rawValue:
            if let payload = try? jsonDecoder.decode(ChatAckPayload.self, from: payloadData) {
                handleChatAck(payload, reqId: reqId)
            }

        case ProtocolMessageType.approvalList.rawValue:
            if let payload = try? jsonDecoder.decode(ApprovalListPayload.self, from: payloadData) {
                handleApprovalList(payload)
            }

        case ProtocolMessageType.approvalPending.rawValue:
            if let item = try? jsonDecoder.decode(PendingApproval.self, from: payloadData) {
                handleSingleApprovalPending(item)
            }

        case ProtocolMessageType.approvalAck.rawValue:
            if let payload = try? jsonDecoder.decode(ApprovalAckPayload.self, from: payloadData) {
                handleApprovalAck(payload)
            }

        case ProtocolMessageType.eventNotify.rawValue:
            if let notify = try? jsonDecoder.decode(EventNotifyPayload.self, from: payloadData) {
                handleEventNotify(notify)
            }

        case ProtocolMessageType.desktopOffline.rawValue:
            handleDesktopOffline()

        default:
            break
        }
    }

    // MARK: - Individual Frame Handlers

    private func handleQuotaData(_ payload: QuotaDataPayload) {
        quotaState = QuotaDashboardState(from: payload)
        saveQuotaSnapshotToSharedContainer(payload)
    }

    private func handleMetricsData(_ payload: SessionMetricsPayload) {
        if !payload.enabled {
            activeMetrics = nil
            return
        }
        let sid = payload.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty,
              let activeSid = activeDetail?.session.id,
              sid == activeSid else {
            return
        }
        let src = payload.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "antigravity"
            : payload.source.trimmingCharacters(in: .whitespacesAndNewlines)
        metricsCache["\(src.lowercased()):\(sid)"] = payload
        activeMetrics = payload
    }

    private func handleSymbolManifestData(_ payload: SymbolManifestDataPayload) {
        guard payload.ok else { return }

        let incoming = SymbolManifestState(from: payload, nowMs: nowMsProvider())
        let saved = symbolManifestStore.saveFromServer(incoming)

        let sid = saved.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let openSid = activeDetail?.session.id.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let currentSid = symbolManifest.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if sid.isEmpty || openSid.isEmpty || sid == openSid || currentSid == sid {
            symbolManifest = saved
        }
    }

    private func handleSessionList(_ payload: SessionListPayload) {
        cdpNote = payload.cdpNote ?? ""
        var seen = Set<String>()
        var deduped: [SessionSummary] = []
        for item in payload.sessions {
            let cleanId = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty else { continue }
            let key = "\(item.source):\(cleanId)"
            guard seen.insert(key).inserted else { continue }

            // Preserve in-flight pendingModelSwitch in session list too
            if let sw = pendingModelSwitch,
               sw.sessionId == cleanId,
               sw.source == item.source,
               nowMsProvider() < sw.expiresAtMs {
                deduped.append(Self.copySessionWithModel(item, modelId: sw.modelId, modelLabel: sw.modelLabel))
            } else {
                deduped.append(item)
            }
        }
        sessions = deduped
        saveRecentSessionsToDisk(deduped)
        saveRecentSessionsSnapshotToSharedContainer(deduped)
    }

    private func handleModelList(_ payload: ModelListPayload) {
        let validAg = payload.antigravityModels.filter { !$0.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !validAg.isEmpty { antigravityModels = validAg }

        let validCodex = payload.codexModels.filter { !$0.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !validCodex.isEmpty { codexModels = validCodex }

        let validDsh = payload.dshModels.filter { !$0.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !validDsh.isEmpty { dshModels = validDsh }

        if var cur = activeDetail {
            let latest = modelsForSource(cur.session.source)
            if !latest.isEmpty {
                cur.availableModels = latest
                activeDetail = cur
            }
        }
    }

    private func handleSessionModelAck(_ payload: SessionModelAckPayload) {
        let sid = payload.sessionId
        if pendingModelSwitch?.sessionId == sid {
            pendingModelSwitch = nil
        }

        if payload.ok {
            let label = payload.currentModelLabel ?? "已选模型"
            let modelId = payload.currentModelId ?? ""
            if var cur = activeDetail, cur.session.id == sid {
                let effectiveId = modelId.isEmpty ? cur.session.currentModelId : modelId
                cur.session = Self.copySessionWithModel(cur.session, modelId: effectiveId, modelLabel: label)
                activeDetail = cur
                detailCache.put(cur)
            }
            sessions = sessions.map { item in
                if item.id == sid && (payload.source.isEmpty || item.source == payload.source) {
                    let effectiveId = modelId.isEmpty ? item.currentModelId : modelId
                    return Self.copySessionWithModel(item, modelId: effectiveId, modelLabel: label)
                }
                return item
            }
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "已切换任务模型为：\(label)",
                isError: false,
                seq: nextSeq()
            )
        } else {
            let err = payload.error ?? "未知错误"
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "切换模型失败：\(err)",
                isError: true,
                seq: nextSeq()
            )
            if let cur = activeDetail, cur.session.id == sid {
                openSession(cur.session)
            }
        }
    }

    private func handleSessionStream(_ payload: SessionStreamPayload) {
        guard let cur = activeDetail else { return }

        // Alignment Spec v1.1 §3.4 #3: Graceful handling of error-only stream replies (`{"ok":false,"error":...}`)
        if payload.ok == false {
            var updated = cur
            updated.loading = false
            updated.syncing = false
            activeDetail = updated
            if let err = payload.error, !err.isEmpty {
                actionFeedback = ActionFeedbackState(
                    sending: false,
                    banner: err,
                    isError: true,
                    seq: nextSeq()
                )
            }
            return
        }

        if payload.mode == "live_tail" {
            guard let sid = payload.sessionId,
                  sid == cur.session.id,
                  let liveMsg = payload.liveMessage else {
                return
            }

            let withoutOldLive = cur.messages.filter { $0.id != "cdp-live-tail" && $0.id != "agent-pending" }
            let lastCommitted = withoutOldLive.last
            let updatedMsgs: [ChatMessage]
            if let last = lastCommitted, last.role == "agent", last.text == liveMsg.text {
                updatedMsgs = withoutOldLive
            } else {
                updatedMsgs = withoutOldLive + [liveMsg]
            }

            let nextStatus = (liveMsg.status == "streaming") ? "running" : cur.session.status
            let nextSession = Self.copySessionWithModel(
                cur.session,
                modelId: cur.session.currentModelId,
                modelLabel: cur.session.currentModelLabel,
                statusOverride: nextStatus
            )
            activeDetail = SessionDetailState(
                session: nextSession,
                cdpAvailable: cur.cdpAvailable,
                availableModels: cur.availableModels,
                messages: updatedMsgs,
                subagents: cur.subagents,
                artifacts: cur.artifacts,
                loading: false,
                syncing: false,
                fromCache: false
            )
            return
        }

        // mode == "snapshot"
        guard var parsedSession = payload.session,
              parsedSession.id == cur.session.id else {
            return
        }

        let trimmedWorkspace = parsedSession.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWorkspace.isEmpty
            && symbolManifest.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if symbolManifest.files.isEmpty {
                symbolManifest = symbolManifestStore.resolve(
                    sessionId: parsedSession.id,
                    source: parsedSession.source,
                    workspacePath: trimmedWorkspace
                )
            }
            requestSymbolManifest(
                sessionId: parsedSession.id,
                source: parsedSession.source,
                workspacePath: trimmedWorkspace,
                force: false
            )
        }

        let now = nowMsProvider()

        // 1. 6s `pendingModelSwitch` anti-rollback guard
        if let activePending = pendingModelSwitch,
           activePending.sessionId == parsedSession.id,
           now < activePending.expiresAtMs {
            parsedSession = Self.copySessionWithModel(
                parsedSession,
                modelId: activePending.modelId,
                modelLabel: activePending.modelLabel
            )
        }

        let cdpAvail = parsedSession.cdpAvailable ?? false

        // Deduplicate remote messages (assigning deterministic fallback ID if empty)
        var seenMsgIds = Set<String>()
        var remoteMsgs: [ChatMessage] = []
        for (idx, rawMsg) in (payload.messages ?? []).enumerated() {
            let resolvedId = rawMsg.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "msg-\(idx)" : rawMsg.id
            guard seenMsgIds.insert(resolvedId).inserted else { continue }
            if resolvedId == rawMsg.id {
                remoteMsgs.append(rawMsg)
            } else {
                remoteMsgs.append(
                    ChatMessage(
                        id: resolvedId,
                        role: rawMsg.role,
                        text: rawMsg.text,
                        thinkingSummary: rawMsg.thinkingSummary,
                        toolSteps: rawMsg.toolSteps,
                        status: rawMsg.status,
                        ts: rawMsg.ts
                    )
                )
            }
        }

        // 2. 45s Optimistic User Bubble Protection (`MonitorRepository.kt:1276-1294`)
        let unconfirmedOptimisticUsers = cur.messages.filter { opt in
            guard opt.role == "user",
                  (opt.id.hasPrefix("local-") || opt.id.hasPrefix("quick-")),
                  (now - opt.ts) < ProtocolConstants.optimisticBubbleGuardMs else {
                return false
            }
            let optTrimmed = opt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedInRemote = remoteMsgs.contains { remote in
                guard remote.role == "user" else { return false }
                let remTrimmed = remote.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if remTrimmed == optTrimmed { return true }
                // Match uploaded attachment echo if remote transcript includes the uploaded filename
                if opt.id.hasPrefix("local-up-"),
                   let colonIdx = optTrimmed.firstIndex(of: ":"),
                   let closeBracket = optTrimmed.firstIndex(of: "]"),
                   colonIdx < closeBracket {
                    let nameSlice = optTrimmed[optTrimmed.index(after: colonIdx)..<closeBracket]
                        .trimmingCharacters(in: .whitespaces)
                    if !nameSlice.isEmpty && remTrimmed.contains(nameSlice) {
                        return true
                    }
                }
                return false
            }
            return !matchedInRemote
        }

        let mergedMsgs: [ChatMessage]
        if unconfirmedOptimisticUsers.isEmpty {
            mergedMsgs = remoteMsgs
        } else if let streamingIdx = remoteMsgs.lastIndex(where: { $0.role == "agent" && $0.status == "streaming" }) {
            mergedMsgs = Array(remoteMsgs[..<streamingIdx]) + unconfirmedOptimisticUsers + Array(remoteMsgs[streamingIdx...])
        } else {
            mergedMsgs = remoteMsgs + unconfirmedOptimisticUsers
        }

        // Deduplicate subagents & artifacts
        var seenSubIds = Set<String>()
        let subs = (payload.subagents ?? []).filter { !$0.id.isEmpty && seenSubIds.insert($0.id).inserted }

        var seenArtIds = Set<String>()
        let arts = (payload.artifacts ?? []).filter { !$0.artifactId.isEmpty && seenArtIds.insert($0.artifactId).inserted }

        // Update available models
        let streamModels = (payload.availableModels ?? []).filter { !$0.modelId.isEmpty }
        if !streamModels.isEmpty {
            switch parsedSession.source.lowercased() {
            case "codex": codexModels = streamModels
            case "dsh": dshModels = streamModels
            default: antigravityModels = streamModels
            }
        }
        let effectiveModels = streamModels.isEmpty ? modelsForSource(parsedSession.source) : streamModels

        let freshDetail = SessionDetailState(
            session: parsedSession,
            cdpAvailable: cdpAvail,
            availableModels: effectiveModels,
            messages: mergedMsgs,
            subagents: subs,
            artifacts: arts,
            loading: false,
            syncing: false,
            fromCache: false
        )
        activeDetail = freshDetail
        detailCache.put(freshDetail)
    }

    private func handleChatAck(_ payload: ChatAckPayload, reqId: String) {
        if payload.ok {
            if !reqId.isEmpty, optimisticBubbleByReqId.removeValue(forKey: reqId) != nil {
                pendingOptimisticOrder.removeAll { $0.reqId == reqId }
            } else if let sentText = payload.sentText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !sentText.isEmpty,
                      let idx = pendingOptimisticOrder.firstIndex(where: {
                          (payload.sessionId.isEmpty || $0.sessionId == payload.sessionId) && $0.sentText == sentText
                      }) {
                let matched = pendingOptimisticOrder.remove(at: idx)
                optimisticBubbleByReqId.removeValue(forKey: matched.reqId)
            }
            let customMsg = (payload.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let banner = customMsg.isEmpty ? "消息已送达桌面会话" : customMsg
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: banner,
                isError: false,
                seq: nextSeq()
            )
        } else {
            // Alignment Spec v1.1 §3.4 #3: Targeted single-bubble rollback on delivery failure (preserves sibling local-*/quick-* bubbles)
            var targetBubbleId: String? = nil
            if !reqId.isEmpty, let tracked = optimisticBubbleByReqId.removeValue(forKey: reqId) {
                pendingOptimisticOrder.removeAll { $0.reqId == reqId }
                targetBubbleId = tracked.bubbleId
            } else if let sentText = payload.sentText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !sentText.isEmpty,
                      let idx = pendingOptimisticOrder.lastIndex(where: {
                          (payload.sessionId.isEmpty || $0.sessionId == payload.sessionId) && $0.sentText == sentText
                      }) {
                let matched = pendingOptimisticOrder.remove(at: idx)
                optimisticBubbleByReqId.removeValue(forKey: matched.reqId)
                targetBubbleId = matched.bubbleId
            } else if let idx = pendingOptimisticOrder.lastIndex(where: {
                payload.sessionId.isEmpty || $0.sessionId == payload.sessionId
            }) {
                let latest = pendingOptimisticOrder.remove(at: idx)
                optimisticBubbleByReqId.removeValue(forKey: latest.reqId)
                targetBubbleId = latest.bubbleId
            }

            if var cur = activeDetail {
                if let targetBubbleId {
                    cur.messages.removeAll { $0.id == targetBubbleId }
                } else if let fallbackIdx = cur.messages.lastIndex(where: { msg in
                    (msg.id.hasPrefix("local-") && !msg.id.hasPrefix("local-up-")) || msg.id.hasPrefix("quick-")
                }) {
                    cur.messages.remove(at: fallbackIdx)
                }
                activeDetail = cur
            }

            let code = payload.code ?? ""
            let rawErr = payload.error ?? "未知错误"
            let friendlyErr: String
            if code == "dsh_safety_hold" || rawErr.localizedCaseInsensitiveContains("dsh_safety_hold") {
                friendlyErr = "DSH 当前处于安全隔离待批保护状态，待您批准开启实体连接后即可发送"
            } else if code == "codex_active_writer"
                || rawErr.localizedCaseInsensitiveContains("already has an active writer")
                || rawErr.localizedCaseInsensitiveContains("thread-store conflict") {
                friendlyErr = "该 Codex 会话正在电脑端使用中，请先在电脑上的 Codex 客户端停下或切换到其他会话后再发"
            } else {
                friendlyErr = rawErr
            }
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: "发送失败：\(friendlyErr)",
                isError: true,
                seq: nextSeq()
            )
        }
    }

    private func handleProjectsConfigData(_ payload: ProjectsConfigDataPayload) {
        let rootDir = payload.projectsRootDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultDir = payload.defaultDesktopDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRoot = rootDir.isEmpty ? workspaceConfig.projectsRootDir : rootDir
        let effectiveDefault = defaultDir.isEmpty ? workspaceConfig.defaultDesktopDir : defaultDir

        if !effectiveRoot.isEmpty || !effectiveDefault.isEmpty {
            saveWorkspaceConfigToDisk(projectsRootDir: effectiveRoot, defaultDesktopDir: effectiveDefault)
            if !effectiveRoot.isEmpty {
                settingsStore.saveCachedProjectsRootDir(effectiveRoot)
            }
        }

        let feedback: String?
        if !payload.ok {
            feedback = payload.error ?? "保存项目工作目录失败"
        } else if payload.updated == true {
            feedback = payload.message ?? "默认项目工作目录已更新"
        } else {
            feedback = nil
        }

        workspaceConfig = WorkspaceConfigState(
            projectsRootDir: effectiveRoot,
            defaultDesktopDir: effectiveDefault,
            saving: false,
            feedbackMessage: feedback,
            isError: !payload.ok,
            seq: nextSeq()
        )
    }

    private func handleProjectCreateAck(_ payload: ProjectCreateAckPayload) {
        guard payload.ok else {
            projectCreation = ProjectCreationState(
                creating: false,
                error: payload.error ?? "新建项目失败",
                lastCreatedSessionId: nil,
                seq: nextSeq()
            )
            return
        }
        guard let created = payload.session else {
            projectCreation = ProjectCreationState(
                creating: false,
                error: "未返回新项目会话信息",
                lastCreatedSessionId: nil,
                seq: nextSeq()
            )
            return
        }

        sessions = [created] + sessions.filter { !($0.id == created.id && $0.source == created.source) }
        saveRecentSessionsToDisk(sessions)
        saveRecentSessionsSnapshotToSharedContainer(sessions)

        projectCreation = ProjectCreationState(
            creating: false,
            error: nil,
            lastCreatedSessionId: created.id,
            seq: nextSeq()
        )
        actionFeedback = ActionFeedbackState(
            sending: false,
            banner: "已创建项目「\(created.project)」(\(created.workspacePath))",
            isError: false,
            seq: nextSeq()
        )
        openSession(created)
    }

    private func handleArtifactData(_ payload: ArtifactDataPayload) {
        if !payload.ok {
            let err = payload.error ?? "读取产物失败"
            if var prev = previewState, prev.artifactId == payload.artifactId {
                prev.loading = false
                prev.error = err
                previewState = prev
            } else {
                downloadStatus = DownloadStatusState(active: false, error: err)
            }
            return
        }

        let imgData: Data?
        if let b64 = payload.base64Data, !b64.isEmpty {
            imgData = Data(base64Encoded: b64, options: [.ignoreUnknownCharacters])
        } else {
            imgData = nil
        }

        previewState = ArtifactPreviewState(
            loading: false,
            artifactId: payload.artifactId,
            name: payload.name ?? "",
            kind: payload.kind ?? "file",
            mimeType: payload.mimeType ?? "application/octet-stream",
            imageData: imgData,
            textContent: payload.textContent,
            addLines: payload.addLines ?? 0,
            delLines: payload.delLines ?? 0,
            filePath: payload.filePath ?? "",
            sizeBytes: payload.sizeBytes,
            canDownload: payload.canDownload,
            error: nil
        )
    }

    private func handleArtifactChunk(_ payload: ArtifactChunkPayload) {
        switch artifactCoordinator.ingestDownloadChunk(payload) {
        case let .inProgress(fileName, progress):
            downloadStatus = DownloadStatusState(
                active: true,
                fileName: fileName,
                progress: progress,
                isProhibitedExecutablePackage: ArtifactAndUploadCoordinator.isProhibitedExecutablePackage(
                    fileName: fileName,
                    mimeType: payload.mimeType
                )
            )

        case let .completed(fileName, mimeType, savedURL, isProhibited, savedMessage):
            downloadStatus = DownloadStatusState(
                active: false,
                fileName: fileName,
                progress: 1.0,
                savedMessage: savedMessage,
                savedFileURL: savedURL,
                mimeType: mimeType,
                isProhibitedExecutablePackage: isProhibited,
                error: nil
            )

        case let .failed(fileName, error):
            downloadStatus = DownloadStatusState(
                active: false,
                fileName: fileName,
                progress: 0.0,
                error: error
            )
        }
    }

    private func handleUploadAck(_ payload: UploadAckPayload) {
        let name = payload.fileName ?? uploadStatus.fileName
        if payload.ok {
            optimisticUploadBubbleByUploadId.removeValue(forKey: payload.uploadId)
            let savedPath = payload.savedPath ?? ""
            let delivered = payload.deliveredToChat ?? false
            let msg = delivered
                ? "已发送至桌面会话并保存：\(savedPath)"
                : "文件已实时上传至电脑：\(savedPath)"
            uploadStatus = UploadStatusState(
                active: false,
                fileName: name,
                progress: 1.0,
                savedPath: savedPath,
                deliveredToChat: delivered,
                message: msg,
                error: nil
            )
        } else {
            let targetBubbleId = optimisticUploadBubbleByUploadId.removeValue(forKey: payload.uploadId)
            if var cur = activeDetail {
                if let targetBubbleId {
                    cur.messages.removeAll { $0.id == targetBubbleId }
                } else if let lastIdx = cur.messages.lastIndex(where: { $0.id.hasPrefix("local-up-") }) {
                    cur.messages.remove(at: lastIdx)
                }
                activeDetail = cur
            }
            let err = payload.error ?? "未知错误"
            uploadStatus = UploadStatusState(
                active: false,
                fileName: name,
                progress: 0.0,
                error: "上传失败：\(err)"
            )
        }
    }

    private func handleApprovalList(_ payload: ApprovalListPayload) {
        if let sink = approvalSink {
            sink.ingestApprovalListPayload(payload)
            pendingApprovals = sink.pendingApprovals
            savePendingApprovalsSnapshotToSharedContainer(sink.pendingApprovals)
        } else {
            var seen = Set<String>()
            let deduped = payload.approvals.filter { !$0.approvalId.isEmpty && seen.insert($0.approvalId).inserted }
            pendingApprovals = deduped
            savePendingApprovalsSnapshotToSharedContainer(deduped)
        }
    }

    private func handleSingleApprovalPending(_ item: PendingApproval) {
        if let sink = approvalSink {
            sink.ingestSingleApproval(item)
            pendingApprovals = sink.pendingApprovals
            savePendingApprovalsSnapshotToSharedContainer(sink.pendingApprovals)
        } else {
            guard !item.approvalId.isEmpty else { return }
            let merged = [item] + pendingApprovals.filter { $0.approvalId != item.approvalId }
            pendingApprovals = Array(merged.prefix(50))
            savePendingApprovalsSnapshotToSharedContainer(pendingApprovals)
        }
    }

    private func handleEventNotify(_ notify: EventNotifyPayload) {
        if let sink = approvalSink {
            sink.ingestEventNotify(notify)
            pendingApprovals = sink.pendingApprovals
            savePendingApprovalsSnapshotToSharedContainer(sink.pendingApprovals)
            return
        }
        if notify.category == "approval.pending",
           let aid = notify.approvalId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !aid.isEmpty {
            let preview = (notify.commandPreview?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? notify.body
            let risk = RiskLevel.evaluateFailClosed(raw: notify.riskLevel?.rawValue, commandPreview: preview)
            let item = PendingApproval(
                approvalId: aid,
                sessionId: notify.sessionId,
                source: notify.source.isEmpty ? "antigravity" : notify.source,
                project: notify.project.isEmpty ? "Project" : notify.project,
                title: notify.title.isEmpty ? "待确认操作" : notify.title,
                commandPreview: preview,
                riskLevel: risk,
                ts: notify.ts > 0 ? notify.ts : nowMsProvider()
            )
            let merged = [item] + pendingApprovals.filter { $0.approvalId != aid }
            pendingApprovals = Array(merged.prefix(50))
            savePendingApprovalsSnapshotToSharedContainer(pendingApprovals)
        }
    }

    private func handleApprovalAck(_ payload: ApprovalAckPayload) {
        if let sink = approvalSink {
            sink.handleApprovalAck(payload)
            pendingApprovals = sink.pendingApprovals
            savePendingApprovalsSnapshotToSharedContainer(sink.pendingApprovals)
        } else if payload.ok {
            pendingApprovals.removeAll { $0.approvalId == payload.approvalId }
            savePendingApprovalsSnapshotToSharedContainer(pendingApprovals)
        }
        if payload.ok {
            let word = (payload.decision == "approve") ? "已批准执行" : "已拒绝操作"
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: word,
                isError: false,
                seq: nextSeq()
            )
        } else {
            let msg = payload.message ?? "审批操作未通过"
            actionFeedback = ActionFeedbackState(
                sending: false,
                banner: msg,
                isError: true,
                seq: nextSeq()
            )
        }
    }

    private func handleDesktopOffline() {
        if var cur = activeDetail {
            cur.loading = false
            cur.syncing = false
            activeDetail = cur
        }
        actionFeedback = ActionFeedbackState(
            sending: false,
            banner: "桌面桥当前离线，写操作未执行",
            isError: true,
            seq: nextSeq()
        )
    }

    // MARK: - Envelope Dispatch Helpers

    @discardableResult
    private func sendReadOnlyEmptyEnvelope(type: ProtocolMessageType) -> Bool {
        transport.sendRawEnvelope(
            type: type.rawValue,
            payloadJSON: "{}",
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    @discardableResult
    private func sendReadOnlyEnvelope<P: Codable & Sendable & Equatable>(
        type: ProtocolMessageType,
        payload: P
    ) -> Bool {
        guard let data = try? jsonEncoder.encode(payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return false
        }
        return transport.sendRawEnvelope(
            type: type.rawValue,
            payloadJSON: jsonStr,
            reqId: UUID().uuidString.lowercased(),
            policy: .readOnlyQuery
        )
    }

    @discardableResult
    private func sendMutationEnvelope<P: Codable & Sendable & Equatable>(
        type: ProtocolMessageType,
        payload: P,
        semanticKey: String?,
        reqId: String = UUID().uuidString.lowercased()
    ) -> Bool {
        guard let data = try? jsonEncoder.encode(payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return false
        }
        return transport.sendRawEnvelope(
            type: type.rawValue,
            payloadJSON: jsonStr,
            reqId: reqId,
            policy: .nonReplayableMutation(semanticKey: semanticKey)
        )
    }

    // MARK: - Local Disk & App Group Shared Snapshot Persistence

    private var recentSessionsFileURL: URL {
        localStorageDirectoryURL.appendingPathComponent("recent_sessions.json", isDirectory: false)
    }

    private var workspaceConfigFileURL: URL {
        localStorageDirectoryURL.appendingPathComponent("workspace_config.json", isDirectory: false)
    }

    private struct PersistedWorkspaceConfig: Codable {
        let projectsRootDir: String
        let defaultDesktopDir: String
    }

    /// Spec 3.3: Persist ONLY recent session summary list (up to 40) to disk, never full message history.
    private func saveRecentSessionsToDisk(_ list: [SessionSummary]) {
        let top40 = Array(list.prefix(40)).map { s in
            SessionSummary(
                id: s.id,
                source: s.source,
                title: s.title,
                project: s.project,
                workspacePath: s.workspacePath,
                preview: s.preview,
                status: s.status,
                stepCount: s.stepCount,
                subagentCount: s.subagentCount,
                runningSubagentCount: s.runningSubagentCount,
                updatedAt: s.updatedAt,
                currentModelId: s.currentModelId,
                currentModelLabel: s.currentModelLabel,
                cdpAvailable: nil
            )
        }
        try? FileManager.default.createDirectory(at: localStorageDirectoryURL, withIntermediateDirectories: true)
        if let data = try? jsonEncoder.encode(top40) {
            try? data.write(to: recentSessionsFileURL, options: [.atomic])
        }
    }

    private func loadRecentSessionsFromDisk() {
        guard FileManager.default.fileExists(atPath: recentSessionsFileURL.path),
              let data = try? Data(contentsOf: recentSessionsFileURL),
              let decoded = try? jsonDecoder.decode([SessionSummary].self, from: data) else {
            return
        }
        var seen = Set<String>()
        sessions = decoded.filter { item in
            let id = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            return !id.isEmpty && seen.insert("\(item.source):\(id)").inserted
        }
    }

    private func saveWorkspaceConfigToDisk(projectsRootDir: String, defaultDesktopDir: String) {
        try? FileManager.default.createDirectory(at: localStorageDirectoryURL, withIntermediateDirectories: true)
        let record = PersistedWorkspaceConfig(projectsRootDir: projectsRootDir, defaultDesktopDir: defaultDesktopDir)
        if let data = try? jsonEncoder.encode(record) {
            try? data.write(to: workspaceConfigFileURL, options: [.atomic])
        }
    }

    private func loadWorkspaceConfigFromDisk() {
        guard FileManager.default.fileExists(atPath: workspaceConfigFileURL.path),
              let data = try? Data(contentsOf: workspaceConfigFileURL),
              let record = try? jsonDecoder.decode(PersistedWorkspaceConfig.self, from: data) else {
            return
        }
        workspaceConfig = WorkspaceConfigState(
            projectsRootDir: record.projectsRootDir,
            defaultDesktopDir: record.defaultDesktopDir
        )
    }

    private func saveQuotaSnapshotToSharedContainer(_ payload: QuotaDataPayload) {
        guard let dir = sharedContainerURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("quota_snapshot.json", isDirectory: false)
        if let data = try? jsonEncoder.encode(payload) {
            try? data.write(to: url, options: [.atomic])
        }
    }

    private func saveRecentSessionsSnapshotToSharedContainer(_ list: [SessionSummary]) {
        guard let dir = sharedContainerURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("recent_sessions_snapshot.json", isDirectory: false)
        let top40 = Array(list.prefix(40))
        if let data = try? jsonEncoder.encode(top40) {
            try? data.write(to: url, options: [.atomic])
        }
    }

    private func savePendingApprovalsSnapshotToSharedContainer(_ list: [PendingApproval]) {
        guard let dir = sharedContainerURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("pending_approvals_snapshot.json", isDirectory: false)
        if let data = try? jsonEncoder.encode(list) {
            try? data.write(to: url, options: [.atomic])
        }
    }
}
