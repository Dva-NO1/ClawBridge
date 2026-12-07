import Foundation

// MARK: - 3.2 Sessions, Messaging, Models & Project Creation Domain & Payloads (#16–#28)

/// Session list item and snapshot header (`Models.kt:SessionSummaryUi` & `session-service.mjs`).
public struct SessionSummary: Codable, Sendable, Equatable, Identifiable {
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
    public let cdpAvailable: Bool?

    public enum CodingKeys: String, CodingKey {
        case id = "id"
        case source = "source"
        case title = "title"
        case project = "project"
        case workspacePath = "workspacePath"
        case preview = "preview"
        case status = "status"
        case stepCount = "stepCount"
        case subagentCount = "subagentCount"
        case runningSubagentCount = "runningSubagentCount"
        case updatedAt = "updatedAt"
        case currentModelId = "currentModelId"
        case currentModelLabel = "currentModelLabel"
        case cdpAvailable = "cdpAvailable"
    }

    public init(
        id: String,
        source: String = "antigravity",
        title: String,
        project: String,
        workspacePath: String = "",
        preview: String = "",
        status: String = "done",
        stepCount: Int = 0,
        subagentCount: Int = 0,
        runningSubagentCount: Int = 0,
        updatedAt: Int64,
        currentModelId: String = "",
        currentModelLabel: String = "",
        cdpAvailable: Bool? = nil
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
        self.cdpAvailable = cdpAvailable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "antigravity"
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "未命名会话"
        self.project = try c.decodeIfPresent(String.self, forKey: .project) ?? "默认项目"
        self.workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath) ?? ""
        self.preview = try c.decodeIfPresent(String.self, forKey: .preview) ?? ""
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        self.stepCount = try c.decodeIfPresent(Int.self, forKey: .stepCount) ?? 0
        self.subagentCount = try c.decodeIfPresent(Int.self, forKey: .subagentCount) ?? 0
        self.runningSubagentCount = try c.decodeIfPresent(Int.self, forKey: .runningSubagentCount) ?? 0
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.currentModelId = try c.decodeIfPresent(String.self, forKey: .currentModelId) ?? ""
        self.currentModelLabel = try c.decodeIfPresent(String.self, forKey: .currentModelLabel) ?? ""
        self.cdpAvailable = try c.decodeIfPresent(Bool.self, forKey: .cdpAvailable)
    }

    public var engineSource: EngineSource {
        EngineSource.fromWire(source)
    }

    public var sessionStatus: SessionStatus {
        SessionStatus.fromWire(status)
    }
}

/// `#17 session.list` (Bridge -> Phone).
public struct SessionListPayload: Codable, Sendable, Equatable {
    public let sessions: [SessionSummary]
    public let cdpAvailable: Bool
    public let cdpNote: String?
    public let ts: Int64

    public enum CodingKeys: String, CodingKey {
        case sessions = "sessions"
        case cdpAvailable = "cdpAvailable"
        case cdpNote = "cdpNote"
        case ts = "ts"
    }

    public init(
        sessions: [SessionSummary],
        cdpAvailable: Bool = false,
        cdpNote: String? = nil,
        ts: Int64
    ) {
        self.sessions = sessions
        self.cdpAvailable = cdpAvailable
        self.cdpNote = cdpNote
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessions = try c.decodeIfPresent([SessionSummary].self, forKey: .sessions) ?? []
        self.cdpAvailable = try c.decodeIfPresent(Bool.self, forKey: .cdpAvailable) ?? false
        self.cdpNote = try c.decodeIfPresent(String.self, forKey: .cdpNote)
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }
}

/// `#18 session.open` (Phone -> Bridge).
public struct SessionOpenPayload: Codable, Sendable, Equatable {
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

    public init(sessionId: String, source: EngineSource) {
        self.sessionId = sessionId
        self.source = source.rawValue
    }
}

/// Chat turn message (`Models.kt:ChatMessageUi`).
public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let role: String
    public let text: String
    public let thinkingSummary: String
    public let toolSteps: [String]
    public let status: String
    public let ts: Int64

    public enum CodingKeys: String, CodingKey {
        case id = "id"
        case role = "role"
        case text = "text"
        case thinkingSummary = "thinkingSummary"
        case toolSteps = "toolSteps"
        case status = "status"
        case ts = "ts"
    }

    public init(
        id: String,
        role: String,
        text: String,
        thinkingSummary: String = "",
        toolSteps: [String] = [],
        status: String = "done",
        ts: Int64
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinkingSummary = thinkingSummary
        self.toolSteps = toolSteps
        self.status = status
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.role = try c.decodeIfPresent(String.self, forKey: .role) ?? "agent"
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.thinkingSummary = try c.decodeIfPresent(String.self, forKey: .thinkingSummary) ?? ""
        self.toolSteps = try c.decodeIfPresent([String].self, forKey: .toolSteps) ?? []
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }
}

/// Subagent status item (`Models.kt:SubagentUi`).
public struct Subagent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let agentName: String
    public let role: String
    public let status: String
    public let stepCount: Int
    public let preview: String
    public let updatedAt: Int64

    public enum CodingKeys: String, CodingKey {
        case id = "id"
        case agentName = "agentName"
        case role = "role"
        case status = "status"
        case stepCount = "stepCount"
        case preview = "preview"
        case updatedAt = "updatedAt"
    }

    public init(
        id: String,
        agentName: String = "subagent",
        role: String = "",
        status: String = "done",
        stepCount: Int = 0,
        preview: String = "",
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.agentName = agentName
        self.role = role
        self.status = status
        self.stepCount = stepCount
        self.preview = preview
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.agentName = try c.decodeIfPresent(String.self, forKey: .agentName) ?? "subagent"
        self.role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        self.stepCount = try c.decodeIfPresent(Int.self, forKey: .stepCount) ?? 0
        self.preview = try c.decodeIfPresent(String.self, forKey: .preview) ?? ""
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
    }
}

/// Session artifact metadata item (`Models.kt:ArtifactItemUi`, Alignment Spec v1.1 Section 3.4 #3).
public struct ArtifactItem: Codable, Sendable, Equatable, Identifiable {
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

    public enum CodingKeys: String, CodingKey {
        case artifactId = "artifactId"
        case name = "name"
        case kind = "kind"
        case mimeType = "mimeType"
        case sizeBytes = "sizeBytes"
        case updatedAt = "updatedAt"
        case addLines = "addLines"
        case delLines = "delLines"
        case filePath = "filePath"
    }

    public init(
        artifactId: String,
        name: String,
        kind: String = "file",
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.artifactId = try c.decodeIfPresent(String.self, forKey: .artifactId) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "file"
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "application/octet-stream"
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.addLines = try c.decodeIfPresent(Int.self, forKey: .addLines) ?? 0
        self.delLines = try c.decodeIfPresent(Int.self, forKey: .delLines) ?? 0
        self.filePath = try c.decodeIfPresent(String.self, forKey: .filePath) ?? ""
    }

    public var artifactKind: ArtifactKind {
        ArtifactKind.fromWire(kind)
    }
}

/// Selectable engine model catalog option (`Models.kt:ModelOptionUi`).
public struct ModelOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(source):\(modelId)" }

    public let modelId: String
    public let label: String
    public let source: String
    public let tag: String
    public let description: String
    public let remainingPercent: Int?

    public enum CodingKeys: String, CodingKey {
        case modelId = "modelId"
        case label = "label"
        case source = "source"
        case tag = "tag"
        case description = "description"
        case remainingPercent = "remainingPercent"
    }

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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = try c.decodeIfPresent(String.self, forKey: .modelId) ?? ""
        self.modelId = decodedId
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? decodedId
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "antigravity"
        self.tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.remainingPercent = try c.decodeIfPresent(Int.self, forKey: .remainingPercent)
    }
}

/// Single selectable option inside an Antigravity `ask_question` prompt (`PendingQuestionItem.options[]`).
public struct PendingQuestionOption: Codable, Sendable, Equatable, Identifiable {
    public let index: Int
    public let id: String
    public let label: String
    public let description: String
    public let rawValue: String
    public let isRecommended: Bool

    public enum CodingKeys: String, CodingKey {
        case index = "index"
        case id = "id"
        case label = "label"
        case description = "description"
        case rawValue = "rawValue"
        case isRecommended = "isRecommended"
    }

    public init(
        index: Int,
        id: String? = nil,
        label: String,
        description: String = "",
        rawValue: String? = nil,
        isRecommended: Bool = false
    ) {
        self.index = index
        self.id = id ?? String(index)
        self.label = label
        self.description = description
        self.rawValue = rawValue ?? label
        self.isRecommended = isRecommended
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedIndex = try c.decodeIfPresent(Int.self, forKey: .index) ?? 1
        let decodedLabel = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.index = decodedIndex
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? String(decodedIndex)
        self.label = decodedLabel
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.rawValue = try c.decodeIfPresent(String.self, forKey: .rawValue) ?? decodedLabel
        self.isRecommended = try c.decodeIfPresent(Bool.self, forKey: .isRecommended) ?? false
    }
}

/// Single question entry inside an Antigravity `ask_question` questionnaire (`PendingQuestionPayload.questions[]`).
public struct PendingQuestionItem: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { index }

    public let index: Int
    public let question: String
    public let isMultiSelect: Bool
    public let allowFreeText: Bool
    public let recommendedOption: Int?
    public let options: [PendingQuestionOption]

    public enum CodingKeys: String, CodingKey {
        case index = "index"
        case question = "question"
        case isMultiSelect = "isMultiSelect"
        case allowFreeText = "allowFreeText"
        case recommendedOption = "recommendedOption"
        case options = "options"
    }

    public init(
        index: Int = 0,
        question: String,
        isMultiSelect: Bool = false,
        allowFreeText: Bool = true,
        recommendedOption: Int? = nil,
        options: [PendingQuestionOption] = []
    ) {
        self.index = index
        self.question = question
        self.isMultiSelect = isMultiSelect
        self.allowFreeText = allowFreeText
        self.recommendedOption = recommendedOption
        self.options = options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        self.question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        self.isMultiSelect = try c.decodeIfPresent(Bool.self, forKey: .isMultiSelect) ?? false
        self.allowFreeText = try c.decodeIfPresent(Bool.self, forKey: .allowFreeText) ?? true
        self.recommendedOption = try c.decodeIfPresent(Int.self, forKey: .recommendedOption)
        self.options = try c.decodeIfPresent([PendingQuestionOption].self, forKey: .options) ?? []
    }
}

/// Active pending `ask_question` interaction surfaced on `session.stream` (`mode == "snapshot"`).
public struct PendingQuestionPayload: Codable, Sendable, Equatable, Identifiable {
    public var id: String { questionId }

    public let questionId: String
    public let sessionId: String
    public let source: String
    public let trajectoryId: String
    public let stepIndex: Int
    public let toolCallId: String
    public let allowFreeText: Bool
    public let ts: Int64
    public let questions: [PendingQuestionItem]

    public enum CodingKeys: String, CodingKey {
        case questionId = "questionId"
        case sessionId = "sessionId"
        case source = "source"
        case trajectoryId = "trajectoryId"
        case stepIndex = "stepIndex"
        case toolCallId = "toolCallId"
        case allowFreeText = "allowFreeText"
        case ts = "ts"
        case questions = "questions"
    }

    public init(
        questionId: String,
        sessionId: String,
        source: String = "antigravity",
        trajectoryId: String = "",
        stepIndex: Int = 0,
        toolCallId: String = "",
        allowFreeText: Bool = true,
        ts: Int64 = 0,
        questions: [PendingQuestionItem] = []
    ) {
        self.questionId = questionId
        self.sessionId = sessionId
        self.source = source
        self.trajectoryId = trajectoryId
        self.stepIndex = stepIndex
        self.toolCallId = toolCallId
        self.allowFreeText = allowFreeText
        self.ts = ts
        self.questions = questions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.questionId = try c.decodeIfPresent(String.self, forKey: .questionId) ?? ""
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        let rawSource = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "antigravity" : rawSource
        self.trajectoryId = try c.decodeIfPresent(String.self, forKey: .trajectoryId) ?? ""
        self.stepIndex = try c.decodeIfPresent(Int.self, forKey: .stepIndex) ?? 0
        self.toolCallId = try c.decodeIfPresent(String.self, forKey: .toolCallId) ?? ""
        self.allowFreeText = try c.decodeIfPresent(Bool.self, forKey: .allowFreeText) ?? true
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
        self.questions = try c.decodeIfPresent([PendingQuestionItem].self, forKey: .questions) ?? []
    }
}

/// `#19 session.stream` (Bridge -> Phone: `mode == "snapshot"` | `mode == "live_tail"` | error fallback).
public struct SessionStreamPayload: Codable, Sendable, Equatable {
    public let ok: Bool?
    public let mode: String
    // Snapshot fields
    public let session: SessionSummary?
    public let availableModels: [ModelOption]?
    public let messages: [ChatMessage]?
    public let subagents: [Subagent]?
    public let artifacts: [ArtifactItem]?
    public let pendingQuestion: PendingQuestionPayload?
    public let ts: Int64?
    public let error: String?
    // Live-tail fields
    public let sessionId: String?
    public let source: String?
    public let liveMessage: ChatMessage?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case mode = "mode"
        case session = "session"
        case availableModels = "availableModels"
        case messages = "messages"
        case subagents = "subagents"
        case artifacts = "artifacts"
        case pendingQuestion = "pendingQuestion"
        case ts = "ts"
        case error = "error"
        case sessionId = "sessionId"
        case source = "source"
        case liveMessage = "liveMessage"
    }

    public init(
        ok: Bool? = nil,
        mode: String = "snapshot",
        session: SessionSummary? = nil,
        availableModels: [ModelOption]? = nil,
        messages: [ChatMessage]? = nil,
        subagents: [Subagent]? = nil,
        artifacts: [ArtifactItem]? = nil,
        ts: Int64? = nil,
        error: String? = nil,
        sessionId: String? = nil,
        source: String? = nil,
        liveMessage: ChatMessage? = nil,
        pendingQuestion: PendingQuestionPayload? = nil
    ) {
        self.ok = ok
        self.mode = mode
        self.session = session
        self.availableModels = availableModels
        self.messages = messages
        self.subagents = subagents
        self.artifacts = artifacts
        self.pendingQuestion = pendingQuestion
        self.ts = ts
        self.error = error
        self.sessionId = sessionId
        self.source = source
        self.liveMessage = liveMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
        self.mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "snapshot"
        self.session = try c.decodeIfPresent(SessionSummary.self, forKey: .session)
        self.availableModels = try c.decodeIfPresent([ModelOption].self, forKey: .availableModels)
        self.messages = try c.decodeIfPresent([ChatMessage].self, forKey: .messages)
        self.subagents = try c.decodeIfPresent([Subagent].self, forKey: .subagents)
        self.artifacts = try c.decodeIfPresent([ArtifactItem].self, forKey: .artifacts)
        self.pendingQuestion = try c.decodeIfPresent(PendingQuestionPayload.self, forKey: .pendingQuestion)
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.liveMessage = try c.decodeIfPresent(ChatMessage.self, forKey: .liveMessage)
    }

    public var isLiveTail: Bool {
        mode == "live_tail"
    }
}

/// `#21 model.list.get` (Phone -> Bridge).
public struct ModelListGetPayload: Codable, Sendable, Equatable {
    public let force: Bool

    public enum CodingKeys: String, CodingKey {
        case force = "force"
    }

    public init(force: Bool = false) {
        self.force = force
    }
}

/// `#22 model.list` (Bridge -> Phone).
public struct ModelListPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let antigravityModels: [ModelOption]
    public let codexModels: [ModelOption]
    public let dshModels: [ModelOption]
    public let defaultAntigravityModelId: String

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case antigravityModels = "antigravityModels"
        case codexModels = "codexModels"
        case dshModels = "dshModels"
        case defaultAntigravityModelId = "defaultAntigravityModelId"
    }

    public init(
        ok: Bool = true,
        antigravityModels: [ModelOption] = [],
        codexModels: [ModelOption] = [],
        dshModels: [ModelOption] = [],
        defaultAntigravityModelId: String = ""
    ) {
        self.ok = ok
        self.antigravityModels = antigravityModels
        self.codexModels = codexModels
        self.dshModels = dshModels
        self.defaultAntigravityModelId = defaultAntigravityModelId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        self.antigravityModels = try c.decodeIfPresent([ModelOption].self, forKey: .antigravityModels) ?? []
        self.codexModels = try c.decodeIfPresent([ModelOption].self, forKey: .codexModels) ?? []
        self.dshModels = try c.decodeIfPresent([ModelOption].self, forKey: .dshModels) ?? []
        self.defaultAntigravityModelId = try c.decodeIfPresent(String.self, forKey: .defaultAntigravityModelId) ?? ""
    }
}

/// `#23 session.model.set` (Phone -> Bridge).
public struct SessionModelSetPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String
    public let modelId: String
    public let modelLabel: String

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
        case modelId = "modelId"
        case modelLabel = "modelLabel"
    }

    public init(sessionId: String, source: String, modelId: String, modelLabel: String) {
        self.sessionId = sessionId
        self.source = source
        self.modelId = modelId
        self.modelLabel = modelLabel
    }
}

/// `#24 session.model.ack` (Bridge -> Phone).
public struct SessionModelAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let sessionId: String
    public let source: String
    public let currentModelId: String?
    public let currentModelLabel: String?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case sessionId = "sessionId"
        case source = "source"
        case currentModelId = "currentModelId"
        case currentModelLabel = "currentModelLabel"
        case error = "error"
    }

    public init(
        ok: Bool,
        sessionId: String,
        source: String = "",
        currentModelId: String? = nil,
        currentModelLabel: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.sessionId = sessionId
        self.source = source
        self.currentModelId = currentModelId
        self.currentModelLabel = currentModelLabel
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.currentModelId = try c.decodeIfPresent(String.self, forKey: .currentModelId)
        self.currentModelLabel = try c.decodeIfPresent(String.self, forKey: .currentModelLabel)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// `#25 chat.send` (Phone -> Bridge).
public struct ChatSendPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String
    public let text: String
    public let modelId: String?

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
        case text = "text"
        case modelId = "modelId"
    }

    public init(sessionId: String, source: String, text: String, modelId: String? = nil) {
        self.sessionId = sessionId
        self.source = source
        self.text = text
        self.modelId = modelId
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(source, forKey: .source)
        try c.encode(text, forKey: .text)
        if let modelId, !modelId.isEmpty {
            try c.encode(modelId, forKey: .modelId)
        }
    }
}

/// `#26 quick.command` (Phone -> Bridge; `text` and `modelId` optional per Alignment Spec v1.1 Section 3.4 #3).
public struct QuickCommandPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String
    public let commandKey: QuickCommandKey
    public let text: String?
    public let modelId: String?

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
        case commandKey = "commandKey"
        case text = "text"
        case modelId = "modelId"
    }

    public init(
        sessionId: String,
        source: String,
        commandKey: QuickCommandKey,
        text: String? = nil,
        modelId: String? = nil
    ) {
        self.sessionId = sessionId
        self.source = source
        self.commandKey = commandKey
        self.text = text
        self.modelId = modelId
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(source, forKey: .source)
        try c.encode(commandKey, forKey: .commandKey)
        if let text, !text.isEmpty {
            try c.encode(text, forKey: .text)
        }
        if let modelId, !modelId.isEmpty {
            try c.encode(modelId, forKey: .modelId)
        }
    }
}

/// `#27 chat.ack` (Bridge -> Phone; `source` optional on validation error, rolls back optimistic bubble when `!ok`).
public struct ChatAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let sessionId: String
    public let effectiveSessionId: String?
    public let forked: Bool?
    public let message: String?
    public let source: String?
    public let sentText: String?
    public let appliedModelId: String?
    public let code: String?
    public let error: String?
    public let rawError: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case sessionId = "sessionId"
        case effectiveSessionId = "effectiveSessionId"
        case forked = "forked"
        case message = "message"
        case source = "source"
        case sentText = "sentText"
        case appliedModelId = "appliedModelId"
        case code = "code"
        case error = "error"
        case rawError = "rawError"
    }

    public init(
        ok: Bool,
        sessionId: String,
        effectiveSessionId: String? = nil,
        forked: Bool? = nil,
        message: String? = nil,
        source: String? = nil,
        sentText: String? = nil,
        appliedModelId: String? = nil,
        code: String? = nil,
        error: String? = nil,
        rawError: String? = nil
    ) {
        self.ok = ok
        self.sessionId = sessionId
        self.effectiveSessionId = effectiveSessionId
        self.forked = forked
        self.message = message
        self.source = source
        self.sentText = sentText
        self.appliedModelId = appliedModelId
        self.code = code
        self.error = error
        self.rawError = rawError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.effectiveSessionId = try c.decodeIfPresent(String.self, forKey: .effectiveSessionId)
        self.forked = try c.decodeIfPresent(Bool.self, forKey: .forked)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.sentText = try c.decodeIfPresent(String.self, forKey: .sentText)
        self.appliedModelId = try c.decodeIfPresent(String.self, forKey: .appliedModelId)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.rawError = try c.decodeIfPresent(String.self, forKey: .rawError)
    }

    public var shouldRollbackOptimisticBubble: Bool {
        !ok
    }
}

/// `#28a project.create` (Phone -> Bridge).
public struct ProjectCreatePayload: Codable, Sendable, Equatable {
    public let projectName: String
    public let source: String
    public let modelId: String?
    public let modelLabel: String?
    public let initialPrompt: String?
    public let customRootDir: String?

    public enum CodingKeys: String, CodingKey {
        case projectName = "projectName"
        case source = "source"
        case modelId = "modelId"
        case modelLabel = "modelLabel"
        case initialPrompt = "initialPrompt"
        case customRootDir = "customRootDir"
    }

    public init(
        projectName: String,
        source: String,
        modelId: String? = nil,
        modelLabel: String? = nil,
        initialPrompt: String? = nil,
        customRootDir: String? = nil
    ) {
        self.projectName = projectName
        self.source = source
        self.modelId = modelId
        self.modelLabel = modelLabel
        self.initialPrompt = initialPrompt
        self.customRootDir = customRootDir
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(source, forKey: .source)
        if let modelId, !modelId.isEmpty { try c.encode(modelId, forKey: .modelId) }
        if let modelLabel, !modelLabel.isEmpty { try c.encode(modelLabel, forKey: .modelLabel) }
        if let initialPrompt, !initialPrompt.isEmpty { try c.encode(initialPrompt, forKey: .initialPrompt) }
        if let customRootDir, !customRootDir.isEmpty { try c.encode(customRootDir, forKey: .customRootDir) }
    }
}

/// `#28b project.create.ack` (Bridge -> Phone).
public struct ProjectCreateAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let session: SessionSummary?
    public let workspacePath: String?
    public let projectName: String?
    public let source: String?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case session = "session"
        case workspacePath = "workspacePath"
        case projectName = "projectName"
        case source = "source"
        case error = "error"
    }

    public init(
        ok: Bool,
        session: SessionSummary? = nil,
        workspacePath: String? = nil,
        projectName: String? = nil,
        source: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.session = session
        self.workspacePath = workspacePath
        self.projectName = projectName
        self.source = source
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.session = try c.decodeIfPresent(SessionSummary.self, forKey: .session)
        self.workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        self.projectName = try c.decodeIfPresent(String.self, forKey: .projectName)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - Dynamic Symbol Autocomplete Manifest (#28c–#28d)

/// `#28c symbol.manifest.get` (Phone -> Bridge; exact Android `MonitorRepository.kt:454-465` wire keys).
public struct SymbolManifestGetPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String
    public let workspacePath: String?

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
        case workspacePath = "workspacePath"
    }

    public init(
        sessionId: String = "",
        source: String = "antigravity",
        workspacePath: String? = nil
    ) {
        self.sessionId = sessionId
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = trimmedSource.isEmpty ? "antigravity" : trimmedSource
        if let workspacePath {
            let trimmedWs = workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
            self.workspacePath = trimmedWs.isEmpty ? nil : trimmedWs
        } else {
            self.workspacePath = nil
        }
    }

    public init(
        sessionId: String,
        source: EngineSource,
        workspacePath: String? = nil
    ) {
        self.init(sessionId: sessionId, source: source.rawValue, workspacePath: workspacePath)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        let rawSource = (try c.decodeIfPresent(String.self, forKey: .source) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = rawSource.isEmpty ? "antigravity" : rawSource
        if let rawWs = try c.decodeIfPresent(String.self, forKey: .workspacePath) {
            let trimmedWs = rawWs.trimmingCharacters(in: .whitespacesAndNewlines)
            self.workspacePath = trimmedWs.isEmpty ? nil : trimmedWs
        } else {
            self.workspacePath = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(source, forKey: .source)
        if let workspacePath, !workspacePath.isEmpty {
            try c.encode(workspacePath, forKey: .workspacePath)
        }
    }
}

/// Wire candidate entry for `/` commands and `$` skills in `symbol.manifest.data`
/// (`bridge/src/symbol-manifest.mjs` & `Models.kt:SymbolCandidateItemUi`).
public struct SymbolCandidateEntry: Codable, Sendable, Equatable, Hashable {
    public let name: String
    public let description: String

    public enum CodingKeys: String, CodingKey {
        case name = "name"
        case description = "description"
    }

    public init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    }
}

/// Semantic aliases matching `/` command and `$` skill entries on wire.
public typealias SymbolCommandEntry = SymbolCandidateEntry
public typealias SymbolSkillEntry = SymbolCandidateEntry

/// `#28d symbol.manifest.data` (Bridge -> Phone; `bridge/src/symbol-manifest.mjs:485-494` & `MonitorRepository.kt:925-961`).
public struct SymbolManifestDataPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let sessionId: String
    public let source: String
    public let workspacePath: String
    public let fetchedAt: Int64
    public let commands: [SymbolCandidateEntry]
    public let skills: [SymbolCandidateEntry]
    public let files: [String]
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case sessionId = "sessionId"
        case source = "source"
        case workspacePath = "workspacePath"
        case fetchedAt = "fetchedAt"
        case commands = "commands"
        case skills = "skills"
        case files = "files"
        case error = "error"
    }

    public init(
        ok: Bool = true,
        sessionId: String = "",
        source: String = "antigravity",
        workspacePath: String = "",
        fetchedAt: Int64 = 0,
        commands: [SymbolCandidateEntry] = [],
        skills: [SymbolCandidateEntry] = [],
        files: [String] = [],
        error: String? = nil
    ) {
        self.ok = ok
        self.sessionId = sessionId
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = trimmedSource.isEmpty ? "antigravity" : trimmedSource
        self.workspacePath = workspacePath
        self.fetchedAt = fetchedAt
        self.commands = commands
        self.skills = skills
        self.files = files
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        let rawSource = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "antigravity"
            : rawSource
        self.workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath) ?? ""
        self.fetchedAt = try c.decodeIfPresent(Int64.self, forKey: .fetchedAt) ?? 0
        self.commands = try c.decodeIfPresent([SymbolCandidateEntry].self, forKey: .commands) ?? []
        self.skills = try c.decodeIfPresent([SymbolCandidateEntry].self, forKey: .skills) ?? []
        self.files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    public var engineSource: EngineSource {
        EngineSource.fromWire(source)
    }
}

// MARK: - Antigravity Interactive Question Answer & Ack (#28e–#28f)

/// Per-question answer entry for multi-question `session.question.answer` (`answers[]`).
public struct SessionQuestionAnswerItem: Codable, Sendable, Equatable {
    public let questionIndex: Int
    public let optionIndex: Int?
    public let optionIndices: [Int]?
    public let selectedOptionIds: [String]?
    public let text: String?
    public let skipped: Bool?

    public enum CodingKeys: String, CodingKey {
        case questionIndex = "questionIndex"
        case optionIndex = "optionIndex"
        case optionIndices = "optionIndices"
        case selectedOptionIds = "selectedOptionIds"
        case text = "text"
        case skipped = "skipped"
    }

    public init(
        questionIndex: Int = 0,
        optionIndex: Int? = nil,
        optionIndices: [Int]? = nil,
        selectedOptionIds: [String]? = nil,
        text: String? = nil,
        skipped: Bool? = nil
    ) {
        self.questionIndex = questionIndex
        self.optionIndex = optionIndex
        self.optionIndices = optionIndices
        self.selectedOptionIds = selectedOptionIds
        self.text = text
        self.skipped = skipped
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.questionIndex = try c.decodeIfPresent(Int.self, forKey: .questionIndex) ?? 0
        self.optionIndex = try c.decodeIfPresent(Int.self, forKey: .optionIndex)
        self.optionIndices = try c.decodeIfPresent([Int].self, forKey: .optionIndices)
        self.selectedOptionIds = try c.decodeIfPresent([String].self, forKey: .selectedOptionIds)
        self.text = try c.decodeIfPresent(String.self, forKey: .text)
        self.skipped = try c.decodeIfPresent(Bool.self, forKey: .skipped)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(questionIndex, forKey: .questionIndex)
        if let optionIndex {
            try c.encode(optionIndex, forKey: .optionIndex)
        }
        if let optionIndices {
            try c.encode(optionIndices, forKey: .optionIndices)
        }
        if let selectedOptionIds {
            try c.encode(selectedOptionIds, forKey: .selectedOptionIds)
        }
        if let text, !text.isEmpty {
            try c.encode(text, forKey: .text)
        }
        if let skipped {
            try c.encode(skipped, forKey: .skipped)
        }
    }
}

/// `#28e session.question.answer` (Phone -> Bridge; `bridge/src/index.mjs:1087-1258`).
public struct SessionQuestionAnswerPayload: Codable, Sendable, Equatable {
    public let sessionId: String
    public let source: String
    public let questionId: String
    public let questionIndex: Int?
    public let optionIndex: Int?
    public let optionIndices: [Int]?
    public let selectedOptionIds: [String]?
    public let text: String?
    public let answers: [SessionQuestionAnswerItem]?

    public enum CodingKeys: String, CodingKey {
        case sessionId = "sessionId"
        case source = "source"
        case questionId = "questionId"
        case questionIndex = "questionIndex"
        case optionIndex = "optionIndex"
        case optionIndices = "optionIndices"
        case selectedOptionIds = "selectedOptionIds"
        case text = "text"
        case answers = "answers"
    }

    public init(
        sessionId: String,
        source: String = "antigravity",
        questionId: String,
        questionIndex: Int? = nil,
        optionIndex: Int? = nil,
        optionIndices: [Int]? = nil,
        selectedOptionIds: [String]? = nil,
        text: String? = nil,
        answers: [SessionQuestionAnswerItem]? = nil
    ) {
        self.sessionId = sessionId
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = trimmedSource.isEmpty ? "antigravity" : trimmedSource
        self.questionId = questionId
        self.questionIndex = questionIndex
        self.optionIndex = optionIndex
        self.optionIndices = optionIndices
        self.selectedOptionIds = selectedOptionIds
        self.text = text
        self.answers = answers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        let rawSource = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "antigravity"
            : rawSource
        self.questionId = try c.decodeIfPresent(String.self, forKey: .questionId) ?? ""
        self.questionIndex = try c.decodeIfPresent(Int.self, forKey: .questionIndex)
        self.optionIndex = try c.decodeIfPresent(Int.self, forKey: .optionIndex)
        self.optionIndices = try c.decodeIfPresent([Int].self, forKey: .optionIndices)
        self.selectedOptionIds = try c.decodeIfPresent([String].self, forKey: .selectedOptionIds)
        self.text = try c.decodeIfPresent(String.self, forKey: .text)
        self.answers = try c.decodeIfPresent([SessionQuestionAnswerItem].self, forKey: .answers)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(source, forKey: .source)
        try c.encode(questionId, forKey: .questionId)
        if let questionIndex {
            try c.encode(questionIndex, forKey: .questionIndex)
        }
        if let optionIndex {
            try c.encode(optionIndex, forKey: .optionIndex)
        }
        if let optionIndices {
            try c.encode(optionIndices, forKey: .optionIndices)
        }
        if let selectedOptionIds {
            try c.encode(selectedOptionIds, forKey: .selectedOptionIds)
        }
        if let text, !text.isEmpty {
            try c.encode(text, forKey: .text)
        }
        if let answers {
            try c.encode(answers, forKey: .answers)
        }
    }
}

/// `#28f session.question.ack` (Bridge -> Phone; multi-phone idempotency & answer result ack).
public struct SessionQuestionAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let sessionId: String
    public let source: String?
    public let questionId: String?
    public let code: String?
    public let error: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case sessionId = "sessionId"
        case source = "source"
        case questionId = "questionId"
        case code = "code"
        case error = "error"
    }

    public init(
        ok: Bool,
        sessionId: String,
        source: String? = nil,
        questionId: String? = nil,
        code: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.sessionId = sessionId
        self.source = source
        self.questionId = questionId
        self.code = code
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.questionId = try c.decodeIfPresent(String.self, forKey: .questionId)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    public var isAlreadyAnswered: Bool {
        !ok && code == "already_answered"
    }
}
