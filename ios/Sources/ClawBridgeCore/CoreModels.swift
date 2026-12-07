import Foundation
@_exported import ClawBridgeProtocol

// MARK: - 1:1 Android UI Model Typealiases (Zero-Copy Interop with ClawBridgeProtocol & ClawBridgeUI)

public typealias QuotaBucketUi = QuotaBucket
public typealias QuotaGroupCardUi = QuotaGroup
public typealias CodexOpenAiQuotaUi = CodexQuota
public typealias DshAccountQuotaUi = DshQuota
public typealias ModelOptionUi = ModelOption
public typealias SessionSummaryUi = SessionSummary
public typealias ChatMessageUi = ChatMessage
public typealias SubagentUi = Subagent
public typealias ArtifactItemUi = ArtifactItem
public typealias PendingApprovalUi = PendingApproval

// MARK: - Quota Four-Card Dashboard State

/// Aggregated four-card quota dashboard state (`Models.kt:QuotaDashboardState`).
/// Covers Codex (OpenAI 5h/7d + reset credits), DSH (CNY/USD/Bonus balance + safety gate),
/// Antigravity Gemini (5h/7d), and Antigravity Claude/GPT (5h/7d), with 15-minute staleness detection.
public struct QuotaDashboardState: Codable, Sendable, Equatable {
    public var available: Bool
    public var planName: String
    public var tierCode: String
    public var fetchedAt: Int64?
    public var fromCache: Bool
    public var serverIsStale: Bool?
    public var error: String?
    public var gemini: QuotaGroup?
    public var claudeGpt: QuotaGroup?
    public var codexOpenAi: CodexQuota?
    public var dshQuota: DshQuota?

    public init(
        available: Bool = false,
        planName: String = "Antigravity",
        tierCode: String = "",
        fetchedAt: Int64? = nil,
        fromCache: Bool = false,
        serverIsStale: Bool? = nil,
        error: String? = nil,
        gemini: QuotaGroup? = nil,
        claudeGpt: QuotaGroup? = nil,
        codexOpenAi: CodexQuota? = nil,
        dshQuota: DshQuota? = nil
    ) {
        self.available = available
        self.planName = planName
        self.tierCode = tierCode
        self.fetchedAt = fetchedAt
        self.fromCache = fromCache
        self.serverIsStale = serverIsStale
        self.error = error
        self.gemini = gemini
        self.claudeGpt = claudeGpt
        self.codexOpenAi = codexOpenAi
        self.dshQuota = dshQuota
    }

    /// Maps an inbound `quota.data` wire payload 1:1 with `MonitorRepository.handleQuotaData`.
    public init(from payload: QuotaDataPayload) {
        self.available = payload.available
        self.planName = payload.planName.isEmpty ? "Antigravity" : payload.planName
        self.tierCode = payload.tierCode
        self.fetchedAt = payload.fetchedAt
        self.fromCache = payload.fromCache
        self.serverIsStale = payload.isStale
        self.error = payload.error
        self.gemini = payload.gemini
        self.claudeGpt = payload.claudeGpt
        // Matches MonitorRepository.kt:981: codexOpenAi card renders active pool only when available == true
        if let codex = payload.codexOpenAi, codex.available {
            self.codexOpenAi = codex
        } else {
            self.codexOpenAi = nil
        }
        // DSH quota preserves object even when available == false so pausedBySafetyGate renders isolation badge
        self.dshQuota = payload.dshQuota
    }

    public func toPayload() -> QuotaDataPayload {
        QuotaDataPayload(
            available: available,
            planName: planName,
            tierCode: tierCode,
            fetchedAt: fetchedAt,
            fromCache: fromCache,
            isStale: serverIsStale,
            error: error,
            gemini: gemini,
            claudeGpt: claudeGpt,
            codexOpenAi: codexOpenAi,
            dshQuota: dshQuota
        )
    }

    /// Returns `true` when `fetchedAt` is nil, server flagged `isStale`, or age exceeds 15 minutes (`900_000 ms`).
    public func isStale(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        if serverIsStale == true { return true }
        guard let ts = fetchedAt else { return true }
        return (nowMs - ts) > ProtocolConstants.quotaStaleThresholdMs
    }
}

// MARK: - Symbol Manifest Wire Mapping (`symbol.manifest.data` <-> `SymbolManifestState`)

extension SymbolManifestState {
    /// Maps an inbound `symbol.manifest.data` wire payload 1:1 with Android `MonitorRepository.handleSymbolManifestData`.
    public init(
        from payload: SymbolManifestDataPayload,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        let trimmedSid = payload.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSrc = payload.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedWs = payload.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)

        let mappedCommands = SymbolManifestStore.normalizeItems(
            payload.commands.map { SymbolManifestItem(name: $0.name, description: $0.description) }
        )
        let mappedSkills = SymbolManifestStore.normalizeItems(
            payload.skills.map { SymbolManifestItem(name: $0.name, description: $0.description) }
        )
        let mappedFiles = SymbolManifestStore.normalizeFiles(payload.files)

        self.init(
            sessionId: trimmedSid,
            source: trimmedSrc.isEmpty ? "antigravity" : trimmedSrc,
            workspacePath: trimmedWs,
            commands: mappedCommands,
            skills: mappedSkills,
            files: mappedFiles,
            fetchedAt: payload.fetchedAt > 0 ? payload.fetchedAt : nowMs,
            fromCache: false,
            isDefaultFallback: false
        )
    }

    /// Converts this `SymbolManifestState` back into a `SymbolManifestDataPayload` for diagnostics or testing.
    public func toPayload() -> SymbolManifestDataPayload {
        SymbolManifestDataPayload(
            ok: true,
            sessionId: sessionId,
            source: source,
            workspacePath: workspacePath,
            fetchedAt: fetchedAt,
            commands: commands.map { SymbolCandidateEntry(name: $0.name, description: $0.description) },
            skills: skills.map { SymbolCandidateEntry(name: $0.name, description: $0.description) },
            files: files,
            error: nil
        )
    }
}

// MARK: - Session Detail, Artifact Preview & Transfer States

/// Active open session state (`Models.kt:SessionDetailState`).
public struct SessionDetailState: Codable, Sendable, Equatable {
    public var session: SessionSummary
    public var cdpAvailable: Bool
    public var availableModels: [ModelOption]
    public var messages: [ChatMessage]
    public var subagents: [Subagent]
    public var artifacts: [ArtifactItem]
    public var loading: Bool
    public var syncing: Bool
    public var fromCache: Bool

    public init(
        session: SessionSummary,
        cdpAvailable: Bool = false,
        availableModels: [ModelOption] = [],
        messages: [ChatMessage] = [],
        subagents: [Subagent] = [],
        artifacts: [ArtifactItem] = [],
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

/// Modal preview state for image, markdown, code, or diff artifacts (`Models.kt:ArtifactPreviewState`).
public struct ArtifactPreviewState: Codable, Sendable, Equatable {
    public var loading: Bool
    public var artifactId: String
    public var name: String
    public var kind: String
    public var mimeType: String
    public var imageData: Data?
    public var textContent: String?
    public var addLines: Int
    public var delLines: Int
    public var filePath: String
    public var sizeBytes: Int64?
    public var canDownload: Bool
    public var error: String?

    public var imageBytes: Data? { imageData }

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
        filePath: String = "",
        sizeBytes: Int64? = nil,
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
        self.filePath = filePath
        self.sizeBytes = sizeBytes
        self.canDownload = canDownload
        self.error = error
    }
}

/// Chunked artifact / direct `file://` download status (`Models.kt:DownloadStatusState`).
public struct DownloadStatusState: Codable, Sendable, Equatable {
    public var active: Bool
    public var fileName: String
    public var progress: Double
    public var savedMessage: String?
    public var savedFileURL: URL?
    public var mimeType: String?
    /// Explicit iOS P5 flag: `true` for `.apk` / `.ipa` packages that iOS forbids installing directly.
    public var isProhibitedExecutablePackage: Bool
    public var error: String?

    public var savedUriString: String? { savedFileURL?.absoluteString }

    public init(
        active: Bool = false,
        fileName: String = "",
        progress: Double = 0.0,
        savedMessage: String? = nil,
        savedFileURL: URL? = nil,
        mimeType: String? = nil,
        isProhibitedExecutablePackage: Bool = false,
        error: String? = nil
    ) {
        self.active = active
        self.fileName = fileName
        self.progress = progress
        self.savedMessage = savedMessage
        self.savedFileURL = savedFileURL
        self.mimeType = mimeType
        self.isProhibitedExecutablePackage = isProhibitedExecutablePackage
        self.error = error
    }
}

/// Chunked 256KB mobile-to-desktop upload status (`Models.kt:UploadStatusState`).
public struct UploadStatusState: Codable, Sendable, Equatable {
    public var active: Bool
    public var fileName: String
    public var progress: Double
    public var savedPath: String?
    public var deliveredToChat: Bool
    public var message: String?
    public var error: String?

    public init(
        active: Bool = false,
        fileName: String = "",
        progress: Double = 0.0,
        savedPath: String? = nil,
        deliveredToChat: Bool = false,
        message: String? = nil,
        error: String? = nil
    ) {
        self.active = active
        self.fileName = fileName
        self.progress = progress
        self.savedPath = savedPath
        self.deliveredToChat = deliveredToChat
        self.message = message
        self.error = error
    }
}

/// Selected local photo or security-scoped file staged for upload (`Models.kt:StagedAttachmentUi`).
public struct StagedAttachmentUi: Codable, Sendable, Equatable, Identifiable {
    public var id: String { fileURL.absoluteString }
    public var fileURL: URL
    public var fileName: String
    public var mimeType: String
    public var sizeBytes: Int64
    public var isImage: Bool

    public var uriString: String { fileURL.absoluteString }

    public init(
        fileURL: URL,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        isImage: Bool
    ) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.isImage = isImage
    }
}

// MARK: - Transient Feedback, Workspace Config, Project Creation & Scroll Anchor

/// Transient 3-second banner & sending indicator (`Models.kt:ActionFeedbackState`).
public struct ActionFeedbackState: Codable, Sendable, Equatable {
    public var sending: Bool
    public var banner: String?
    public var isError: Bool
    public var seq: Int64

    public init(
        sending: Bool = false,
        banner: String? = nil,
        isError: Bool = false,
        seq: Int64 = 0
    ) {
        self.sending = sending
        self.banner = banner
        self.isError = isError
        self.seq = seq
    }
}

/// Desktop workspace root directory configuration state (`Models.kt:WorkspaceConfigState`).
public struct WorkspaceConfigState: Codable, Sendable, Equatable {
    public var projectsRootDir: String
    public var defaultDesktopDir: String
    public var saving: Bool
    public var feedbackMessage: String?
    public var isError: Bool
    public var seq: Int64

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

/// Mobile-initiated desktop project creation state (`Models.kt:ProjectCreationState`).
public struct ProjectCreationState: Codable, Sendable, Equatable {
    public var creating: Bool
    public var error: String?
    public var lastCreatedSessionId: String?
    public var seq: Int64

    public init(
        creating: Bool = false,
        error: String? = nil,
        lastCreatedSessionId: String? = nil,
        seq: Int64 = 0
    ) {
        self.creating = creating
        self.error = error
        self.lastCreatedSessionId = lastCreatedSessionId
        self.seq = seq
    }
}

/// Per-session reading anchor persisted as `index|offset|anchorMessageId` (`Models.kt:SavedScrollPosition`).
public struct SavedScrollPosition: Codable, Sendable, Equatable {
    public let anchorMessageId: String
    public let index: Int
    public let offset: Int

    public init(anchorMessageId: String, index: Int, offset: Int) {
        self.anchorMessageId = anchorMessageId
        self.index = max(0, index)
        self.offset = max(0, offset)
    }

    public var wireSerialized: String {
        "\(index)|\(offset)|\(anchorMessageId)"
    }

    public static func parse(_ raw: String?) -> SavedScrollPosition? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 3,
              let idx = Int(parts[0]) else {
            return nil
        }
        let off = Int(parts[1]) ?? 0
        let anchor = String(parts[2])
        return SavedScrollPosition(
            anchorMessageId: anchor,
            index: max(0, idx),
            offset: max(0, off)
        )
    }
}

// MARK: - Non-Secret App Settings Snapshot (Secrets Stay Strictly in KeychainVault)

/// Non-secret user settings stored in App Group `UserDefaults` (`SettingsStore.kt:AppSettings`).
/// Alignment Spec v1.1 Section 3.4 #6:
/// - Default `relayUrl` is `"wss://relay.example.com"` (freely editable; placeholder `"wss://relay.example.com"`).
/// - Default DND window is `23:30` -> `07:00`.
/// - `biometricUnlockEnabled` is ONLY effective when `hasPin == true`.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let defaultRelayURL: String = ProtocolConstants.defaultRelayURL
    public static let relayURLPlaceholder: String = ProtocolConstants.relayURLPlaceholder
    public static let defaultDndStart: String = ProtocolConstants.defaultDndStart
    public static let defaultDndEnd: String = ProtocolConstants.defaultDndEnd

    public var relayUrl: String
    public var trustSelfSigned: Bool
    public var connectionMode: ConnectionMode
    public var autoNetworkSwitch: Bool
    public var lanKnownIp: String
    public var lanKnownPort: Int
    public var lanManualHost: String
    public var lanBridgeName: String

    public var biometricUnlockEnabled: Bool
    public var requirePinForSend: Bool
    public var notificationsEnabled: Bool
    public var taskDoneNotifyEnabled: Bool
    public var dndEnabled: Bool
    public var dndStart: String
    public var dndEnd: String
    public var morningSchedule: String
    public var nightSchedule: String

    public var pinnedSessionIds: Set<String>
    public var projectsRootDir: String

    public var isDarkMode: Bool
    public var themePresetId: String
    public var darkOverridesRaw: String
    public var lightOverridesRaw: String

    public init(
        relayUrl: String = AppSettings.defaultRelayURL,
        trustSelfSigned: Bool = false,
        connectionMode: ConnectionMode = .wan,
        autoNetworkSwitch: Bool = true,
        lanKnownIp: String = "",
        lanKnownPort: Int = ProtocolConstants.defaultLANPort,
        lanManualHost: String = "",
        lanBridgeName: String = "",
        biometricUnlockEnabled: Bool = true,
        requirePinForSend: Bool = false,
        notificationsEnabled: Bool = true,
        taskDoneNotifyEnabled: Bool = true,
        dndEnabled: Bool = false,
        dndStart: String = AppSettings.defaultDndStart,
        dndEnd: String = AppSettings.defaultDndEnd,
        morningSchedule: String = "07:30",
        nightSchedule: String = "23:00",
        pinnedSessionIds: Set<String> = [],
        projectsRootDir: String = "",
        isDarkMode: Bool = true,
        themePresetId: String = "aurora_default",
        darkOverridesRaw: String = "",
        lightOverridesRaw: String = ""
    ) {
        self.relayUrl = relayUrl
        self.trustSelfSigned = trustSelfSigned
        self.connectionMode = connectionMode
        self.autoNetworkSwitch = autoNetworkSwitch
        self.lanKnownIp = lanKnownIp
        self.lanKnownPort = lanKnownPort
        self.lanManualHost = lanManualHost
        self.lanBridgeName = lanBridgeName
        self.biometricUnlockEnabled = biometricUnlockEnabled
        self.requirePinForSend = requirePinForSend
        self.notificationsEnabled = notificationsEnabled
        self.taskDoneNotifyEnabled = taskDoneNotifyEnabled
        self.dndEnabled = dndEnabled
        self.dndStart = dndStart
        self.dndEnd = dndEnd
        self.morningSchedule = morningSchedule
        self.nightSchedule = nightSchedule
        self.pinnedSessionIds = pinnedSessionIds
        self.projectsRootDir = projectsRootDir
        self.isDarkMode = isDarkMode
        self.themePresetId = themePresetId
        self.darkOverridesRaw = darkOverridesRaw
        self.lightOverridesRaw = lightOverridesRaw
    }

    public var isRelayConfigured: Bool {
        let trimmed = relayUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.localizedCaseInsensitiveContains("example.com")
    }

    /// Enforces the security baseline: Face ID / Touch ID cannot be active unless `hasPin == true`.
    public func isBiometricEffective(hasPin: Bool) -> Bool {
        hasPin && biometricUnlockEnabled
    }
}
