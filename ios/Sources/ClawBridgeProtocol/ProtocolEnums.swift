import Foundation

/// Active phone transport mode (`"lan"` or `"wan"`).
/// Aligned 1:1 with Android `ConnectionMode` (`ConnectionTransport.kt`).
public enum ConnectionMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case lan = "lan"
    case wan = "wan"

    public var wireValue: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .lan: return "内网直连"
        case .wan: return "外网中继"
        }
    }

    /// Parses wire/persisted string case-insensitively, defaulting to `.wan` (matches Android `ConnectionMode.fromWire`).
    public static func fromWire(_ raw: String?) -> ConnectionMode {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.caseInsensitiveCompare("lan") == .orderedSame else {
            return .wan
        }
        return .lan
    }
}

/// Supported desktop AI engine sources (`"antigravity"`, `"codex"`, `"dsh"`).
public enum EngineSource: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case antigravity = "antigravity"
    case codex = "codex"
    case dsh = "dsh"

    public static func fromWire(_ raw: String?) -> EngineSource {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex": return .codex
        case "dsh": return .dsh
        default: return .antigravity
        }
    }

    public var badgeLabel: String {
        switch self {
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case .dsh: return "DSH"
        }
    }
}

/// Session execution lifecycle state.
public enum SessionStatus: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case running = "running"
    case waitingApproval = "waiting_approval"
    case done = "done"
    case error = "error"

    public static func fromWire(_ raw: String?) -> SessionStatus {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": return .running
        case "waiting_approval": return .waitingApproval
        case "error": return .error
        default: return .done
        }
    }
}

/// Chat message speaker role.
public enum ChatRole: String, Codable, Sendable, Equatable, Hashable {
    case user = "user"
    case agent = "agent"
}

/// Chat message delivery/streaming status.
public enum ChatMessageStatus: String, Codable, Sendable, Equatable, Hashable {
    case streaming = "streaming"
    case done = "done"
    case error = "error"
}

/// Session artifact category.
public enum ArtifactKind: String, Codable, Sendable, Equatable, Hashable {
    case image = "image"
    case markdown = "markdown"
    case diff = "diff"
    case file = "file"

    public static func fromWire(_ raw: String?) -> ArtifactKind {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "image": return .image
        case "markdown": return .markdown
        case "diff": return .diff
        default: return .file
        }
    }
}

/// Mode parameter for `artifact.get`.
public enum ArtifactRequestMode: String, Codable, Sendable, Equatable, Hashable {
    case preview = "preview"
    case download = "download"
}

/// Quick command capsule keys (`bridge/src/index.mjs:52-56`).
public enum QuickCommandKey: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case `continue` = "continue"
    case startPlan = "start_plan"
    case reportProgress = "report_progress"

    public var displayLabel: String {
        switch self {
        case .continue: return "继续"
        case .startPlan: return "按计划开工"
        case .reportProgress: return "先汇报进度"
        }
    }

    /// Canonical desktop bridge prompt template (`QUICK_COMMAND_TEMPLATES` in `bridge/src/index.mjs`).
    public var defaultPromptText: String {
        switch self {
        case .continue:
            return "继续执行下一步，完成后简要告知结果。"
        case .startPlan:
            return "按计划开始开工执行，遇到高风险操作前请先请求确认。"
        case .reportProgress:
            return "请先简要汇报当前已完成进度、正在执行的任务与下一步计划。"
        }
    }
}

/// Notification event category (`event.notify.category`), with forward-compatible fallback
/// for `"assistant.persona"` and future server categories (Alignment Spec v1.1 Section 3.4 #5).
public enum NotifyCategory: Codable, Sendable, Equatable, Hashable {
    case approvalPending
    case taskDone
    case taskError
    case assistantPersona
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .approvalPending: return "approval.pending"
        case .taskDone: return "task.done"
        case .taskError: return "task.error"
        case .assistantPersona: return "assistant.persona"
        case .unknown(let s): return s
        }
    }

    public init(rawWireValue: String) {
        switch rawWireValue.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "approval.pending": self = .approvalPending
        case "task.done": self = .taskDone
        case "task.error": self = .taskError
        case "assistant.persona": self = .assistantPersona
        case let other: self = .unknown(other)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawWireValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Approval operation risk classification (`"low"` vs `"high"`).
///
/// Security Iron Rule (Alignment Spec Section 1.3 & Section 3.4 #2):
/// Clients MUST NEVER downgrade risk levels; any missing, unrecognized, or empty-command
/// value fail-closes strictly to `.high`.
public enum RiskLevel: String, Codable, Sendable, Equatable, Hashable {
    case low = "low"
    case high = "high"

    /// Fail-closed evaluator matching `notification-engine.mjs:classifyApprovalRisk` and `MonitorRepository.kt`.
    public static func evaluateFailClosed(raw: String?, commandPreview: String? = nil) -> RiskLevel {
        guard let cleanRaw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              cleanRaw == "low" else {
            return .high
        }
        if let preview = commandPreview,
           preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .high
        }
        return .low
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = RiskLevel.evaluateFailClosed(raw: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// User approval decision (`"approve"` or `"reject"`).
public enum ApprovalDecision: String, Codable, Sendable, Equatable, Hashable {
    case approve = "approve"
    case reject = "reject"
}

/// Known `hello.error` codes on WAN Relay, with forward-compatible `.other(String)`.
public enum HelloErrorCode: Codable, Sendable, Equatable, Hashable {
    case authTimeout
    case unauthorized
    case invalidHello
    case roleConflict
    case invalidToken
    case other(String)

    public var rawValue: String {
        switch self {
        case .authTimeout: return "auth_timeout"
        case .unauthorized: return "unauthorized"
        case .invalidHello: return "invalid_hello"
        case .roleConflict: return "role_conflict"
        case .invalidToken: return "invalid_token"
        case .other(let raw): return raw
        }
    }

    public init(rawWireValue: String) {
        switch rawWireValue {
        case "auth_timeout": self = .authTimeout
        case "unauthorized": self = .unauthorized
        case "invalid_hello": self = .invalidHello
        case "role_conflict": self = .roleConflict
        case "invalid_token": self = .invalidToken
        default: self = .other(rawWireValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.init(rawWireValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Known `auth.error` codes on LAN Direct (`lan-server.mjs`), including `"unauthorized"` and `.other(String)`.
public enum AuthErrorCode: Codable, Sendable, Equatable, Hashable {
    case invalidLanToken
    case rateLimited
    case authTimeout
    case unauthorized
    case other(String)

    public var rawValue: String {
        switch self {
        case .invalidLanToken: return "invalid_lan_token"
        case .rateLimited: return "rate_limited"
        case .authTimeout: return "auth_timeout"
        case .unauthorized: return "unauthorized"
        case .other(let raw): return raw
        }
    }

    public init(rawWireValue: String) {
        switch rawWireValue {
        case "invalid_lan_token": self = .invalidLanToken
        case "rate_limited": self = .rateLimited
        case "auth_timeout": self = .authTimeout
        case "unauthorized": self = .unauthorized
        default: self = .other(rawWireValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.init(rawWireValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
