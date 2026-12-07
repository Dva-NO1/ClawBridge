import Foundation

// MARK: - 3.3 Workspace Config, Quotas, Metrics, Artifacts, Uploads & Approvals (#29–#37)

/// `#29b projects.config.set` (Phone -> Bridge).
public struct ProjectsConfigSetPayload: Codable, Sendable, Equatable {
    public let projectsRootDir: String
    public let resetDefault: Bool?

    public enum CodingKeys: String, CodingKey {
        case projectsRootDir = "projectsRootDir"
        case resetDefault = "resetDefault"
    }

    public init(projectsRootDir: String, resetDefault: Bool? = nil) {
        self.projectsRootDir = projectsRootDir
        self.resetDefault = resetDefault
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectsRootDir, forKey: .projectsRootDir)
        try c.encodeIfPresent(resetDefault, forKey: .resetDefault)
    }
}

/// `#29c projects.config.data` (Bridge -> Phone).
public struct ProjectsConfigDataPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let updated: Bool?
    public let projectsRootDir: String
    public let defaultDesktopDir: String
    public let message: String?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case updated = "updated"
        case projectsRootDir = "projectsRootDir"
        case defaultDesktopDir = "defaultDesktopDir"
        case message = "message"
        case error = "error"
    }

    public init(
        ok: Bool = true,
        updated: Bool? = nil,
        projectsRootDir: String,
        defaultDesktopDir: String,
        message: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.updated = updated
        self.projectsRootDir = projectsRootDir
        self.defaultDesktopDir = defaultDesktopDir
        self.message = message
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        self.updated = try c.decodeIfPresent(Bool.self, forKey: .updated)
        self.projectsRootDir = try c.decodeIfPresent(String.self, forKey: .projectsRootDir) ?? ""
        self.defaultDesktopDir = try c.decodeIfPresent(String.self, forKey: .defaultDesktopDir) ?? ""
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// `#30a quota.get` (Phone -> Bridge).
public struct QuotaGetPayload: Codable, Sendable, Equatable {
    public let force: Bool

    public enum CodingKeys: String, CodingKey {
        case force = "force"
    }

    public init(force: Bool = true) {
        self.force = force
    }
}

/// Single quota window bucket (`Models.kt:QuotaBucketUi`, includes optional `resetTimeIso`).
public struct QuotaBucket: Codable, Sendable, Equatable {
    public let bucketId: String
    public let window: String
    public let remainingPercent: Int
    public let usedPercent: Int
    public let remainingFraction: Double
    public let resetAt: Int64?
    public let resetTimeIso: String?

    public enum CodingKeys: String, CodingKey {
        case bucketId = "bucketId"
        case window = "window"
        case remainingPercent = "remainingPercent"
        case usedPercent = "usedPercent"
        case remainingFraction = "remainingFraction"
        case resetAt = "resetAt"
        case resetTimeIso = "resetTimeIso"
    }

    public init(
        bucketId: String,
        window: String,
        remainingPercent: Int,
        usedPercent: Int,
        remainingFraction: Double,
        resetAt: Int64? = nil,
        resetTimeIso: String? = nil
    ) {
        self.bucketId = bucketId
        self.window = window
        self.remainingPercent = remainingPercent
        self.usedPercent = usedPercent
        self.remainingFraction = remainingFraction
        self.resetAt = resetAt
        self.resetTimeIso = resetTimeIso
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bucketId = try c.decodeIfPresent(String.self, forKey: .bucketId) ?? ""
        self.window = try c.decodeIfPresent(String.self, forKey: .window) ?? ""
        self.remainingPercent = try c.decodeIfPresent(Int.self, forKey: .remainingPercent) ?? 0
        self.usedPercent = try c.decodeIfPresent(Int.self, forKey: .usedPercent) ?? 0
        self.remainingFraction = try c.decodeIfPresent(Double.self, forKey: .remainingFraction) ?? 0.0
        self.resetAt = try c.decodeIfPresent(Int64.self, forKey: .resetAt)
        self.resetTimeIso = try c.decodeIfPresent(String.self, forKey: .resetTimeIso)
    }
}

/// Antigravity 5h/7d quota group (`gemini` / `claudeGpt`).
public struct QuotaGroup: Codable, Sendable, Equatable {
    public let title: String
    public let description: String
    public let window5h: QuotaBucket?
    public let window7d: QuotaBucket?

    public enum CodingKeys: String, CodingKey {
        case title = "title"
        case description = "description"
        case window5h = "window5h"
        case window7d = "window7d"
    }

    public init(
        title: String,
        description: String = "",
        window5h: QuotaBucket? = nil,
        window7d: QuotaBucket? = nil
    ) {
        self.title = title
        self.description = description
        self.window5h = window5h
        self.window7d = window7d
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.window5h = try c.decodeIfPresent(QuotaBucket.self, forKey: .window5h)
        self.window7d = try c.decodeIfPresent(QuotaBucket.self, forKey: .window7d)
    }
}

/// Codex OpenAI rate limit snapshot (`Models.kt:CodexOpenAiQuotaUi`).
public struct CodexQuota: Codable, Sendable, Equatable {
    public let available: Bool
    public let planName: String
    public let planType: String
    public let fetchedAt: Int64?
    public let resetCreditsCount: Int
    public let window5h: QuotaBucket?
    public let window7d: QuotaBucket?

    public enum CodingKeys: String, CodingKey {
        case available = "available"
        case planName = "planName"
        case planType = "planType"
        case fetchedAt = "fetchedAt"
        case resetCreditsCount = "resetCreditsCount"
        case window5h = "window5h"
        case window7d = "window7d"
    }

    public init(
        available: Bool = false,
        planName: String = "ChatGPT Plus",
        planType: String = "plus",
        fetchedAt: Int64? = nil,
        resetCreditsCount: Int = 0,
        window5h: QuotaBucket? = nil,
        window7d: QuotaBucket? = nil
    ) {
        self.available = available
        self.planName = planName
        self.planType = planType
        self.fetchedAt = fetchedAt
        self.resetCreditsCount = resetCreditsCount
        self.window5h = window5h
        self.window7d = window7d
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        self.planName = try c.decodeIfPresent(String.self, forKey: .planName) ?? "ChatGPT Plus"
        self.planType = try c.decodeIfPresent(String.self, forKey: .planType) ?? "plus"
        self.fetchedAt = try c.decodeIfPresent(Int64.self, forKey: .fetchedAt)
        self.resetCreditsCount = try c.decodeIfPresent(Int.self, forKey: .resetCreditsCount) ?? 0
        self.window5h = try c.decodeIfPresent(QuotaBucket.self, forKey: .window5h)
        self.window7d = try c.decodeIfPresent(QuotaBucket.self, forKey: .window7d)
    }
}

/// DSH account balance & safety gate snapshot (`Models.kt:DshAccountQuotaUi`).
/// Alignment Spec v1.1 Section 3.4 #5: `cnyBalance`, `usdBalance`, `bonusBalance` are strictly `String?`.
public struct DshQuota: Codable, Sendable, Equatable {
    public let available: Bool
    public let pausedBySafetyGate: Bool
    public let planName: String
    public let accountLabel: String
    public let cnyBalance: String?
    public let usdBalance: String?
    public let bonusBalance: String?
    public let fetchedAt: Int64?

    public enum CodingKeys: String, CodingKey {
        case available = "available"
        case pausedBySafetyGate = "pausedBySafetyGate"
        case planName = "planName"
        case accountLabel = "accountLabel"
        case cnyBalance = "cnyBalance"
        case usdBalance = "usdBalance"
        case bonusBalance = "bonusBalance"
        case fetchedAt = "fetchedAt"
    }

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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        self.pausedBySafetyGate = try c.decodeIfPresent(Bool.self, forKey: .pausedBySafetyGate) ?? false
        self.planName = try c.decodeIfPresent(String.self, forKey: .planName) ?? "DeepSeek Harness"
        self.accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel) ?? ""
        self.cnyBalance = try c.decodeIfPresent(String.self, forKey: .cnyBalance)
        self.usdBalance = try c.decodeIfPresent(String.self, forKey: .usdBalance)
        self.bonusBalance = try c.decodeIfPresent(String.self, forKey: .bonusBalance)
        self.fetchedAt = try c.decodeIfPresent(Int64.self, forKey: .fetchedAt)
    }
}

/// `#30b quota.data` (Bridge -> Phone).
public struct QuotaDataPayload: Codable, Sendable, Equatable {
    public let available: Bool
    public let planName: String
    public let tierCode: String
    public let fetchedAt: Int64?
    public let fromCache: Bool
    public let isStale: Bool?
    public let error: String?
    public let gemini: QuotaGroup?
    public let claudeGpt: QuotaGroup?
    public let codexOpenAi: CodexQuota?
    public let dshQuota: DshQuota?

    public enum CodingKeys: String, CodingKey {
        case available = "available"
        case planName = "planName"
        case tierCode = "tierCode"
        case fetchedAt = "fetchedAt"
        case fromCache = "fromCache"
        case isStale = "isStale"
        case error = "error"
        case gemini = "gemini"
        case claudeGpt = "claudeGpt"
        case codexOpenAi = "codexOpenAi"
        case dshQuota = "dshQuota"
    }

    public init(
        available: Bool = false,
        planName: String = "Antigravity",
        tierCode: String = "",
        fetchedAt: Int64? = nil,
        fromCache: Bool = false,
        isStale: Bool? = nil,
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
        self.isStale = isStale
        self.error = error
        self.gemini = gemini
        self.claudeGpt = claudeGpt
        self.codexOpenAi = codexOpenAi
        self.dshQuota = dshQuota
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        self.planName = try c.decodeIfPresent(String.self, forKey: .planName) ?? "Antigravity"
        self.tierCode = try c.decodeIfPresent(String.self, forKey: .tierCode) ?? ""
        self.fetchedAt = try c.decodeIfPresent(Int64.self, forKey: .fetchedAt)
        self.fromCache = try c.decodeIfPresent(Bool.self, forKey: .fromCache) ?? false
        self.isStale = try c.decodeIfPresent(Bool.self, forKey: .isStale)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.gemini = try c.decodeIfPresent(QuotaGroup.self, forKey: .gemini)
        self.claudeGpt = try c.decodeIfPresent(QuotaGroup.self, forKey: .claudeGpt)
        self.codexOpenAi = try c.decodeIfPresent(CodexQuota.self, forKey: .codexOpenAi)
        self.dshQuota = try c.decodeIfPresent(DshQuota.self, forKey: .dshQuota)
    }

    /// Matches `Models.kt:QuotaDashboardState.isStale(nowMs)` (> 15 minutes or nil `fetchedAt`).
    public func isQuotaStale(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        if isStale == true { return true }
        guard let ts = fetchedAt else { return true }
        return (nowMs - ts) > ProtocolConstants.quotaStaleThresholdMs
    }
}

/// `#31a metrics.get` (Phone -> Bridge).
public struct MetricsGetPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
    }

    public init(sessionId: String, source: String) {
        self.sessionId = sessionId
        self.source = source
    }
}

/// `#31b metrics.data` (Bridge -> Phone).
/// Aligned with all 34 wire keys from `metrics-service.mjs` & `Models.kt:SessionMetricsState`,
/// including graceful decoding of sparse `{"ok":true,"enabled":false,"sessionId":...,"source":...,"ts":...}` packets
/// (Alignment Spec v1.1 Section 3.4 #5).
public struct SessionMetricsPayload: Codable, Sendable, Equatable {
    public let ok: Bool?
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
    public let contextPhysicalMax: Int64?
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

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case enabled = "enabled"
        case available = "available"
        case sessionId = "sessionId"
        case source = "source"
        case model = "model"
        case modelId = "modelId"
        case state = "state"
        case dataSource = "dataSource"
        case ttftMs = "ttftMs"
        case ttftEstimated = "ttftEstimated"
        case decodeTps = "decodeTps"
        case decodeTpsEstimated = "decodeTpsEstimated"
        case e2eTps = "e2eTps"
        case e2eTpsEstimated = "e2eTpsEstimated"
        case tpsWindowSec = "tpsWindowSec"
        case outputTokens = "outputTokens"
        case outputTokensEstimated = "outputTokensEstimated"
        case thinkingTokens = "thinkingTokens"
        case responseTokens = "responseTokens"
        case contextUsed = "contextUsed"
        case contextMax = "contextMax"
        case contextPhysicalMax = "contextPhysicalMax"
        case contextPct = "contextPct"
        case cacheHitPct = "cacheHitPct"
        case estCostReply = "estCostReply"
        case estCostSession = "estCostSession"
        case costEstimated = "costEstimated"
        case priceDefaulted = "priceDefaulted"
        case pricingLabel = "pricingLabel"
        case pricingUpdatedAt = "pricingUpdatedAt"
        case replyTurns = "replyTurns"
        case sessionTurns = "sessionTurns"
        case ts = "ts"
    }

    public init(
        ok: Bool? = true,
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
        contextPhysicalMax: Int64? = nil,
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
        self.ok = ok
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
        self.contextPhysicalMax = contextPhysicalMax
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
        self.enabled = decodedEnabled
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? decodedEnabled
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.modelId = try c.decodeIfPresent(String.self, forKey: .modelId) ?? ""
        self.state = try c.decodeIfPresent(String.self, forKey: .state) ?? "idle"
        self.dataSource = try c.decodeIfPresent(String.self, forKey: .dataSource) ?? "none"
        self.ttftMs = try c.decodeIfPresent(Int64.self, forKey: .ttftMs)
        self.ttftEstimated = try c.decodeIfPresent(Bool.self, forKey: .ttftEstimated) ?? false
        self.decodeTps = try c.decodeIfPresent(Double.self, forKey: .decodeTps)
        self.decodeTpsEstimated = try c.decodeIfPresent(Bool.self, forKey: .decodeTpsEstimated) ?? false
        self.e2eTps = try c.decodeIfPresent(Double.self, forKey: .e2eTps)
        self.e2eTpsEstimated = try c.decodeIfPresent(Bool.self, forKey: .e2eTpsEstimated) ?? false
        self.tpsWindowSec = try c.decodeIfPresent(Int.self, forKey: .tpsWindowSec) ?? 3
        self.outputTokens = try c.decodeIfPresent(Int64.self, forKey: .outputTokens) ?? 0
        self.outputTokensEstimated = try c.decodeIfPresent(Bool.self, forKey: .outputTokensEstimated) ?? false
        self.thinkingTokens = try c.decodeIfPresent(Int64.self, forKey: .thinkingTokens)
        self.responseTokens = try c.decodeIfPresent(Int64.self, forKey: .responseTokens)
        self.contextUsed = try c.decodeIfPresent(Int64.self, forKey: .contextUsed)
        self.contextMax = try c.decodeIfPresent(Int64.self, forKey: .contextMax)
        self.contextPhysicalMax = try c.decodeIfPresent(Int64.self, forKey: .contextPhysicalMax)
        self.contextPct = try c.decodeIfPresent(Double.self, forKey: .contextPct)
        self.cacheHitPct = try c.decodeIfPresent(Double.self, forKey: .cacheHitPct)
        self.estCostReply = try c.decodeIfPresent(Double.self, forKey: .estCostReply)
        self.estCostSession = try c.decodeIfPresent(Double.self, forKey: .estCostSession)
        self.costEstimated = try c.decodeIfPresent(Bool.self, forKey: .costEstimated) ?? false
        self.priceDefaulted = try c.decodeIfPresent(Bool.self, forKey: .priceDefaulted) ?? false
        self.pricingLabel = try c.decodeIfPresent(String.self, forKey: .pricingLabel) ?? ""
        self.pricingUpdatedAt = try c.decodeIfPresent(String.self, forKey: .pricingUpdatedAt) ?? ""
        self.replyTurns = try c.decodeIfPresent(Int.self, forKey: .replyTurns) ?? 0
        self.sessionTurns = try c.decodeIfPresent(Int.self, forKey: .sessionTurns) ?? 0
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }

    /// Matches `Models.kt:SessionMetricsState.hasDisplayableMetrics()`.
    public var hasDisplayableMetrics: Bool {
        guard enabled && available else { return false }
        return decodeTps != nil
            || e2eTps != nil
            || ttftMs != nil
            || outputTokens > 0
            || contextPct != nil
            || (estCostSession != nil && (estCostSession ?? 0) > 0.0)
            || state == "generating"
    }
}

/// `#32a artifact.get` (Phone -> Bridge).
public struct ArtifactGetPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let artifactId: String
    public let mode: ArtifactRequestMode

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case artifactId = "artifactId"
        case mode = "mode"
    }

    public init(sessionId: String, artifactId: String, mode: ArtifactRequestMode) {
        self.sessionId = sessionId
        self.artifactId = artifactId
        self.mode = mode
    }
}

/// `#32b file.download` (Phone -> Bridge).
public struct FileDownloadPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let filePath: String

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case filePath = "filePath"
    }

    public init(sessionId: String, filePath: String) {
        self.sessionId = sessionId
        self.filePath = filePath
    }
}

/// `#32c artifact.data` (Bridge -> Phone).
/// Alignment Spec v1.1 Section 3.4 #1: Maps wire `"canDownloadFile"` (`session-service.mjs:418`)
/// with backward-compatible fallback to `"canDownload"`.
public struct ArtifactDataPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let mode: String?
    public let sessionId: String?
    public let artifactId: String
    public let name: String?
    public let kind: String?
    public let mimeType: String?
    public let filePath: String?
    public let sizeBytes: Int64?
    public let textContent: String?
    public let base64Data: String?
    public let addLines: Int?
    public let delLines: Int?
    public let canDownloadFile: Bool?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case mode = "mode"
        case sessionId = "sessionId"
        case artifactId = "artifactId"
        case name = "name"
        case kind = "kind"
        case mimeType = "mimeType"
        case filePath = "filePath"
        case sizeBytes = "sizeBytes"
        case textContent = "textContent"
        case base64Data = "base64Data"
        case addLines = "addLines"
        case delLines = "delLines"
        case canDownloadFile = "canDownloadFile"
        case error = "error"
    }

    private enum FallbackCodingKeys: String, CodingKey {
        case canDownload = "canDownload"
    }

    public init(
        ok: Bool,
        mode: String? = nil,
        sessionId: String? = nil,
        artifactId: String,
        name: String? = nil,
        kind: String? = nil,
        mimeType: String? = nil,
        filePath: String? = nil,
        sizeBytes: Int64? = nil,
        textContent: String? = nil,
        base64Data: String? = nil,
        addLines: Int? = nil,
        delLines: Int? = nil,
        canDownloadFile: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.mode = mode
        self.sessionId = sessionId
        self.artifactId = artifactId
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.filePath = filePath
        self.sizeBytes = sizeBytes
        self.textContent = textContent
        self.base64Data = base64Data
        self.addLines = addLines
        self.delLines = delLines
        self.canDownloadFile = canDownloadFile
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fb = try decoder.container(keyedBy: FallbackCodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.mode = try c.decodeIfPresent(String.self, forKey: .mode)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.artifactId = try c.decodeIfPresent(String.self, forKey: .artifactId) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind)
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        self.filePath = try c.decodeIfPresent(String.self, forKey: .filePath)
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        self.textContent = try c.decodeIfPresent(String.self, forKey: .textContent)
        self.base64Data = try c.decodeIfPresent(String.self, forKey: .base64Data)
        self.addLines = try c.decodeIfPresent(Int.self, forKey: .addLines)
        self.delLines = try c.decodeIfPresent(Int.self, forKey: .delLines)
        self.canDownloadFile = try c.decodeIfPresent(Bool.self, forKey: .canDownloadFile)
            ?? (try fb.decodeIfPresent(Bool.self, forKey: .canDownload))
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    /// Resolved download capability flag (defaults to `true` matching `MonitorRepository.kt:1377`).
    public var canDownload: Bool {
        canDownloadFile ?? true
    }
}

/// `#32d artifact.chunk` (Bridge -> Phone, 256KB raw chunk Base64 download).
public struct ArtifactChunkPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let transferId: String
    public let sessionId: String
    public let artifactId: String
    public let name: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let chunkIndex: Int
    public let totalChunks: Int
    public let base64Chunk: String

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case transferId = "transferId"
        case sessionId = "sessionId"
        case artifactId = "artifactId"
        case name = "name"
        case mimeType = "mimeType"
        case sizeBytes = "sizeBytes"
        case chunkIndex = "chunkIndex"
        case totalChunks = "totalChunks"
        case base64Chunk = "base64Chunk"
    }

    public init(
        ok: Bool = true,
        transferId: String,
        sessionId: String,
        artifactId: String,
        name: String,
        mimeType: String,
        sizeBytes: Int64,
        chunkIndex: Int,
        totalChunks: Int,
        base64Chunk: String
    ) {
        self.ok = ok
        self.transferId = transferId
        self.sessionId = sessionId
        self.artifactId = artifactId
        self.name = name
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.chunkIndex = chunkIndex
        self.totalChunks = totalChunks
        self.base64Chunk = base64Chunk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        self.transferId = try c.decodeIfPresent(String.self, forKey: .transferId) ?? ""
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.artifactId = try c.decodeIfPresent(String.self, forKey: .artifactId) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "artifact.bin"
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "application/octet-stream"
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        self.chunkIndex = try c.decodeIfPresent(Int.self, forKey: .chunkIndex) ?? 0
        self.totalChunks = max(1, try c.decodeIfPresent(Int.self, forKey: .totalChunks) ?? 1)
        self.base64Chunk = try c.decodeIfPresent(String.self, forKey: .base64Chunk) ?? ""
    }
}

/// `#33a upload.chunk` (Phone -> Bridge, 256KB raw chunk Base64 upload).
public struct UploadChunkPayload: Codable, Sendable, Equatable {
    public let uploadId: String
    public let sessionId: String
    public let source: String
    public let fileName: String
    public let mimeType: String
    public let chunkIndex: Int
    public let totalChunks: Int
    public let base64Chunk: String

    public enum CodingKeys: String, CodingKey {
        case uploadId = "uploadId"
        case sessionId = "sessionId"
        case source = "source"
        case fileName = "fileName"
        case mimeType = "mimeType"
        case chunkIndex = "chunkIndex"
        case totalChunks = "totalChunks"
        case base64Chunk = "base64Chunk"
    }

    public init(
        uploadId: String,
        sessionId: String,
        source: String,
        fileName: String,
        mimeType: String,
        chunkIndex: Int,
        totalChunks: Int,
        base64Chunk: String
    ) {
        self.uploadId = uploadId
        self.sessionId = sessionId
        self.source = source
        self.fileName = fileName
        self.mimeType = mimeType
        self.chunkIndex = chunkIndex
        self.totalChunks = totalChunks
        self.base64Chunk = base64Chunk
    }
}

/// `#33b upload.complete` (Phone -> Bridge).
public struct UploadCompletePayload: Codable, Sendable, Equatable {
    public let uploadId: String
    public let sessionId: String
    public let source: String
    public let deliverToChat: Bool
    public let promptText: String
    public let modelId: String?

    public enum CodingKeys: String, CodingKey {
        case uploadId = "uploadId"
        case sessionId = "sessionId"
        case source = "source"
        case deliverToChat = "deliverToChat"
        case promptText = "promptText"
        case modelId = "modelId"
    }

    public init(
        uploadId: String,
        sessionId: String,
        source: String,
        deliverToChat: Bool,
        promptText: String,
        modelId: String? = nil
    ) {
        self.uploadId = uploadId
        self.sessionId = sessionId
        self.source = source
        self.deliverToChat = deliverToChat
        self.promptText = promptText
        self.modelId = modelId
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uploadId, forKey: .uploadId)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(source, forKey: .source)
        try c.encode(deliverToChat, forKey: .deliverToChat)
        try c.encode(promptText, forKey: .promptText)
        if let modelId, !modelId.isEmpty {
            try c.encode(modelId, forKey: .modelId)
        }
    }
}

/// `#33c upload.ack` (Bridge -> Phone).
public struct UploadAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let uploadId: String
    public let sessionId: String?
    public let source: String?
    public let fileName: String?
    public let savedPath: String?
    public let deliveredToChat: Bool?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case uploadId = "uploadId"
        case sessionId = "sessionId"
        case source = "source"
        case fileName = "fileName"
        case savedPath = "savedPath"
        case deliveredToChat = "deliveredToChat"
        case error = "error"
    }

    public init(
        ok: Bool,
        uploadId: String,
        sessionId: String? = nil,
        source: String? = nil,
        fileName: String? = nil,
        savedPath: String? = nil,
        deliveredToChat: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.uploadId = uploadId
        self.sessionId = sessionId
        self.source = source
        self.fileName = fileName
        self.savedPath = savedPath
        self.deliveredToChat = deliveredToChat
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.uploadId = try c.decodeIfPresent(String.self, forKey: .uploadId) ?? ""
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        self.savedPath = try c.decodeIfPresent(String.self, forKey: .savedPath)
        self.deliveredToChat = try c.decodeIfPresent(Bool.self, forKey: .deliveredToChat)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// `#34 event.notify` (Bridge -> Phone; resilient to `"assistant.persona"` & explicit `null` fields).
public struct EventNotifyPayload: Codable, Sendable, Equatable {
    public let notifyId: String
    public let seq: Int?
    public let category: String
    public let title: String
    public let body: String
    public let sessionId: String
    public let source: String
    public let project: String
    public let riskLevel: RiskLevel?
    public let approvalId: String?
    public let commandPreview: String?
    public let ts: Int64

    public enum CodingKeys: String, CodingKey {
        case notifyId = "notifyId"
        case seq = "seq"
        case category = "category"
        case title = "title"
        case body = "body"
        case sessionId = "sessionId"
        case source = "source"
        case project = "project"
        case riskLevel = "riskLevel"
        case approvalId = "approvalId"
        case commandPreview = "commandPreview"
        case ts = "ts"
    }

    public init(
        notifyId: String,
        seq: Int? = nil,
        category: String,
        title: String,
        body: String,
        sessionId: String = "",
        source: String = "antigravity",
        project: String = "",
        riskLevel: RiskLevel? = nil,
        approvalId: String? = nil,
        commandPreview: String? = nil,
        ts: Int64
    ) {
        self.notifyId = notifyId
        self.seq = seq
        self.category = category
        self.title = title
        self.body = body
        self.sessionId = sessionId
        self.source = source
        self.project = project
        self.riskLevel = riskLevel
        self.approvalId = approvalId
        self.commandPreview = commandPreview
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.notifyId = try c.decodeIfPresent(String.self, forKey: .notifyId) ?? ""
        self.seq = try c.decodeIfPresent(Int.self, forKey: .seq)
        let cat = try c.decodeIfPresent(String.self, forKey: .category) ?? "event.notify"
        self.category = cat
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        let bodyText = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        self.body = bodyText
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "antigravity"
        self.project = try c.decodeIfPresent(String.self, forKey: .project) ?? ""
        let cmdPreview = try c.decodeIfPresent(String.self, forKey: .commandPreview)
        self.commandPreview = cmdPreview
        self.approvalId = try c.decodeIfPresent(String.self, forKey: .approvalId)

        let rawRisk = try c.decodeIfPresent(String.self, forKey: .riskLevel)
        if let rawRisk {
            self.riskLevel = RiskLevel.evaluateFailClosed(raw: rawRisk, commandPreview: cmdPreview ?? bodyText)
        } else if cat == "approval.pending" {
            // Fail-closed: approval notification without explicit riskLevel is always treated as `.high`
            self.riskLevel = .high
        } else {
            self.riskLevel = nil
        }

        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }

    public var parsedCategory: NotifyCategory {
        NotifyCategory(rawWireValue: category)
    }

    /// Converts an `approval.pending` notification into a canonical `PendingApproval` item.
    public func toPendingApprovalIfApplicable() -> PendingApproval? {
        guard category == "approval.pending",
              let aid = approvalId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !aid.isEmpty else {
            return nil
        }
        let previewText = (commandPreview?.isEmpty == false ? commandPreview! : body)
        let resolvedRisk = RiskLevel.evaluateFailClosed(raw: riskLevel?.rawValue, commandPreview: previewText)
        return PendingApproval(
            approvalId: aid,
            sessionId: sessionId,
            source: source,
            project: project.isEmpty ? "Project" : project,
            title: title.isEmpty ? "待确认操作" : title,
            commandPreview: previewText,
            riskLevel: resolvedRisk,
            ts: ts
        )
    }
}

/// Pending approval item (`#35b approval.list` element & `#37 approval.pending` standalone frame).
/// Alignment Spec v1.1 Section 3.4 #2: Decodes `ts ?? createdAt ?? 0` and enforces fail-closed `RiskLevel`.
public struct PendingApproval: Codable, Sendable, Equatable, Identifiable {
    public var id: String { approvalId }

    public let approvalId: String
    public let sessionId: String
    public let source: String
    public let project: String
    public let title: String
    public let commandPreview: String
    public let riskLevel: RiskLevel
    public let ts: Int64
    public let createdAt: Int64?

    public enum CodingKeys: String, CodingKey {
        case approvalId = "approvalId"
        case sessionId = "sessionId"
        case source = "source"
        case project = "project"
        case title = "title"
        case commandPreview = "commandPreview"
        case riskLevel = "riskLevel"
        case ts = "ts"
        case createdAt = "createdAt"
    }

    private enum FallbackCodingKeys: String, CodingKey {
        case body = "body"
    }

    public init(
        approvalId: String,
        sessionId: String = "",
        source: String = "antigravity",
        project: String = "Project",
        title: String = "待确认操作",
        commandPreview: String,
        riskLevel: RiskLevel,
        ts: Int64,
        createdAt: Int64? = nil
    ) {
        self.approvalId = approvalId
        self.sessionId = sessionId
        self.source = source
        self.project = project
        self.title = title
        self.commandPreview = commandPreview
        self.riskLevel = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .high : riskLevel
        self.ts = ts
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fb = try decoder.container(keyedBy: FallbackCodingKeys.self)
        self.approvalId = try c.decodeIfPresent(String.self, forKey: .approvalId) ?? ""
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "antigravity"
        self.project = try c.decodeIfPresent(String.self, forKey: .project) ?? "Project"
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "待确认操作"
        let cmd = try c.decodeIfPresent(String.self, forKey: .commandPreview)
            ?? (try fb.decodeIfPresent(String.self, forKey: .body))
            ?? ""
        self.commandPreview = cmd
        let rawRisk = try c.decodeIfPresent(String.self, forKey: .riskLevel)
        self.riskLevel = RiskLevel.evaluateFailClosed(raw: rawRisk, commandPreview: cmd)
        let decodedCreatedAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt)
        let decodedTs = try c.decodeIfPresent(Int64.self, forKey: .ts)
        self.createdAt = decodedCreatedAt
        self.ts = decodedTs ?? decodedCreatedAt ?? 0
    }
}

/// `#35b approval.list` (Bridge -> Phone).
public struct ApprovalListPayload: Codable, Sendable, Equatable {
    public let approvals: [PendingApproval]

    public enum CodingKeys: String, CodingKey {
        case approvals = "approvals"
    }

    public init(approvals: [PendingApproval]) {
        self.approvals = approvals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.approvals = try c.decodeIfPresent([PendingApproval].self, forKey: .approvals) ?? []
    }
}

/// `#36a approval.respond` (Phone -> Bridge).
public struct ApprovalRespondPayload: Codable, Sendable, Equatable {
    public let approvalId: String
    public let sessionId: String
    public let decision: ApprovalDecision
    public let pinVerified: Bool

    public enum CodingKeys: String, CodingKey {
        case approvalId = "approvalId"
        case sessionId = "sessionId"
        case decision = "decision"
        case pinVerified = "pinVerified"
    }

    public init(
        approvalId: String,
        sessionId: String,
        decision: ApprovalDecision,
        pinVerified: Bool
    ) {
        self.approvalId = approvalId
        self.sessionId = sessionId
        self.decision = decision
        self.pinVerified = pinVerified
    }
}

/// `#36b approval.ack` (Bridge -> Phone).
public struct ApprovalAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let approvalId: String
    public let sessionId: String?
    public let decision: String?
    public let executedVia: String?
    public let code: String?
    public let message: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case approvalId = "approvalId"
        case sessionId = "sessionId"
        case decision = "decision"
        case executedVia = "executedVia"
        case code = "code"
        case message = "message"
    }

    public init(
        ok: Bool,
        approvalId: String,
        sessionId: String? = nil,
        decision: String? = nil,
        executedVia: String? = nil,
        code: String? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.approvalId = approvalId
        self.sessionId = sessionId
        self.decision = decision
        self.executedVia = executedVia
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.approvalId = try c.decodeIfPresent(String.self, forKey: .approvalId) ?? ""
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.decision = try c.decodeIfPresent(String.self, forKey: .decision)
        self.executedVia = try c.decodeIfPresent(String.self, forKey: .executedVia)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
    }

    /// True when Bridge blocked an unverified high-risk approval (`code == "pin_required"`).
    public var isPinRequired: Bool {
        !ok && code == "pin_required"
    }
}

// MARK: - Cross-Module Typealiases (for seamless binding with ClawBridgeCore / ClawBridgeSecurity / ClawBridgeUI)

public typealias SessionMetricsState = SessionMetricsPayload
public typealias PendingApprovalItem = PendingApproval
public typealias ApprovalRespondCommand = ApprovalRespondPayload
