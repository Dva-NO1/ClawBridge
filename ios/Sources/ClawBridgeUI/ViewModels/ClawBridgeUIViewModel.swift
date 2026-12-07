import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet
import ClawBridgeCore
import ClawBridgeSecurity

// MARK: - Immutable UI Presentation Snapshots (1:1 Aligned with Android Models.kt & Alignment Spec v1.1)

public struct UIQuotaBucketSnapshot: Sendable, Equatable {
    public let bucketId: String
    public let window: String
    public let remainingPercent: Int
    public let usedPercent: Int
    public let remainingFraction: Double
    public let resetAt: Int64?

    public init(
        bucketId: String = "",
        window: String = "",
        remainingPercent: Int = 0,
        usedPercent: Int = 0,
        remainingFraction: Double = 0,
        resetAt: Int64? = nil
    ) {
        self.bucketId = bucketId
        self.window = window
        self.remainingPercent = min(max(remainingPercent, 0), 100)
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.remainingFraction = min(max(remainingFraction, 0), 1)
        self.resetAt = resetAt
    }
}

public struct UIQuotaGroupSnapshot: Sendable, Equatable {
    public let title: String
    public let description: String
    public let window5h: UIQuotaBucketSnapshot?
    public let window7d: UIQuotaBucketSnapshot?

    public init(
        title: String,
        description: String = "",
        window5h: UIQuotaBucketSnapshot? = nil,
        window7d: UIQuotaBucketSnapshot? = nil
    ) {
        self.title = title
        self.description = description
        self.window5h = window5h
        self.window7d = window7d
    }
}

public struct UICodexQuotaSnapshot: Sendable, Equatable {
    public let available: Bool
    public let planName: String
    public let planType: String
    public let fetchedAt: Int64?
    public let resetCreditsCount: Int
    public let window5h: UIQuotaBucketSnapshot?
    public let window7d: UIQuotaBucketSnapshot?

    public init(
        available: Bool = false,
        planName: String = "OpenAI",
        planType: String = "plus",
        fetchedAt: Int64? = nil,
        resetCreditsCount: Int = 0,
        window5h: UIQuotaBucketSnapshot? = nil,
        window7d: UIQuotaBucketSnapshot? = nil
    ) {
        self.available = available
        self.planName = planName
        self.planType = planType
        self.fetchedAt = fetchedAt
        self.resetCreditsCount = resetCreditsCount
        self.window5h = window5h
        self.window7d = window7d
    }
}

public struct UIDshQuotaSnapshot: Sendable, Equatable {
    public let available: Bool
    public let pausedBySafetyGate: Bool
    public let planName: String
    public let accountLabel: String
    public let cnyBalance: String?
    public let usdBalance: String?
    public let bonusBalance: String?
    public let fetchedAt: Int64?

    public init(
        available: Bool = false,
        pausedBySafetyGate: Bool = false,
        planName: String = "DeepSeek Harness",
        accountLabel: String = "",
        cnyBalance: String? = nil,
        usdBalance: String? = nil,
        bonusBalance: String? = nil,
        fetchedAt: Int64? = nil
    ) {
        self.available = available
        self.pausedBySafetyGate = pausedBySafetyGate
        self.planName = planName
        self.accountLabel = accountLabel
        self.cnyBalance = cnyBalance
        self.usdBalance = usdBalance
        self.bonusBalance = bonusBalance
        self.fetchedAt = fetchedAt
    }
}

public struct UIQuotaDashboardSnapshot: Sendable, Equatable {
    public var available: Bool
    public var planName: String
    public var tierCode: String
    public var fetchedAt: Int64?
    public var fromCache: Bool
    public var error: String?
    public var gemini: UIQuotaGroupSnapshot?
    public var claudeGpt: UIQuotaGroupSnapshot?
    public var codexOpenAi: UICodexQuotaSnapshot?
    public var dshQuota: UIDshQuotaSnapshot?

    public init(
        available: Bool = false,
        planName: String = "Antigravity",
        tierCode: String = "",
        fetchedAt: Int64? = nil,
        fromCache: Bool = false,
        error: String? = nil,
        gemini: UIQuotaGroupSnapshot? = nil,
        claudeGpt: UIQuotaGroupSnapshot? = nil,
        codexOpenAi: UICodexQuotaSnapshot? = nil,
        dshQuota: UIDshQuotaSnapshot? = nil
    ) {
        self.available = available
        self.planName = planName
        self.tierCode = tierCode
        self.fetchedAt = fetchedAt
        self.fromCache = fromCache
        self.error = error
        self.gemini = gemini
        self.claudeGpt = claudeGpt
        self.codexOpenAi = codexOpenAi
        self.dshQuota = dshQuota
    }

    public func isStale(nowMs: Int64) -> Bool {
        guard let ts = fetchedAt else { return true }
        return (nowMs - ts) > ProtocolConstants.quotaStaleThresholdMs
    }
}

public struct UIModelOption: Identifiable, Sendable, Equatable {
    public var id: String { "\(source):\(modelId)" }
    public let modelId: String
    public let label: String
    public let source: String
    public let tag: String
    public let description: String
    public let remainingPercent: Int?

    public init(
        modelId: String,
        label: String,
        source: String,
        tag: String = "",
        description: String = "",
        remainingPercent: Int? = nil
    ) {
        self.modelId = modelId
        self.label = label
        self.source = source
        self.tag = tag
        self.description = description
        self.remainingPercent = remainingPercent
    }
}

public struct UISessionSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let source: String
    public let title: String
    public let project: String
    public let workspacePath: String
    public let preview: String
    public let status: String
    public let stepCount: Int
    public let subagentCount: Int
    public let runningSubagentCount: Int
    public let updatedAt: Int64
    public let currentModelId: String
    public let currentModelLabel: String

    public init(
        id: String,
        source: String,
        title: String,
        project: String,
        workspacePath: String = "",
        preview: String = "",
        status: String = "done",
        stepCount: Int = 0,
        subagentCount: Int = 0,
        runningSubagentCount: Int = 0,
        updatedAt: Int64 = 0,
        currentModelId: String = "",
        currentModelLabel: String = ""
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.project = project
        self.workspacePath = workspacePath
        self.preview = preview
        self.status = status
        self.stepCount = stepCount
        self.subagentCount = subagentCount
        self.runningSubagentCount = runningSubagentCount
        self.updatedAt = updatedAt
        self.currentModelId = currentModelId
        self.currentModelLabel = currentModelLabel
    }
}

public struct UIChatMessage: Identifiable, Sendable, Equatable {
    public let id: String
    public let role: String
    public let text: String
    public let thinkingSummary: String
    public let toolSteps: [String]
    public let status: String
    public let ts: Int64

    public init(
        id: String,
        role: String,
        text: String,
        thinkingSummary: String = "",
        toolSteps: [String] = [],
        status: String = "done",
        ts: Int64 = 0
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinkingSummary = thinkingSummary
        self.toolSteps = toolSteps
        self.status = status
        self.ts = ts
    }
}

public struct UISubagentItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let agentName: String
    public let role: String
    public let status: String
    public let stepCount: Int
    public let preview: String
    public let updatedAt: Int64

    public init(
        id: String,
        agentName: String,
        role: String,
        status: String,
        stepCount: Int,
        preview: String,
        updatedAt: Int64
    ) {
        self.id = id
        self.agentName = agentName
        self.role = role
        self.status = status
        self.stepCount = stepCount
        self.preview = preview
        self.updatedAt = updatedAt
    }
}

public struct UIArtifactItem: Identifiable, Sendable, Equatable {
    public var id: String { artifactId }
    public let artifactId: String
    public let name: String
    public let kind: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let updatedAt: Int64
    public let addLines: Int
    public let delLines: Int
    public let filePath: String

    public init(
        artifactId: String,
        name: String,
        kind: String,
        mimeType: String = "application/octet-stream",
        sizeBytes: Int64 = 0,
        updatedAt: Int64 = 0,
        addLines: Int = 0,
        delLines: Int = 0,
        filePath: String = ""
    ) {
        self.artifactId = artifactId
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.updatedAt = updatedAt
        self.addLines = addLines
        self.delLines = delLines
        self.filePath = filePath
    }
}

public struct UISessionDetailSnapshot: Sendable, Equatable {
    public let session: UISessionSummary
    public let cdpAvailable: Bool
    public let availableModels: [UIModelOption]
    public let messages: [UIChatMessage]
    public let subagents: [UISubagentItem]
    public let artifacts: [UIArtifactItem]
    public let loading: Bool
    public let syncing: Bool
    public let fromCache: Bool

    public init(
        session: UISessionSummary,
        cdpAvailable: Bool = false,
        availableModels: [UIModelOption] = [],
        messages: [UIChatMessage] = [],
        subagents: [UISubagentItem] = [],
        artifacts: [UIArtifactItem] = [],
        loading: Bool = false,
        syncing: Bool = false,
        fromCache: Bool = false
    ) {
        self.session = session
        self.cdpAvailable = cdpAvailable
        self.availableModels = availableModels
        self.messages = messages
        self.subagents = subagents
        self.artifacts = artifacts
        self.loading = loading
        self.syncing = syncing
        self.fromCache = fromCache
    }
}

public struct UISessionMetricsSnapshot: Sendable, Equatable {
    public let enabled: Bool
    public let available: Bool
    public let sessionId: String
    public let source: String
    public let model: String
    public let modelId: String
    public let state: String
    public let dataSource: String
    public let ttftMs: Int64?
    public let ttftEstimated: Bool
    public let decodeTps: Double?
    public let decodeTpsEstimated: Bool
    public let e2eTps: Double?
    public let e2eTpsEstimated: Bool
    public let tpsWindowSec: Int
    public let outputTokens: Int64
    public let outputTokensEstimated: Bool
    public let thinkingTokens: Int64?
    public let responseTokens: Int64?
    public let contextUsed: Int64?
    public let contextMax: Int64?
    public let contextPct: Double?
    public let cacheHitPct: Double?
    public let estCostReply: Double?
    public let estCostSession: Double?
    public let costEstimated: Bool
    public let priceDefaulted: Bool
    public let pricingLabel: String
    public let pricingUpdatedAt: String
    public let replyTurns: Int
    public let sessionTurns: Int
    public let ts: Int64

    public init(
        enabled: Bool = true,
        available: Bool = false,
        sessionId: String = "",
        source: String = "",
        model: String = "",
        modelId: String = "",
        state: String = "idle",
        dataSource: String = "none",
        ttftMs: Int64? = nil,
        ttftEstimated: Bool = false,
        decodeTps: Double? = nil,
        decodeTpsEstimated: Bool = false,
        e2eTps: Double? = nil,
        e2eTpsEstimated: Bool = false,
        tpsWindowSec: Int = 3,
        outputTokens: Int64 = 0,
        outputTokensEstimated: Bool = false,
        thinkingTokens: Int64? = nil,
        responseTokens: Int64? = nil,
        contextUsed: Int64? = nil,
        contextMax: Int64? = nil,
        contextPct: Double? = nil,
        cacheHitPct: Double? = nil,
        estCostReply: Double? = nil,
        estCostSession: Double? = nil,
        costEstimated: Bool = false,
        priceDefaulted: Bool = false,
        pricingLabel: String = "",
        pricingUpdatedAt: String = "",
        replyTurns: Int = 0,
        sessionTurns: Int = 0,
        ts: Int64 = 0
    ) {
        self.enabled = enabled
        self.available = available
        self.sessionId = sessionId
        self.source = source
        self.model = model
        self.modelId = modelId
        self.state = state
        self.dataSource = dataSource
        self.ttftMs = ttftMs
        self.ttftEstimated = ttftEstimated
        self.decodeTps = decodeTps
        self.decodeTpsEstimated = decodeTpsEstimated
        self.e2eTps = e2eTps
        self.e2eTpsEstimated = e2eTpsEstimated
        self.tpsWindowSec = tpsWindowSec
        self.outputTokens = outputTokens
        self.outputTokensEstimated = outputTokensEstimated
        self.thinkingTokens = thinkingTokens
        self.responseTokens = responseTokens
        self.contextUsed = contextUsed
        self.contextMax = contextMax
        self.contextPct = contextPct
        self.cacheHitPct = cacheHitPct
        self.estCostReply = estCostReply
        self.estCostSession = estCostSession
        self.costEstimated = costEstimated
        self.priceDefaulted = priceDefaulted
        self.pricingLabel = pricingLabel
        self.pricingUpdatedAt = pricingUpdatedAt
        self.replyTurns = replyTurns
        self.sessionTurns = sessionTurns
        self.ts = ts
    }

    public var hasDisplayableMetrics: Bool {
        guard enabled && available else { return false }
        return decodeTps != nil
            || e2eTps != nil
            || ttftMs != nil
            || outputTokens > 0
            || contextPct != nil
            || ((estCostSession ?? 0) > 0)
            || state == "generating"
    }
}

public struct UIArtifactPreviewSnapshot: Identifiable, Sendable, Equatable {
    public var id: String { artifactId.isEmpty ? name : artifactId }
    public let loading: Bool
    public let artifactId: String
    public let name: String
    public let kind: String
    public let mimeType: String
    public let imageData: Data?
    public let textContent: String?
    public let addLines: Int
    public let delLines: Int
    public let canDownload: Bool
    public let error: String?

    public init(
        loading: Bool = false,
        artifactId: String = "",
        name: String = "",
        kind: String = "",
        mimeType: String = "",
        imageData: Data? = nil,
        textContent: String? = nil,
        addLines: Int = 0,
        delLines: Int = 0,
        canDownload: Bool = true,
        error: String? = nil
    ) {
        self.loading = loading
        self.artifactId = artifactId
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.imageData = imageData
        self.textContent = textContent
        self.addLines = addLines
        self.delLines = delLines
        self.canDownload = canDownload
        self.error = error
    }
}

public struct UIDownloadStatusSnapshot: Sendable, Equatable {
    public let active: Bool
    public let fileName: String
    public let progress: Double
    public let savedMessage: String?
    public let savedFileURL: URL?
    public let mimeType: String?
    public let error: String?

    public init(
        active: Bool = false,
        fileName: String = "",
        progress: Double = 0,
        savedMessage: String? = nil,
        savedFileURL: URL? = nil,
        mimeType: String? = nil,
        error: String? = nil
    ) {
        self.active = active
        self.fileName = fileName
        self.progress = progress
        self.savedMessage = savedMessage
        self.savedFileURL = savedFileURL
        self.mimeType = mimeType
        self.error = error
    }

    public var isExecutablePackageBlockedOnIOS: Bool {
        let lower = fileName.lowercased()
        let mimeLower = (mimeType ?? "").lowercased()
        return lower.hasSuffix(".apk")
            || lower.hasSuffix(".ipa")
            || mimeLower == "application/vnd.android.package-archive"
    }
}

public struct UIUploadStatusSnapshot: Sendable, Equatable {
    public let active: Bool
    public let fileName: String
    public let progress: Double
    public let message: String?
    public let error: String?

    public init(
        active: Bool = false,
        fileName: String = "",
        progress: Double = 0,
        message: String? = nil,
        error: String? = nil
    ) {
        self.active = active
        self.fileName = fileName
        self.progress = progress
        self.message = message
        self.error = error
    }
}

public struct UIStagedAttachment: Sendable, Equatable {
    public let fileURL: URL
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let isImage: Bool

    public init(fileURL: URL, fileName: String, mimeType: String, sizeBytes: Int64, isImage: Bool) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.isImage = isImage
    }
}

public struct UIActionFeedbackSnapshot: Sendable, Equatable {
    public let sending: Bool
    public let banner: String?
    public let isError: Bool
    public let seq: Int64

    public init(sending: Bool = false, banner: String? = nil, isError: Bool = false, seq: Int64 = 0) {
        self.sending = sending
        self.banner = banner
        self.isError = isError
        self.seq = seq
    }
}

public struct UIWorkspaceConfigSnapshot: Sendable, Equatable {
    public let projectsRootDir: String
    public let defaultDesktopDir: String
    public let saving: Bool
    public let feedbackMessage: String?
    public let isError: Bool
    public let seq: Int64

    public init(
        projectsRootDir: String = "",
        defaultDesktopDir: String = "",
        saving: Bool = false,
        feedbackMessage: String? = nil,
        isError: Bool = false,
        seq: Int64 = 0
    ) {
        self.projectsRootDir = projectsRootDir
        self.defaultDesktopDir = defaultDesktopDir
        self.saving = saving
        self.feedbackMessage = feedbackMessage
        self.isError = isError
        self.seq = seq
    }
}

public struct UIProjectCreationSnapshot: Sendable, Equatable {
    public let creating: Bool
    public let error: String?
    public let lastCreatedSessionId: String?
    public let seq: Int64

    public init(creating: Bool = false, error: String? = nil, lastCreatedSessionId: String? = nil, seq: Int64 = 0) {
        self.creating = creating
        self.error = error
        self.lastCreatedSessionId = lastCreatedSessionId
        self.seq = seq
    }
}

public struct UIPendingApprovalItem: Identifiable, Sendable, Equatable {
    public var id: String { approvalId }
    public let approvalId: String
    public let sessionId: String
    public let source: String
    public let project: String
    public let title: String
    public let commandPreview: String
    public let riskLevel: RiskLevel
    public let ts: Int64

    public init(
        approvalId: String,
        sessionId: String,
        source: String,
        project: String,
        title: String,
        commandPreview: String,
        riskLevel: RiskLevel,
        ts: Int64
    ) {
        self.approvalId = approvalId
        self.sessionId = sessionId
        self.source = source
        self.project = project
        self.title = title
        self.commandPreview = commandPreview
        // Fail-closed: never downgrade risk level
        self.riskLevel = (riskLevel == .low && !commandPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? .low : .high
        self.ts = ts
    }
}

public enum UISecurityGatePurpose: Sendable, Equatable {
    case highRiskApprove(item: UIPendingApprovalItem, forcedByBridgePinRequired: Bool)
    case confirmRejectWithPin(item: UIPendingApprovalItem)
    case confirmRejectSecondaryWithoutPin(item: UIPendingApprovalItem)
    case outgoingWriteGate(title: String, subtitle: String)
}

public struct UISecurityGateState: Identifiable, Sendable, Equatable {
    public let id: String
    public let purpose: UISecurityGatePurpose
    public var hasPinConfigured: Bool
    public var biometricKind: BiometricHardwareKind
    public var canUseBiometricsNow: Bool
    public var lockoutRemainingSeconds: Int
    public var biometricFallbackHint: String?
    public var pinErrorMessage: String?

    public init(
        id: String = UUID().uuidString,
        purpose: UISecurityGatePurpose,
        hasPinConfigured: Bool,
        biometricKind: BiometricHardwareKind = .none,
        canUseBiometricsNow: Bool = false,
        lockoutRemainingSeconds: Int = 0,
        biometricFallbackHint: String? = nil,
        pinErrorMessage: String? = nil
    ) {
        self.id = id
        self.purpose = purpose
        self.hasPinConfigured = hasPinConfigured
        self.biometricKind = biometricKind
        // HARD IRON RULE: Never offer biometrics when `hasPinConfigured == false`!
        self.canUseBiometricsNow = hasPinConfigured && canUseBiometricsNow
        self.lockoutRemainingSeconds = lockoutRemainingSeconds
        self.biometricFallbackHint = biometricFallbackHint
        self.pinErrorMessage = pinErrorMessage
    }
}

public struct UISavedScrollPosition: Sendable, Equatable {
    public let anchorMessageId: String
    public let index: Int
    public let offset: Int

    public init(anchorMessageId: String, index: Int, offset: Int) {
        self.anchorMessageId = anchorMessageId
        self.index = index
        self.offset = offset
    }
}

public struct UIAppSettingsSnapshot: Sendable, Equatable {
    public var deviceId: String
    public var relayUrl: String
    public var trustSelfSigned: Bool
    public var isWanPaired: Bool
    public var pairedBridgeId: String
    public var hasPin: Bool
    public var biometricUnlockEnabled: Bool
    public var biometricHardwareKind: BiometricHardwareKind
    public var isHardwareBiometryAvailable: Bool
    public var requirePinForSend: Bool
    public var notificationsEnabled: Bool
    public var taskDoneNotifyEnabled: Bool
    public var dndEnabled: Bool
    public var dndStart: String
    public var dndEnd: String
    public var pinnedSessionIds: Set<String>
    public var projectsRootDir: String
    public var autoNetworkSwitch: Bool
    public var themeConfig: ClawThemeConfig

    public init(
        deviceId: String = "",
        relayUrl: String = ProtocolConstants.defaultRelayURL,
        trustSelfSigned: Bool = false,
        isWanPaired: Bool = false,
        pairedBridgeId: String = "",
        hasPin: Bool = false,
        biometricUnlockEnabled: Bool = false,
        biometricHardwareKind: BiometricHardwareKind = .faceID,
        isHardwareBiometryAvailable: Bool = false,
        requirePinForSend: Bool = false,
        notificationsEnabled: Bool = true,
        taskDoneNotifyEnabled: Bool = true,
        dndEnabled: Bool = false,
        dndStart: String = "23:30",
        dndEnd: String = "07:00",
        pinnedSessionIds: Set<String> = [],
        projectsRootDir: String = "",
        autoNetworkSwitch: Bool = true,
        themeConfig: ClawThemeConfig = ClawThemeConfig()
    ) {
        self.deviceId = deviceId
        self.relayUrl = relayUrl
        self.trustSelfSigned = trustSelfSigned
        self.isWanPaired = isWanPaired
        self.pairedBridgeId = pairedBridgeId
        self.hasPin = hasPin
        self.biometricUnlockEnabled = hasPin && biometricUnlockEnabled
        self.biometricHardwareKind = biometricHardwareKind
        self.isHardwareBiometryAvailable = isHardwareBiometryAvailable
        self.requirePinForSend = requirePinForSend
        self.notificationsEnabled = notificationsEnabled
        self.taskDoneNotifyEnabled = taskDoneNotifyEnabled
        self.dndEnabled = dndEnabled
        self.dndStart = dndStart
        self.dndEnd = dndEnd
        self.pinnedSessionIds = pinnedSessionIds
        self.projectsRootDir = projectsRootDir
        self.autoNetworkSwitch = autoNetworkSwitch
        self.themeConfig = themeConfig
    }
}

public struct UIIOSPermissionSnapshot: Sendable, Equatable {
    public var notificationStatusLabel: String
    public var notificationHealthy: Bool
    public var localNetworkStatusLabel: String
    public var localNetworkHealthy: Bool
    public var biometricStatusLabel: String
    public var biometricHealthy: Bool
    public var backgroundRefreshStatusLabel: String
    public var backgroundRefreshHealthy: Bool

    public init(
        notificationStatusLabel: String = "待检查",
        notificationHealthy: Bool = false,
        localNetworkStatusLabel: String = "首次扫描触发授权（支持手动 IP 直连）",
        localNetworkHealthy: Bool = true,
        biometricStatusLabel: String = "需先设置安全 PIN",
        biometricHealthy: Bool = false,
        backgroundRefreshStatusLabel: String = "系统智能调度（含 200 条中继离线队列）",
        backgroundRefreshHealthy: Bool = true
    ) {
        self.notificationStatusLabel = notificationStatusLabel
        self.notificationHealthy = notificationHealthy
        self.localNetworkStatusLabel = localNetworkStatusLabel
        self.localNetworkHealthy = localNetworkHealthy
        self.biometricStatusLabel = biometricStatusLabel
        self.biometricHealthy = biometricHealthy
        self.backgroundRefreshStatusLabel = backgroundRefreshStatusLabel
        self.backgroundRefreshHealthy = backgroundRefreshHealthy
    }
}

/// Top-level `@MainActor` Observable UI Store driving every SwiftUI view in `ClawBridgeUI`.
/// Wired in `ClawBridgeCoreBinding` / `ClawBridgeApp` to live Module A/B/C/D/F coordinators.
@MainActor
public final class ClawBridgeUIViewModel: ObservableObject {
    // Tab & Navigation State
    @Published public var selectedTab: Int = 0
    @Published public var activeFileExportModal: (url: URL, isBlockedExecutable: Bool, message: String)? = nil

    // Connection & Dual-Mode State (Module B)
    @Published public var connState: ConnectionUiState = ConnectionUiState()
    @Published public var lanSnapshot: LANPairingSnapshot = LANPairingSnapshot()

    // Core Business State (Module C)
    @Published public var quotaState: UIQuotaDashboardSnapshot = UIQuotaDashboardSnapshot()
    @Published public var sessions: [UISessionSummary] = []
    @Published public var activeDetail: UISessionDetailSnapshot? = nil
    @Published public var activeMetrics: UISessionMetricsSnapshot? = nil
    @Published public var symbolManifest: SymbolManifestState = SymbolManifestState()
    @Published public var previewState: UIArtifactPreviewSnapshot? = nil
    @Published public var downloadStatus: UIDownloadStatusSnapshot = UIDownloadStatusSnapshot()
    @Published public var uploadStatus: UIUploadStatusSnapshot = UIUploadStatusSnapshot()
    @Published public var actionFeedback: UIActionFeedbackSnapshot = UIActionFeedbackSnapshot()
    @Published public var workspaceConfig: UIWorkspaceConfigSnapshot = UIWorkspaceConfigSnapshot()
    @Published public var projectCreation: UIProjectCreationSnapshot = UIProjectCreationSnapshot()
    @Published public var antigravityModels: [UIModelOption] = []
    @Published public var codexModels: [UIModelOption] = []
    @Published public var dshModels: [UIModelOption] = []
    @Published public var sessionDrafts: [String: String] = [:]

    // Security, Approvals & Diagnostics State (Module D & F)
    @Published public var pendingApprovals: [UIPendingApprovalItem] = []
    @Published public var activeSecurityGate: UISecurityGateState? = nil
    @Published public var appSettings: UIAppSettingsSnapshot = UIAppSettingsSnapshot()
    @Published public var permissionSnapshot: UIIOSPermissionSnapshot = UIIOSPermissionSnapshot()
    @Published public var sanitizedLogLines: [String] = []

    // Action Closures Wired by App Container to Modules B, C, D, F
    public var onSwitchModeHandler: (ConnectionMode) -> Void = { _ in }
    public var onToggleAutoNetworkHandler: () -> Void = {}
    public var onSetAutoNetworkEnabledHandler: (Bool) -> Void = { _ in }
    public var onTopRefreshHandler: () -> Void = {}
    public var onPingOrReconnectHandler: () -> Void = {}
    public var onSubmitPairCodeHandler: (String) -> Void = { _ in }
    public var onConnectManualLanHandler: (String) -> Void = { _ in }
    public var onSaveRelayConfigHandler: (String, Bool) -> Void = { _, _ in }
    public var onUnpairWanHandler: () -> Void = {}
    public var onUnpairLanHandler: () -> Void = {}

    public var onRefreshSessionsHandler: () -> Void = {}
    public var onTogglePinSessionHandler: (String) -> Void = { _ in }
    public var onOpenSessionHandler: (UISessionSummary) -> Void = { _ in }
    public var onCloseActiveSessionHandler: () -> Void = {}
    public var onRefreshActiveSessionHandler: () -> Void = {}
    public var onRefreshModelsHandler: (Bool) -> Void = { _ in }
    public var onRequestSymbolManifestHandler: (String, String, String, Bool) -> Void = { _, _, _, _ in }
    public var onRefreshCurrentSessionSymbolManifestHandler: (Bool) -> Void = { _ in }
    public var onSelectSessionModelHandler: (UIModelOption) -> Void = { _ in }
    public var onSendChatHandler: (String) -> Void = { _ in }
    public var onSendQuickCommandHandler: (QuickCommandKey) -> Void = { _ in }
    public var onCreateProjectHandler: (String, String, String, String, String) -> Void = { _, _, _, _, _ in }
    public var onClearProjectErrorHandler: () -> Void = {}
    public var onSaveProjectsRootHandler: (String, Bool) -> Void = { _, _ in }
    public var onClearWorkspaceFeedbackHandler: () -> Void = {}

    public var onInspectPickedFileHandler: (URL, Bool) -> UIStagedAttachment? = { _, _ in nil }
    public var onUploadAttachmentHandler: (UIStagedAttachment, Bool, String) -> Void = { _, _, _ in }
    public var onRequestArtifactPreviewHandler: (UIArtifactItem) -> Void = { _ in }
    public var onDismissArtifactPreviewHandler: () -> Void = {}
    public var onDownloadArtifactHandler: (String, String) -> Void = { _, _ in }
    public var onDirectFileDownloadHandler: (String, String) -> Void = { _, _ in }
    public var onOpenDownloadedFileHandler: (URL, String?) -> Void = { _, _ in }
    public var onClearActionFeedbackHandler: () -> Void = {}
    public var onClearUploadBannerHandler: () -> Void = {}
    public var onClearDownloadBannerHandler: () -> Void = {}

    public var onSaveSessionDraftHandler: (String, String) -> Void = { _, _ in }
    public var onClearSessionDraftHandler: (String) -> Void = { _ in }
    public var onLoadScrollPositionHandler: (String) -> UISavedScrollPosition? = { _ in nil }
    public var onSaveScrollPositionHandler: (String, String, Int, Int) -> Void = { _, _, _, _ in }

    public var onRequestApproveItemHandler: (UIPendingApprovalItem) -> Void = { _ in }
    public var onRequestRejectItemHandler: (UIPendingApprovalItem) -> Void = { _ in }
    public var onGateWriteActionHandler: (String, String, @escaping @MainActor () -> Void) -> Void = { _, _, action in action() }
    public var onTriggerBiometricInGateHandler: () async -> Void = {}
    public var onSubmitPinInGateHandler: (String) -> Void = { _ in }
    public var onConfirmSecondaryRejectHandler: () -> Void = {}
    public var onDismissSecurityGateHandler: () -> Void = {}

    public var onSetDarkModeHandler: (Bool) -> Void = { _ in }
    public var onToggleDarkModeHandler: () -> Void = {}
    public var onApplyPresetHandler: (ThemePresetOption) -> Void = { _ in }
    public var onUpdateSectionColorHandler: (ThemeSectionKey, UInt32?) -> Void = { _, _ in }
    public var onResetModeColorsHandler: () -> Void = {}

    public var onSaveOrChangePinHandler: (String?, String) -> Result<Void, ProtocolMessageError> = { _, _ in .success(()) }
    public var onSetBiometricUnlockHandler: (Bool) -> Bool = { _ in false }
    public var onUpdatePrefsHandler: (Bool?, Bool?, Bool?, Bool?, String?, String?) -> Void = { _, _, _, _, _, _ in }
    public var onRefreshLogsHandler: () -> Void = {}
    public var onExportLogsURLHandler: () -> URL? = { nil }
    public var onRefreshPermissionsHandler: () -> Void = {}
    public var onOpenSystemSettingsHandler: () -> Void = {}

    public init() {}

    /// Android-aligned read-only alias for `symbolManifest` (`MonitorRepository.activeSymbolManifest`).
    public var activeSymbolManifest: SymbolManifestState {
        symbolManifest
    }

    public var desktopOnline: Bool {
        connState.paired && connState.desktopOnline
    }

    public var pendingApprovalBadgeCount: Int {
        max(pendingApprovals.count, sessions.filter { $0.status == "waiting_approval" }.count)
    }

    /// Opens a session summary (hydrates cached detail + symbol manifest at 0ms and triggers non-blocking live sync).
    public func openSession(_ summary: UISessionSummary) {
        onOpenSessionHandler(summary)
    }

    /// Requests the live desktop symbol manifest (`/` commands, `$` skills, `@` workspace files) without blocking chat render.
    public func requestSymbolManifest(
        sessionId: String,
        source: String,
        workspacePath: String = "",
        force: Bool = false
    ) {
        onRequestSymbolManifestHandler(sessionId, source, workspacePath, force)
    }

    /// Refreshes the symbol manifest for the currently open session (defaults to `force: true`).
    public func refreshCurrentSessionSymbolManifest() {
        onRefreshCurrentSessionSymbolManifestHandler(true)
    }

    /// Refreshes the symbol manifest for the currently open session with an explicit `force` flag.
    public func refreshCurrentSessionSymbolManifest(force: Bool) {
        onRefreshCurrentSessionSymbolManifestHandler(force)
    }
}
