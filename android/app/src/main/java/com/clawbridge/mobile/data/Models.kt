package com.clawbridge.mobile.data

data class QuotaBucketUi(
    val bucketId: String,
    val window: String,
    val remainingPercent: Int,
    val usedPercent: Int,
    val remainingFraction: Float,
    val resetAt: Long?,
)

data class QuotaGroupCardUi(
    val title: String,
    val description: String,
    val window5h: QuotaBucketUi?,
    val window7d: QuotaBucketUi?,
)

data class CodexOpenAiQuotaUi(
    val available: Boolean = false,
    val planName: String = "ChatGPT Plus",
    val planType: String = "plus",
    val fetchedAt: Long? = null,
    val resetCreditsCount: Int = 0,
    val window5h: QuotaBucketUi? = null,
    val window7d: QuotaBucketUi? = null,
)

data class DshAccountQuotaUi(
    val available: Boolean = false,
    val pausedBySafetyGate: Boolean = false,
    val planName: String = "DeepSeek Harness",
    val accountLabel: String = "",
    val cnyBalance: String? = null,
    val usdBalance: String? = null,
    val bonusBalance: String? = null,
    val fetchedAt: Long? = null,
)

data class QuotaDashboardState(
    val available: Boolean = false,
    val planName: String = "Antigravity",
    val tierCode: String = "",
    val fetchedAt: Long? = null,
    val fromCache: Boolean = false,
    val error: String? = null,
    val gemini: QuotaGroupCardUi? = null,
    val claudeGpt: QuotaGroupCardUi? = null,
    val codexOpenAi: CodexOpenAiQuotaUi? = null,
    val dshQuota: DshAccountQuotaUi? = null,
) {
    fun isStale(nowMs: Long = System.currentTimeMillis()): Boolean {
        val ts = fetchedAt ?: return true
        return (nowMs - ts) > 15 * 60 * 1000L
    }
}

data class ModelOptionUi(
    val modelId: String,
    val label: String,
    val source: String, // "antigravity" | "codex"
    val tag: String = "",
    val description: String = "",
    val remainingPercent: Int? = null,
)

data class SessionSummaryUi(
    val id: String,
    val source: String, // "antigravity" | "codex"
    val title: String,
    val project: String,
    val workspacePath: String,
    val preview: String,
    val status: String, // "running" | "waiting_approval" | "waiting_input" | "done" | "error"
    val stepCount: Int,
    val subagentCount: Int,
    val runningSubagentCount: Int,
    val updatedAt: Long,
    val currentModelId: String = "",
    val currentModelLabel: String = "",
)

data class ChatMessageUi(
    val id: String,
    val role: String, // "user" | "agent"
    val text: String,
    val thinkingSummary: String,
    val toolSteps: List<String>,
    val status: String, // "streaming" | "done" | "error"
    val ts: Long,
    val commands: List<String> = emptyList(),
)

data class SubagentUi(
    val id: String,
    val agentName: String,
    val role: String,
    val status: String,
    val stepCount: Int,
    val preview: String,
    val updatedAt: Long,
)

data class ArtifactItemUi(
    val artifactId: String,
    val name: String,
    val kind: String, // "image" | "markdown" | "diff" | "file"
    val mimeType: String,
    val sizeBytes: Long,
    val updatedAt: Long,
    val addLines: Int = 0,
    val delLines: Int = 0,
    val filePath: String = "",
)

data class QuestionOptionUi(
    val index: Int,
    val id: String = "",
    val label: String,
    val description: String = "",
    val rawValue: String = label,
    val isRecommended: Boolean = false,
)

data class QuestionItemUi(
    val index: Int = 0,
    val question: String,
    val options: List<QuestionOptionUi> = emptyList(),
    val isMultiSelect: Boolean = false,
    val allowFreeText: Boolean = true,
    val recommendedOption: Int? = null,
)

data class PendingQuestionUi(
    val questionId: String,
    val sessionId: String,
    val source: String = "antigravity",
    val stepIndex: Int = 0,
    val allowFreeText: Boolean = true,
    val questions: List<QuestionItemUi> = emptyList(),
    val ts: Long = 0L,
)

data class QuestionAnswerItemUi(
    val questionIndex: Int,
    val optionIndices: List<Int> = emptyList(),
    val freeText: String = "",
    val skipped: Boolean = false,
)

data class SessionDetailState(
    val session: SessionSummaryUi,
    val cdpAvailable: Boolean = false,
    val availableModels: List<ModelOptionUi> = emptyList(),
    val messages: List<ChatMessageUi> = emptyList(),
    val subagents: List<SubagentUi> = emptyList(),
    val artifacts: List<ArtifactItemUi> = emptyList(),
    val pendingQuestion: PendingQuestionUi? = null,
    val loading: Boolean = false,
    val syncing: Boolean = false,
    val fromCache: Boolean = false,
)

data class SessionMetricsState(
    val enabled: Boolean = true,
    val available: Boolean = false,
    val sessionId: String = "",
    val source: String = "",
    val model: String = "",
    val modelId: String = "",
    val state: String = "idle", // "idle" | "generating"
    val dataSource: String = "none",
    val ttftMs: Long? = null,
    val ttftEstimated: Boolean = false,
    val decodeTps: Double? = null,
    val decodeTpsEstimated: Boolean = false,
    val e2eTps: Double? = null,
    val e2eTpsEstimated: Boolean = false,
    val tpsWindowSec: Int = 3,
    val outputTokens: Long = 0L,
    val outputTokensEstimated: Boolean = false,
    val thinkingTokens: Long? = null,
    val responseTokens: Long? = null,
    val contextUsed: Long? = null,
    val contextMax: Long? = null,
    val contextPct: Double? = null,
    val cacheHitPct: Double? = null,
    val estCostReply: Double? = null,
    val estCostSession: Double? = null,
    val costEstimated: Boolean = false,
    val priceDefaulted: Boolean = false,
    val pricingLabel: String = "",
    val pricingUpdatedAt: String = "",
    val replyTurns: Int = 0,
    val sessionTurns: Int = 0,
    val ts: Long = 0L,
) {
    fun hasDisplayableMetrics(): Boolean {
        if (!enabled || !available) return false
        return decodeTps != null ||
            e2eTps != null ||
            ttftMs != null ||
            outputTokens > 0L ||
            contextPct != null ||
            (estCostSession != null && estCostSession > 0.0) ||
            state == "generating"
    }
}

data class ArtifactPreviewState(
    val loading: Boolean = false,
    val artifactId: String = "",
    val name: String = "",
    val kind: String = "",
    val mimeType: String = "",
    val imageBytes: ByteArray? = null,
    val textContent: String? = null,
    val addLines: Int = 0,
    val delLines: Int = 0,
    val canDownload: Boolean = true,
    val error: String? = null,
)

data class DownloadStatusState(
    val active: Boolean = false,
    val fileName: String = "",
    val progress: Float = 0f,
    val savedMessage: String? = null,
    val savedUriString: String? = null,
    val mimeType: String? = null,
    val error: String? = null,
)

data class PendingApprovalUi(
    val approvalId: String,
    val sessionId: String,
    val source: String,
    val project: String,
    val title: String,
    val commandPreview: String,
    val riskLevel: String, // "low" | "high"
    val ts: Long,
)

data class ActionFeedbackState(
    val sending: Boolean = false,
    val banner: String? = null,
    val isError: Boolean = false,
    val seq: Long = 0L,
)

data class WorkspaceConfigState(
    val projectsRootDir: String = "",
    val defaultDesktopDir: String = "",
    val saving: Boolean = false,
    val feedbackMessage: String? = null,
    val isError: Boolean = false,
    val seq: Long = 0L,
)

data class ProjectCreationState(
    val creating: Boolean = false,
    val error: String? = null,
    val lastCreatedSessionId: String? = null,
    val seq: Long = 0L,
)

data class UploadStatusState(
    val active: Boolean = false,
    val fileName: String = "",
    val progress: Float = 0f,
    val message: String? = null,
    val error: String? = null,
)

data class StagedAttachmentUi(
    val uriString: String,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val isImage: Boolean,
)

data class SavedScrollPosition(
    val anchorMessageId: String,
    val index: Int,
    val offset: Int,
)

data class SymbolCandidateItemUi(
    val name: String,
    val description: String = "",
)

data class SymbolManifestState(
    val sessionId: String = "",
    val source: String = "antigravity",
    val workspacePath: String = "",
    val commands: List<SymbolCandidateItemUi> = DEFAULT_FALLBACK_COMMANDS,
    val skills: List<SymbolCandidateItemUi> = emptyList(),
    val files: List<String> = emptyList(),
    val fetchedAt: Long = 0L,
    val fromCache: Boolean = false,
    val isDefaultFallback: Boolean = true,
) {
    companion object {
        val DEFAULT_FALLBACK_COMMANDS: List<SymbolCandidateItemUi> = listOf(
            SymbolCandidateItemUi("swarm", "以多智能体蜂群模式并行拆解推进复杂任务"),
            SymbolCandidateItemUi("goal", "将后续内容设为本次目标，持续执行验收直至达成"),
            SymbolCandidateItemUi("plan", "在动手执行前先制定清晰的分步实施方案"),
            SymbolCandidateItemUi("grill-me", "通过交互式提问对齐设计决策与关键细节"),
            SymbolCandidateItemUi("boost", "启用深度思考、多视角权衡与严密验证模式"),
            SymbolCandidateItemUi("teamwork", "组建多自治智能体团队协作完成大型工程"),
            SymbolCandidateItemUi("learn", "提炼排错或配置经验并持久化为长期技能规则"),
            SymbolCandidateItemUi("compact", "压缩并摘要当前会话上下文以释放窗口空间"),
            SymbolCandidateItemUi("schedule", "设置一次性延时或周期性定时执行的指令"),
            SymbolCandidateItemUi("automation", "交互式创建后台周期性自动化工作流"),
            SymbolCandidateItemUi("browser", "调用内置浏览器访问网页与操作 Web 应用"),
            SymbolCandidateItemUi("plugin", "管理、启用、禁用或创建扩展插件包"),
            SymbolCandidateItemUi("usage", "查看当前模型配额余量与上下文消耗状态"),
            SymbolCandidateItemUi("mcp", "查看与管理 MCP 服务连接及可用工具"),
            SymbolCandidateItemUi("skills", "查看与管理桌面端当前已安装的技能清单"),
        )
    }
}
