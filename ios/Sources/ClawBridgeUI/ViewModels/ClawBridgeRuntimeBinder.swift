import Foundation
import Combine
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeCore
import ClawBridgeSecurity
import ClawBridgePlatform

private final class BinderTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(_ next: Task<Void, Never>?) {
        lock.lock()
        let prev = task
        task = next
        lock.unlock()
        prev?.cancel()
    }

    func cancel() {
        replace(nil)
    }
}

/// Live `@MainActor` reactive binder connecting `ClawBridgeUIViewModel` to Modules B, C, D, and F.
///
/// Responsibilities:
/// 1. Subscribes to `@Published` streams from `DualModeConnectionCoordinator`, `MonitorStore`,
///    `AppSettingsStore`, `ApprovalSecurityCoordinator`, and `IOSPermissionDiagnostics`, projecting
///    strongly-typed immutable snapshots into `ClawBridgeUIViewModel`.
/// 2. Wires every interactive UI handler closure on `ClawBridgeUIViewModel` to its authoritative
///    domain coordinator while strictly enforcing the 4–6 digit PIN baseline (`hasPin`-gated Face ID),
///    pre-send PIN gate (`requirePinForSend`), and explicit `.apk` / `.ipa` iOS platform export guidance.
/// 3. Synchronizes read-only App Group widget/extension snapshots (`WidgetConnectionSummarySnapshot`,
///    `PlatformNotificationPreferences`, `hasPinConfigured`) without leaking Keychain secrets.
@MainActor
public final class ClawBridgeRuntimeBinder {
    public let uiViewModel: ClawBridgeUIViewModel
    public let connectionCoordinator: DualModeConnectionCoordinator
    public let monitorStore: MonitorStore
    public let settingsStore: AppSettingsStore
    public let vault: KeychainVault
    public let pinManager: PinSecurityManager
    public let biometricService: BiometricAuthService
    public let approvalCoordinator: ApprovalSecurityCoordinator
    public let logger: SanitizedLocalLogger
    public let permissionDiagnostics: IOSPermissionDiagnostics
    public let sharedContainer: AppGroupSharedContainer

    private var cancellables = Set<AnyCancellable>()
    private let lockoutTaskBag = BinderTaskBag()

    public init(
        uiViewModel: ClawBridgeUIViewModel,
        connectionCoordinator: DualModeConnectionCoordinator,
        monitorStore: MonitorStore,
        settingsStore: AppSettingsStore,
        vault: KeychainVault,
        pinManager: PinSecurityManager,
        biometricService: BiometricAuthService,
        approvalCoordinator: ApprovalSecurityCoordinator,
        logger: SanitizedLocalLogger,
        permissionDiagnostics: IOSPermissionDiagnostics,
        sharedContainer: AppGroupSharedContainer = .shared
    ) {
        self.uiViewModel = uiViewModel
        self.connectionCoordinator = connectionCoordinator
        self.monitorStore = monitorStore
        self.settingsStore = settingsStore
        self.vault = vault
        self.pinManager = pinManager
        self.biometricService = biometricService
        self.approvalCoordinator = approvalCoordinator
        self.logger = logger
        self.permissionDiagnostics = permissionDiagnostics
        self.sharedContainer = sharedContainer

        wireActionHandlers()
        subscribeStateStreams()
        syncAppSettingsSnapshot()
        uiViewModel.sanitizedLogLines = logger.recentLines()
    }

    deinit {
        lockoutTaskBag.cancel()
    }

    // MARK: - Combine Subscriptions (Modules B / C / D / F -> ClawBridgeUIViewModel)

    private func subscribeStateStreams() {
        // 1. Module B: Connection & Dual-Mode State + Widget Summary + LAN Permission Observation
        connectionCoordinator.$uiState
            .sink { [weak self] state in
                guard let self else { return }
                self.uiViewModel.connState = state
                let lanSnap = self.connectionCoordinator.getLanPairingSnapshot()
                self.uiViewModel.lanSnapshot = lanSnap
                self.syncAppSettingsSnapshot(latestConnectionState: state)

                if state.connectionMode == .lan {
                    if state.socketStatus == .connected {
                        self.permissionDiagnostics.recordLanProbeOutcome(succeeded: true, policyDenied: false)
                    } else if let err = state.lastError,
                              err.contains("本地网络") || err.localizedCaseInsensitiveContains("local network") {
                        self.permissionDiagnostics.recordLanProbeOutcome(succeeded: false, policyDenied: true)
                    }
                }

                let widgetSnap = WidgetConnectionSummarySnapshot(
                    connectionMode: state.connectionMode,
                    isConnected: state.socketStatus == .connected,
                    isPaired: state.paired,
                    desktopOnline: state.desktopOnline,
                    latencyMs: state.latencyMs.map(Int.init),
                    networkLabel: state.networkTypeLabel,
                    lanHost: lanSnap.knownIp.isEmpty ? state.lanManualHost : "\(lanSnap.knownIp):\(lanSnap.knownPort)"
                )
                self.sharedContainer.saveConnectionSummarySnapshot(widgetSnap)
            }
            .store(in: &cancellables)

        // 2. Module C: Four-Pool Remaining Quota Dashboard
        monitorStore.$quotaState
            .sink { [weak self] state in
                self?.uiViewModel.quotaState = Self.mapQuotaDashboard(state)
            }
            .store(in: &cancellables)

        // 3. Module C: Sessions Center List & Engine Model Catalogs
        monitorStore.$sessions
            .sink { [weak self] list in
                self?.uiViewModel.sessions = list.map(Self.mapSessionSummary)
            }
            .store(in: &cancellables)

        monitorStore.$antigravityModels
            .sink { [weak self] models in
                self?.uiViewModel.antigravityModels = models.map(Self.mapModelOption)
            }
            .store(in: &cancellables)

        monitorStore.$codexModels
            .sink { [weak self] models in
                self?.uiViewModel.codexModels = models.map(Self.mapModelOption)
            }
            .store(in: &cancellables)

        monitorStore.$dshModels
            .sink { [weak self] models in
                self?.uiViewModel.dshModels = models.map(Self.mapModelOption)
            }
            .store(in: &cancellables)

        // 4. Module C: Active Session Detail, Per-Session Isolated Metrics, Symbol Manifest, Preview & Chunked Transfers
        monitorStore.$activeDetail
            .sink { [weak self] detail in
                self?.uiViewModel.activeDetail = detail.map(Self.mapSessionDetail)
            }
            .store(in: &cancellables)

        monitorStore.$activeMetrics
            .sink { [weak self] metrics in
                self?.uiViewModel.activeMetrics = metrics.map(Self.mapSessionMetrics)
            }
            .store(in: &cancellables)

        monitorStore.$symbolManifest
            .sink { [weak self] manifest in
                self?.uiViewModel.symbolManifest = manifest
            }
            .store(in: &cancellables)

        monitorStore.$previewState
            .sink { [weak self] preview in
                self?.uiViewModel.previewState = preview.map(Self.mapArtifactPreview)
            }
            .store(in: &cancellables)

        monitorStore.$downloadStatus
            .sink { [weak self] dl in
                self?.uiViewModel.downloadStatus = UIDownloadStatusSnapshot(
                    active: dl.active,
                    fileName: dl.fileName,
                    progress: dl.progress,
                    savedMessage: dl.savedMessage,
                    savedFileURL: dl.savedFileURL,
                    mimeType: dl.mimeType,
                    error: dl.error
                )
            }
            .store(in: &cancellables)

        monitorStore.$uploadStatus
            .sink { [weak self] up in
                self?.uiViewModel.uploadStatus = UIUploadStatusSnapshot(
                    active: up.active,
                    fileName: up.fileName,
                    progress: up.progress,
                    message: up.message,
                    error: up.error
                )
            }
            .store(in: &cancellables)

        monitorStore.$actionFeedback
            .sink { [weak self] fb in
                self?.uiViewModel.actionFeedback = UIActionFeedbackSnapshot(
                    sending: fb.sending,
                    banner: fb.banner,
                    isError: fb.isError,
                    seq: fb.seq
                )
            }
            .store(in: &cancellables)

        monitorStore.$workspaceConfig
            .sink { [weak self] ws in
                self?.uiViewModel.workspaceConfig = UIWorkspaceConfigSnapshot(
                    projectsRootDir: ws.projectsRootDir,
                    defaultDesktopDir: ws.defaultDesktopDir,
                    saving: ws.saving,
                    feedbackMessage: ws.feedbackMessage,
                    isError: ws.isError,
                    seq: ws.seq
                )
            }
            .store(in: &cancellables)

        monitorStore.$projectCreation
            .sink { [weak self] pc in
                self?.uiViewModel.projectCreation = UIProjectCreationSnapshot(
                    creating: pc.creating,
                    error: pc.error,
                    lastCreatedSessionId: pc.lastCreatedSessionId,
                    seq: pc.seq
                )
            }
            .store(in: &cancellables)

        // 5. Module C: Settings, Theme Overrides & Per-Session Drafts
        settingsStore.$settings
            .sink { [weak self] settings in
                guard let self else { return }
                self.syncAppSettingsSnapshot(explicitSettings: settings)
                self.syncSharedNotificationPreferences(from: settings)
            }
            .store(in: &cancellables)

        settingsStore.$sessionDrafts
            .sink { [weak self] drafts in
                self?.uiViewModel.sessionDrafts = drafts
            }
            .store(in: &cancellables)

        // 6. Module D: Pending Approvals, Security PIN / Face ID Gate & Security Feedback Banners
        approvalCoordinator.$pendingApprovals
            .sink { [weak self] items in
                guard let self else { return }
                self.uiViewModel.pendingApprovals = items.map(Self.mapPendingApproval)
                self.sharedContainer.savePendingApprovalsSnapshot(items)
            }
            .store(in: &cancellables)

        approvalCoordinator.$activePrompt
            .sink { [weak self] prompt in
                guard let self else { return }
                self.uiViewModel.activeSecurityGate = prompt.map { self.mapSecurityPrompt($0) }
                self.manageLockoutCountdownTimer(for: prompt)
            }
            .store(in: &cancellables)

        approvalCoordinator.$lastFeedbackBanner
            .compactMap { $0 }
            .sink { [weak self] banner in
                guard let self else { return }
                self.uiViewModel.actionFeedback = UIActionFeedbackSnapshot(
                    sending: false,
                    banner: banner.message,
                    isError: banner.isError,
                    seq: banner.seq + 100_000
                )
            }
            .store(in: &cancellables)

        // 7. Module F: iOS System Permission Diagnostics Snapshot
        permissionDiagnostics.$snapshot
            .sink { [weak self] snap in
                self?.uiViewModel.permissionSnapshot = UIIOSPermissionSnapshot(
                    notificationStatusLabel: snap.notificationState.displayLabel,
                    notificationHealthy: snap.notificationHealthy,
                    localNetworkStatusLabel: snap.localNetworkState.displayLabel,
                    localNetworkHealthy: snap.localNetworkHealthy,
                    biometricStatusLabel: snap.biometricState.displayLabel,
                    biometricHealthy: snap.biometricHealthy,
                    backgroundRefreshStatusLabel: snap.backgroundRefreshState.displayLabel,
                    backgroundRefreshHealthy: snap.backgroundRefreshHealthy
                )
            }
            .store(in: &cancellables)
    }

    // MARK: - Action Handlers (ClawBridgeUIViewModel -> Domain Coordinators)

    private func wireActionHandlers() {
        // Dual-Mode Connection & Pairing
        uiViewModel.onSwitchModeHandler = { [weak self] mode in
            guard let self else { return }
            self.settingsStore.setConnectionMode(mode)
            self.connectionCoordinator.switchMode(mode)
        }

        uiViewModel.onToggleAutoNetworkHandler = { [weak self] in
            guard let self else { return }
            self.connectionCoordinator.toggleOrResumeAutoNetworkSwitch()
            self.settingsStore.setAutoNetworkSwitch(self.connectionCoordinator.preferences.autoNetworkSwitch)
        }

        uiViewModel.onSetAutoNetworkEnabledHandler = { [weak self] enabled in
            guard let self else { return }
            self.settingsStore.setAutoNetworkSwitch(enabled)
            self.connectionCoordinator.setAutoNetworkSwitchEnabled(enabled)
        }

        uiViewModel.onTopRefreshHandler = { [weak self] in
            guard let self else { return }
            let st = self.connectionCoordinator.uiState
            if st.socketStatus == .connected && st.paired && st.desktopOnline {
                self.monitorStore.refreshQuota(force: true)
                self.monitorStore.refreshSessions()
                self.monitorStore.refreshApprovals()
                self.monitorStore.refreshModels(force: false)
                self.monitorStore.requestProjectsConfig()
                if let active = self.monitorStore.activeDetail?.session {
                    self.monitorStore.openSession(active)
                }
            } else if st.socketStatus == .connected {
                self.connectionCoordinator.sendPingNow()
            } else {
                self.connectionCoordinator.reconnectNow()
            }
        }

        uiViewModel.onPingOrReconnectHandler = { [weak self] in
            guard let self else { return }
            let st = self.connectionCoordinator.uiState
            if st.socketStatus == .connected {
                self.connectionCoordinator.sendPingNow()
                if st.paired && st.desktopOnline {
                    self.monitorStore.refreshQuota(force: true)
                    self.monitorStore.refreshSessions()
                    self.monitorStore.refreshApprovals()
                }
            } else {
                self.connectionCoordinator.reconnectNow()
            }
        }

        uiViewModel.onSubmitPairCodeHandler = { [weak self] code in
            self?.connectionCoordinator.submitPairingCode(code)
        }

        uiViewModel.onConnectManualLanHandler = { [weak self] rawHost in
            guard let self else { return }
            self.settingsStore.updateLanHostCache(manualHost: rawHost)
            self.connectionCoordinator.connectLanManualHost(rawHost)
        }

        uiViewModel.onSaveRelayConfigHandler = { [weak self] newUrl, trustSelfSigned in
            guard let self else { return }
            let normalized = AppSettingsStore.normalizeRelayURL(newUrl)
            let resolvedTrust = trustSelfSigned || AppSettingsStore.isIPv4RelayHost(normalized)
            // `applyNewRelayConfig` rotates WAN `deviceId` & clears WAN pairing if URL changed, keeping LAN `lanToken` intact
            self.connectionCoordinator.applyNewRelayConfig(url: normalized, trustSelfSigned: resolvedTrust)
            _ = self.settingsStore.updateRelayConfig(newUrlRaw: normalized, trustSelfSigned: resolvedTrust, vault: nil)
            self.syncAppSettingsSnapshot()
        }

        uiViewModel.onUnpairWanHandler = { [weak self] in
            guard let self else { return }
            self.connectionCoordinator.unpairWanOnly()
            self.syncAppSettingsSnapshot()
        }

        uiViewModel.onUnpairLanHandler = { [weak self] in
            guard let self else { return }
            self.connectionCoordinator.unpairLanOnly()
            self.uiViewModel.lanSnapshot = self.connectionCoordinator.getLanPairingSnapshot()
        }

        // Sessions Center & Active Session Detail
        uiViewModel.onRefreshSessionsHandler = { [weak self] in
            guard let self else { return }
            self.monitorStore.refreshSessions()
            self.monitorStore.refreshApprovals()
        }

        uiViewModel.onTogglePinSessionHandler = { [weak self] sessionId in
            self?.settingsStore.togglePinSession(sessionId)
        }

        uiViewModel.onOpenSessionHandler = { [weak self] uiSummary in
            guard let self else { return }
            let existing = self.monitorStore.sessions.first(where: { $0.id == uiSummary.id && $0.source == uiSummary.source })
            let summary: SessionSummary
            if let existing {
                if existing.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !uiSummary.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summary = SessionSummary(
                        id: existing.id,
                        source: existing.source,
                        title: existing.title,
                        project: existing.project,
                        workspacePath: uiSummary.workspacePath,
                        preview: existing.preview,
                        status: existing.status,
                        stepCount: existing.stepCount,
                        subagentCount: existing.subagentCount,
                        runningSubagentCount: existing.runningSubagentCount,
                        updatedAt: existing.updatedAt,
                        currentModelId: existing.currentModelId,
                        currentModelLabel: existing.currentModelLabel,
                        cdpAvailable: existing.cdpAvailable
                    )
                } else {
                    summary = existing
                }
            } else {
                summary = Self.unmapSessionSummary(uiSummary)
            }
            // `MonitorStore.openSession` hydrates 0ms cached/default symbol manifest + dispatches non-blocking `.symbolManifestGet`
            self.monitorStore.openSession(summary)
        }

        uiViewModel.onCloseActiveSessionHandler = { [weak self] in
            self?.monitorStore.closeActiveSession()
        }

        uiViewModel.onRefreshActiveSessionHandler = { [weak self] in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            self.monitorStore.openSession(active)
            self.monitorStore.refreshModels(force: false)
        }

        uiViewModel.onRefreshModelsHandler = { [weak self] force in
            self?.monitorStore.refreshModels(force: force)
        }

        uiViewModel.onRequestSymbolManifestHandler = { [weak self] sessionId, source, workspacePath, force in
            guard let self else { return }
            _ = self.monitorStore.requestSymbolManifest(
                sessionId: sessionId,
                source: source,
                workspacePath: workspacePath,
                force: force
            )
        }

        uiViewModel.onRefreshCurrentSessionSymbolManifestHandler = { [weak self] force in
            guard let self else { return }
            _ = self.monitorStore.refreshCurrentSessionSymbolManifest(force: force)
        }

        uiViewModel.onSelectSessionModelHandler = { [weak self] option in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            self.monitorStore.setSessionModel(
                sessionId: active.id,
                source: active.source,
                modelId: option.modelId,
                modelLabel: option.label
            )
        }

        // Single-gate contract: `SessionDetailView` gates send/quick-command via `onGateWriteActionHandler`
        // BEFORE clearing `draftMessage`, so these handlers dispatch directly post-authorization without
        // triggering a duplicate PIN/Face ID sheet.
        uiViewModel.onSendChatHandler = { [weak self] rawText in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.monitorStore.sendChatMessage(sessionId: active.id, source: active.source, text: trimmed)
        }

        uiViewModel.onSendQuickCommandHandler = { [weak self] commandKey in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            self.monitorStore.sendQuickCommand(
                sessionId: active.id,
                source: active.source,
                commandKey: commandKey
            )
        }

        uiViewModel.onCreateProjectHandler = { [weak self] name, source, modelId, modelLabel, prompt in
            guard let self else { return }
            let trimmedLabel = modelLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedLabel = trimmedLabel.isEmpty
                ? (self.monitorStore.modelsForSource(source).first(where: { $0.modelId == modelId })?.label ?? "")
                : trimmedLabel
            let summary = "在电脑创建新项目文件夹：\(name)"
            self.approvalCoordinator.gateOutgoingSend(
                requirePinForSend: self.settingsStore.settings.requirePinForSend,
                summary: summary
            ) { [weak self] in
                self?.monitorStore.createNewProject(
                    projectName: name,
                    source: source,
                    modelId: modelId,
                    modelLabel: resolvedLabel,
                    initialPrompt: prompt,
                    customRootDir: ""
                )
            }
        }

        uiViewModel.onClearProjectErrorHandler = { [weak self] in
            self?.monitorStore.clearProjectCreationError()
        }

        uiViewModel.onSaveProjectsRootHandler = { [weak self] newDir, resetDefault in
            self?.monitorStore.updateProjectsRootDir(newDir, resetDefault: resetDefault)
        }

        uiViewModel.onClearWorkspaceFeedbackHandler = { [weak self] in
            self?.monitorStore.clearWorkspaceConfigFeedback()
        }

        // Security-Scoped Attachment Inspection, 256 KB Upload & Artifact Export
        uiViewModel.onInspectPickedFileHandler = { [weak self] fileURL, forceImage in
            guard let self else { return nil }
            do {
                let meta = try SecurityScopedFileReader.inspect(fileURL: fileURL)
                return UIStagedAttachment(
                    fileURL: meta.fileURL,
                    fileName: meta.fileName,
                    mimeType: meta.mimeType,
                    sizeBytes: meta.sizeBytes,
                    isImage: forceImage || meta.isImage
                )
            } catch {
                if let fallback = self.monitorStore.inspectAttachment(fileURL: fileURL, forceImageFlag: forceImage) {
                    return UIStagedAttachment(
                        fileURL: fallback.fileURL,
                        fileName: fallback.fileName,
                        mimeType: fallback.mimeType,
                        sizeBytes: fallback.sizeBytes,
                        isImage: fallback.isImage
                    )
                }
                self.uiViewModel.actionFeedback = UIActionFeedbackSnapshot(
                    sending: false,
                    banner: error.localizedDescription,
                    isError: true,
                    seq: Int64(Date().timeIntervalSince1970 * 1000)
                )
                return nil
            }
        }

        // Single-gate contract: `SessionDetailView` gates both "仅存电脑" and "上传并发送" via `onGateWriteActionHandler`
        // BEFORE clearing `stagedAttachment` / `draftMessage`, so this handler executes directly post-authorization.
        uiViewModel.onUploadAttachmentHandler = { [weak self] uiAttachment, deliverToChat, promptText in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            let staged = StagedAttachmentUi(
                fileURL: uiAttachment.fileURL,
                fileName: uiAttachment.fileName,
                mimeType: uiAttachment.mimeType,
                sizeBytes: uiAttachment.sizeBytes,
                isImage: uiAttachment.isImage
            )
            Task { @MainActor [weak self] in
                guard let monitorStore = self?.monitorStore else { return }
                await monitorStore.uploadAttachmentToDesktop(
                    sessionId: active.id,
                    source: active.source,
                    attachment: staged,
                    deliverToChat: deliverToChat,
                    promptText: promptText
                )
            }
        }

        uiViewModel.onRequestArtifactPreviewHandler = { [weak self] uiItem in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            let item = ArtifactItem(
                artifactId: uiItem.artifactId,
                name: uiItem.name,
                kind: uiItem.kind,
                mimeType: uiItem.mimeType,
                sizeBytes: uiItem.sizeBytes,
                updatedAt: uiItem.updatedAt,
                addLines: uiItem.addLines,
                delLines: uiItem.delLines,
                filePath: uiItem.filePath
            )
            self.monitorStore.requestArtifactPreview(sessionId: active.id, item: item)
        }

        uiViewModel.onDismissArtifactPreviewHandler = { [weak self] in
            self?.monitorStore.dismissPreview()
        }

        uiViewModel.onDownloadArtifactHandler = { [weak self] artifactId, fileName in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            self.monitorStore.requestArtifactDownload(
                sessionId: active.id,
                artifactId: artifactId,
                fileName: fileName
            )
        }

        uiViewModel.onDirectFileDownloadHandler = { [weak self] filePath, displayName in
            guard let self, let active = self.monitorStore.activeDetail?.session else { return }
            self.monitorStore.requestDirectFileDownload(
                sessionId: active.id,
                filePath: filePath,
                displayName: displayName
            )
        }

        uiViewModel.onOpenDownloadedFileHandler = { [weak self] fileURL, mimeType in
            guard let self else { return }
            let disposition = ArtifactSystemExporter.evaluateOpenDisposition(fileURL: fileURL, mimeType: mimeType)
            switch disposition {
            case let .quickLookPreview(url):
                self.uiViewModel.activeFileExportModal = (url: url, isBlockedExecutable: false, message: "quick_look")
            case let .systemShareSheet(url):
                self.uiViewModel.activeFileExportModal = (url: url, isBlockedExecutable: false, message: "share_sheet")
            case let .blockedExecutableInstall(url, _, userMessage):
                self.uiViewModel.activeFileExportModal = (url: url, isBlockedExecutable: true, message: userMessage)
            }
        }

        uiViewModel.onClearActionFeedbackHandler = { [weak self] in
            self?.monitorStore.clearActionFeedback()
            self?.approvalCoordinator.clearFeedbackBanner()
        }

        uiViewModel.onClearUploadBannerHandler = { [weak self] in
            self?.monitorStore.clearUploadBanner()
        }

        uiViewModel.onClearDownloadBannerHandler = { [weak self] in
            self?.monitorStore.clearDownloadBanner()
        }

        // Drafts & Reading Scroll Position Memory
        uiViewModel.onSaveSessionDraftHandler = { [weak self] sessionId, draft in
            self?.settingsStore.saveSessionDraft(sessionId, draft: draft)
        }

        uiViewModel.onClearSessionDraftHandler = { [weak self] sessionId in
            self?.settingsStore.clearSessionDraft(sessionId)
        }

        uiViewModel.onLoadScrollPositionHandler = { [weak self] sessionId in
            guard let saved = self?.settingsStore.getSessionScrollPosition(sessionId) else { return nil }
            return UISavedScrollPosition(
                anchorMessageId: saved.anchorMessageId,
                index: saved.index,
                offset: saved.offset
            )
        }

        uiViewModel.onSaveScrollPositionHandler = { [weak self] sessionId, anchorId, index, offset in
            self?.settingsStore.saveSessionScrollPosition(
                sessionId: sessionId,
                anchorMessageId: anchorId,
                index: index,
                offset: offset
            )
        }

        // Security Approvals, Mandatory 4-6 Digit PIN & `hasPin`-Gated Biometrics
        uiViewModel.onRequestApproveItemHandler = { [weak self] item in
            self?.approvalCoordinator.requestApprove(item.approvalId)
        }

        uiViewModel.onRequestRejectItemHandler = { [weak self] item in
            self?.approvalCoordinator.requestReject(item.approvalId)
        }

        uiViewModel.onGateWriteActionHandler = { [weak self] title, subtitle, action in
            guard let self else { return }
            self.approvalCoordinator.gateOutgoingSend(
                requirePinForSend: self.settingsStore.settings.requirePinForSend,
                summary: subtitle.isEmpty ? title : subtitle,
                onAuthorized: action
            )
        }

        uiViewModel.onTriggerBiometricInGateHandler = { [weak self] in
            guard let self else { return }
            await self.approvalCoordinator.triggerBiometricInActivePrompt()
            self.syncAppSettingsSnapshot()
        }

        uiViewModel.onSubmitPinInGateHandler = { [weak self] rawPin in
            guard let self else { return }
            self.approvalCoordinator.submitPinInActivePrompt(rawPin)
            let nowHasPin = self.pinManager.hasPin
            self.settingsStore.updatePreferences(hasPinConfigured: nowHasPin)
            self.sharedContainer.syncHasPinSummary(nowHasPin)
            self.syncAppSettingsSnapshot()
            Task { [weak self] in
                guard let self else { return }
                await self.permissionDiagnostics.refresh(hasPinConfigured: nowHasPin)
            }
        }

        uiViewModel.onConfirmSecondaryRejectHandler = { [weak self] in
            self?.approvalCoordinator.confirmSecondaryRejectWithoutPin()
        }

        uiViewModel.onDismissSecurityGateHandler = { [weak self] in
            self?.approvalCoordinator.dismissActivePrompt()
        }

        // Theme Engine (Dark/Light + 10 Presets + 6-Section 2D HSV Color Picker)
        uiViewModel.onSetDarkModeHandler = { [weak self] isDark in
            self?.settingsStore.setDarkMode(isDark)
        }

        uiViewModel.onToggleDarkModeHandler = { [weak self] in
            self?.settingsStore.toggleDarkMode()
        }

        uiViewModel.onApplyPresetHandler = { [weak self] preset in
            guard let self else { return }
            let isDarkPreset: Bool
            if ClawThemePresets.darkPresets.contains(where: { $0.id == preset.id }) {
                isDarkPreset = true
            } else if ClawThemePresets.lightPresets.contains(where: { $0.id == preset.id }) {
                isDarkPreset = false
            } else {
                isDarkPreset = self.settingsStore.settings.isDarkMode
            }
            self.settingsStore.setDarkMode(isDarkPreset)
            self.settingsStore.applyThemePreset(
                isDark: isDarkPreset,
                presetId: preset.id,
                overridesSerialized: preset.overrides.serialize()
            )
        }

        uiViewModel.onUpdateSectionColorHandler = { [weak self] sectionKey, argb in
            guard let self else { return }
            let hex = argb.map { ClawColorMath.formatHex($0) }
            self.settingsStore.updateSectionColor(
                isDark: self.settingsStore.settings.isDarkMode,
                sectionKey: sectionKey.rawValue,
                hexRRGGBB: hex
            )
        }

        uiViewModel.onResetModeColorsHandler = { [weak self] in
            guard let self else { return }
            self.settingsStore.resetCurrentModeColors(isDark: self.settingsStore.settings.isDarkMode)
        }

        // Settings Security PIN, Face ID Toggle, Notification Preferences & Sanitized Diagnostics
        uiViewModel.onSaveOrChangePinHandler = { [weak self] oldPinOpt, newPin in
            guard let self else { return .failure("服务尚未就绪") }
            let cleanNew = newPin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PinSecurityManager.isValidPinFormat(cleanNew) else {
                return .failure("安全 PIN 必须为 4–6 位纯数字")
            }

            do {
                if self.pinManager.isPinStoreCorrupted {
                    let remSec = self.pinManager.remainingLockoutSeconds()
                    if remSec > 0 {
                        return .failure("安全存储处于冷却保护中，请等待 \(remSec) 秒后重新设置 PIN")
                    }
                    let receipt = try self.pinManager.recoverCorruptedPinStoreBySettingNewPin(cleanNew)
                    _ = self.biometricService.rebindCurrentBiometricDomainState(using: receipt)
                } else if self.pinManager.hasPin {
                    let cleanOld = (oldPinOpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanOld.isEmpty else {
                        return .failure("修改 PIN 前请先输入原 4–6 位安全 PIN")
                    }
                    let outcome = try self.pinManager.changePin(currentPin: cleanOld, newPin: cleanNew)
                    switch outcome {
                    case .verified(let receipt):
                        _ = self.biometricService.rebindCurrentBiometricDomainState(using: receipt)
                    case .notConfigured:
                        let receipt = try self.pinManager.setupInitialPin(cleanNew)
                        _ = self.biometricService.rebindCurrentBiometricDomainState(using: receipt)
                    case .corruptedStorage:
                        let receipt = try self.pinManager.recoverCorruptedPinStoreBySettingNewPin(cleanNew)
                        _ = self.biometricService.rebindCurrentBiometricDomainState(using: receipt)
                    case .invalidFormat:
                        return .failure("原安全 PIN 格式不正确")
                    case .invalidPin(let remaining):
                        return .failure("原 PIN 校验错误，还可重试 \(remaining) 次")
                    case .lockedOut(let remainingSeconds):
                        return .failure("连续错误过多，请等待 \(remainingSeconds) 秒后再试")
                    }
                } else {
                    let receipt = try self.pinManager.setupInitialPin(cleanNew)
                    _ = self.biometricService.rebindCurrentBiometricDomainState(using: receipt)
                }

                self.settingsStore.updatePreferences(hasPinConfigured: true)
                self.sharedContainer.syncHasPinSummary(true)
                self.syncAppSettingsSnapshot()
                Task { [weak self] in
                    await self?.permissionDiagnostics.refresh(hasPinConfigured: true)
                }
                return .success(())
            } catch {
                return .failure(ProtocolMessageError(error.localizedDescription))
            }
        }

        uiViewModel.onSetBiometricUnlockHandler = { [weak self] enabled in
            guard let self else { return false }
            // Hard Iron Rule: Face ID / Touch ID cannot be enabled when `hasPin == false`
            guard self.pinManager.hasPin else { return false }
            let ok = self.biometricService.setBiometricUnlockEnabled(enabled)
            if ok {
                self.settingsStore.updatePreferences(biometricUnlockEnabled: enabled, hasPinConfigured: true)
                self.syncSharedNotificationPreferences(from: self.settingsStore.settings)
                self.syncAppSettingsSnapshot()
                Task { [weak self] in
                    await self?.permissionDiagnostics.refresh(hasPinConfigured: true)
                }
            }
            return ok
        }

        uiViewModel.onUpdatePrefsHandler = { [weak self] reqPinSend, notifs, taskDone, dnd, dndStart, dndEnd in
            guard let self else { return }
            self.settingsStore.updatePreferences(
                hasPinConfigured: self.pinManager.hasPin,
                requirePinForSend: reqPinSend,
                notificationsEnabled: notifs,
                taskDoneNotifyEnabled: taskDone,
                dndEnabled: dnd,
                dndStart: dndStart,
                dndEnd: dndEnd
            )
            self.syncSharedNotificationPreferences(from: self.settingsStore.settings)
            self.syncAppSettingsSnapshot()
        }

        uiViewModel.onRefreshLogsHandler = { [weak self] in
            guard let self else { return }
            self.uiViewModel.sanitizedLogLines = self.logger.recentLines()
        }

        uiViewModel.onExportLogsURLHandler = { [weak self] in
            guard let self else { return nil }
            let st = self.connectionCoordinator.uiState
            return try? self.logger.exportToTemporaryFile(
                headerMeta: [
                    "connectionMode": st.connectionMode.rawValue,
                    "socketStatus": st.socketStatus.rawValue,
                    "paired": "\(st.paired)",
                    "desktopOnline": "\(st.desktopOnline)",
                ]
            )
        }

        uiViewModel.onRefreshPermissionsHandler = { [weak self] in
            guard let self else { return }
            let hasPin = self.pinManager.hasPin
            Task { [weak self] in
                guard let self else { return }
                if self.permissionDiagnostics.snapshot.notificationState == .notDetermined {
                    _ = await self.permissionDiagnostics.requestNotificationAuthorization()
                }
                await self.permissionDiagnostics.refresh(hasPinConfigured: hasPin)
            }
        }

        uiViewModel.onOpenSystemSettingsHandler = { [weak self] in
            self?.permissionDiagnostics.openSystemSettings()
        }
    }

    // MARK: - Snapshot & Timer Helpers

    public func syncAppSettingsSnapshot(
        explicitSettings: AppSettings? = nil,
        latestConnectionState: ConnectionUiState? = nil
    ) {
        let s = explicitSettings ?? settingsStore.settings
        let conn = latestConnectionState ?? connectionCoordinator.uiState
        let wanCred = vault.wanSnapshot()
        let hasPin = pinManager.hasPin
        let bioKind = biometricService.biometricType
        let hwAvail = biometricService.isHardwareBiometryAvailable
        let bioEnabled = hasPin && biometricService.isBiometricUnlockEnabled

        let theme = ClawThemeConfig(
            isDarkMode: s.isDarkMode,
            darkOverrides: SectionColorOverrides.deserialize(s.darkOverridesRaw),
            lightOverrides: SectionColorOverrides.deserialize(s.lightOverridesRaw)
        )

        uiViewModel.appSettings = UIAppSettingsSnapshot(
            deviceId: wanCred.deviceId,
            relayUrl: s.relayUrl,
            trustSelfSigned: s.trustSelfSigned,
            isWanPaired: wanCred.isPaired,
            pairedBridgeId: wanCred.pairedBridgeId,
            hasPin: hasPin,
            biometricUnlockEnabled: bioEnabled,
            biometricHardwareKind: bioKind == .none ? .faceID : bioKind,
            isHardwareBiometryAvailable: hwAvail,
            requirePinForSend: s.requirePinForSend,
            notificationsEnabled: s.notificationsEnabled,
            taskDoneNotifyEnabled: s.taskDoneNotifyEnabled,
            dndEnabled: s.dndEnabled,
            dndStart: s.dndStart,
            dndEnd: s.dndEnd,
            pinnedSessionIds: s.pinnedSessionIds,
            projectsRootDir: s.projectsRootDir,
            autoNetworkSwitch: conn.autoNetworkSwitch,
            themeConfig: theme
        )
    }

    private func syncSharedNotificationPreferences(from settings: AppSettings) {
        let hasPin = pinManager.hasPin
        let prefs = PlatformNotificationPreferences(
            notificationsEnabled: settings.notificationsEnabled,
            taskDoneNotifyEnabled: settings.taskDoneNotifyEnabled,
            dndEnabled: settings.dndEnabled,
            dndStart: settings.dndStart,
            dndEnd: settings.dndEnd,
            requirePinForSend: settings.requirePinForSend,
            biometricUnlockEnabled: hasPin && biometricService.isBiometricUnlockEnabled,
            hasPinConfigured: hasPin
        )
        sharedContainer.saveNotificationPreferences(prefs)
    }

    private func manageLockoutCountdownTimer(for prompt: ActiveSecurityPrompt?) {
        lockoutTaskBag.cancel()
        guard let prompt, case .lockedOut = prompt.step else { return }

        let nextTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                self.approvalCoordinator.refreshActivePromptLockoutState()
                if case .lockedOut = self.approvalCoordinator.activePrompt?.step {
                    continue
                }
                break
            }
        }
        lockoutTaskBag.replace(nextTask)
    }

    private func mapSecurityPrompt(_ prompt: ActiveSecurityPrompt) -> UISecurityGateState {
        let purpose: UISecurityGatePurpose
        switch prompt.purpose {
        case let .approveHighRisk(item, forced):
            purpose = .highRiskApprove(
                item: Self.mapPendingApproval(item),
                forcedByBridgePinRequired: forced
            )
        case let .rejectOperation(item):
            if prompt.step == .confirmRejectSecondary {
                purpose = .confirmRejectSecondaryWithoutPin(item: Self.mapPendingApproval(item))
            } else {
                purpose = .confirmRejectWithPin(item: Self.mapPendingApproval(item))
            }
        case let .preSendWriteGate(summary):
            purpose = .outgoingWriteGate(
                title: prompt.title,
                subtitle: summary.isEmpty ? prompt.subtitle : summary
            )
        }

        let hasPin = pinManager.hasPin && prompt.step != .setupPinRequired
        let bioKind: BiometricHardwareKind = {
            if case let .awaitingBiometricOrPin(kind) = prompt.step {
                return kind
            }
            let hw = biometricService.biometricType
            return hw == .none ? .faceID : hw
        }()

        let lockoutSec: Int = {
            if case let .lockedOut(rem) = prompt.step {
                return rem
            }
            return 0
        }()

        let fallbackHint: String? = {
            if case let .awaitingPinEntry(reason?) = prompt.step {
                return reason.userFacingHint
            }
            return nil
        }()

        return UISecurityGateState(
            id: prompt.promptId,
            purpose: purpose,
            hasPinConfigured: hasPin,
            biometricKind: bioKind,
            canUseBiometricsNow: hasPin && prompt.showsBiometricButton,
            lockoutRemainingSeconds: lockoutSec,
            biometricFallbackHint: fallbackHint,
            pinErrorMessage: prompt.errorMessage
        )
    }

    // MARK: - Pure Model Mappers

    private static func mapQuotaBucket(_ b: QuotaBucket) -> UIQuotaBucketSnapshot {
        UIQuotaBucketSnapshot(
            bucketId: b.bucketId,
            window: b.window,
            remainingPercent: b.remainingPercent,
            usedPercent: b.usedPercent,
            remainingFraction: b.remainingFraction,
            resetAt: b.resetAt
        )
    }

    private static func mapQuotaGroup(_ g: QuotaGroup) -> UIQuotaGroupSnapshot {
        UIQuotaGroupSnapshot(
            title: g.title,
            description: g.description,
            window5h: g.window5h.map(mapQuotaBucket),
            window7d: g.window7d.map(mapQuotaBucket)
        )
    }

    private static func mapQuotaDashboard(_ s: QuotaDashboardState) -> UIQuotaDashboardSnapshot {
        UIQuotaDashboardSnapshot(
            available: s.available,
            planName: s.planName,
            tierCode: s.tierCode,
            fetchedAt: s.fetchedAt,
            fromCache: s.fromCache,
            error: s.error,
            gemini: s.gemini.map(mapQuotaGroup),
            claudeGpt: s.claudeGpt.map(mapQuotaGroup),
            codexOpenAi: s.codexOpenAi.map { codex in
                UICodexQuotaSnapshot(
                    available: codex.available,
                    planName: codex.planName,
                    planType: codex.planType,
                    fetchedAt: codex.fetchedAt,
                    resetCreditsCount: codex.resetCreditsCount,
                    window5h: codex.window5h.map(mapQuotaBucket),
                    window7d: codex.window7d.map(mapQuotaBucket)
                )
            },
            dshQuota: s.dshQuota.map { dsh in
                UIDshQuotaSnapshot(
                    available: dsh.available,
                    pausedBySafetyGate: dsh.pausedBySafetyGate,
                    planName: dsh.planName,
                    accountLabel: dsh.accountLabel,
                    cnyBalance: dsh.cnyBalance,
                    usdBalance: dsh.usdBalance,
                    bonusBalance: dsh.bonusBalance,
                    fetchedAt: dsh.fetchedAt
                )
            }
        )
    }

    private static func mapModelOption(_ m: ModelOption) -> UIModelOption {
        UIModelOption(
            modelId: m.modelId,
            label: m.label,
            source: m.source,
            tag: m.tag,
            description: m.description,
            remainingPercent: m.remainingPercent
        )
    }

    private static func mapSessionSummary(_ s: SessionSummary) -> UISessionSummary {
        UISessionSummary(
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
            currentModelLabel: s.currentModelLabel
        )
    }

    private static func unmapSessionSummary(_ s: UISessionSummary) -> SessionSummary {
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
            currentModelLabel: s.currentModelLabel
        )
    }

    private static func mapSessionDetail(_ d: SessionDetailState) -> UISessionDetailSnapshot {
        UISessionDetailSnapshot(
            session: mapSessionSummary(d.session),
            cdpAvailable: d.cdpAvailable,
            availableModels: d.availableModels.map(mapModelOption),
            messages: d.messages.map { m in
                UIChatMessage(
                    id: m.id,
                    role: m.role,
                    text: m.text,
                    thinkingSummary: m.thinkingSummary,
                    toolSteps: m.toolSteps,
                    status: m.status,
                    ts: m.ts
                )
            },
            subagents: d.subagents.map { sub in
                UISubagentItem(
                    id: sub.id,
                    agentName: sub.agentName,
                    role: sub.role,
                    status: sub.status,
                    stepCount: sub.stepCount,
                    preview: sub.preview,
                    updatedAt: sub.updatedAt
                )
            },
            artifacts: d.artifacts.map { art in
                UIArtifactItem(
                    artifactId: art.artifactId,
                    name: art.name,
                    kind: art.kind,
                    mimeType: art.mimeType,
                    sizeBytes: art.sizeBytes,
                    updatedAt: art.updatedAt,
                    addLines: art.addLines,
                    delLines: art.delLines,
                    filePath: art.filePath
                )
            },
            loading: d.loading,
            syncing: d.syncing,
            fromCache: d.fromCache
        )
    }

    private static func mapSessionMetrics(_ m: SessionMetricsPayload) -> UISessionMetricsSnapshot {
        UISessionMetricsSnapshot(
            enabled: m.enabled,
            available: m.available,
            sessionId: m.sessionId,
            source: m.source,
            model: m.model,
            modelId: m.modelId,
            state: m.state,
            dataSource: m.dataSource,
            ttftMs: m.ttftMs,
            ttftEstimated: m.ttftEstimated,
            decodeTps: m.decodeTps,
            decodeTpsEstimated: m.decodeTpsEstimated,
            e2eTps: m.e2eTps,
            e2eTpsEstimated: m.e2eTpsEstimated,
            tpsWindowSec: m.tpsWindowSec,
            outputTokens: m.outputTokens,
            outputTokensEstimated: m.outputTokensEstimated,
            thinkingTokens: m.thinkingTokens,
            responseTokens: m.responseTokens,
            contextUsed: m.contextUsed,
            contextMax: m.contextMax,
            contextPct: m.contextPct,
            cacheHitPct: m.cacheHitPct,
            estCostReply: m.estCostReply,
            estCostSession: m.estCostSession,
            costEstimated: m.costEstimated,
            priceDefaulted: m.priceDefaulted,
            pricingLabel: m.pricingLabel,
            pricingUpdatedAt: m.pricingUpdatedAt,
            replyTurns: m.replyTurns,
            sessionTurns: m.sessionTurns,
            ts: m.ts
        )
    }

    private static func mapArtifactPreview(_ p: ArtifactPreviewState) -> UIArtifactPreviewSnapshot {
        UIArtifactPreviewSnapshot(
            loading: p.loading,
            artifactId: p.artifactId,
            name: p.name,
            kind: p.kind,
            mimeType: p.mimeType,
            imageData: p.imageData,
            textContent: p.textContent,
            addLines: p.addLines,
            delLines: p.delLines,
            canDownload: p.canDownload,
            error: p.error
        )
    }

    private static func mapPendingApproval(_ a: PendingApproval) -> UIPendingApprovalItem {
        UIPendingApprovalItem(
            approvalId: a.approvalId,
            sessionId: a.sessionId,
            source: a.source,
            project: a.project,
            title: a.title,
            commandPreview: a.commandPreview,
            riskLevel: a.riskLevel,
            ts: a.ts
        )
    }
}
