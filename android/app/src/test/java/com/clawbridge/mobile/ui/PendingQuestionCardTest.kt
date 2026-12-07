package com.clawbridge.mobile.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.ChatMessageUi
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.ModelOptionUi
import com.clawbridge.mobile.data.MonitorRepository
import com.clawbridge.mobile.data.PendingQuestionUi
import com.clawbridge.mobile.data.QuestionAnswerItemUi
import com.clawbridge.mobile.data.QuestionItemUi
import com.clawbridge.mobile.data.QuestionOptionUi
import com.clawbridge.mobile.data.SessionDetailCache
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.data.SubagentUi
import com.clawbridge.mobile.data.SymbolManifestState
import com.clawbridge.mobile.data.UploadStatusState
import com.clawbridge.mobile.net.ConnectionTransport
import com.clawbridge.mobile.net.ConnectionUiState
import com.clawbridge.mobile.net.RelayFrame
import com.clawbridge.mobile.net.SocketStatus
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.nio.file.Files

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class PendingQuestionCardTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private fun samplePendingQuestion(
        questionId: String = "traj_6126f2d5-638e-4d9e-a12a-7446ef67a875_step_2",
        sessionId: String = "001dee2b-1aed-46fd-9930-7ee5080140d6",
    ) = PendingQuestionUi(
        questionId = questionId,
        sessionId = sessionId,
        source = "antigravity",
        stepIndex = 2,
        allowFreeText = true,
        ts = 1_765_082_195_198L,
        questions = listOf(
            QuestionItemUi(
                index = 0,
                question = "Which build profile should we use?",
                isMultiSelect = false,
                allowFreeText = true,
                recommendedOption = 1,
                options = listOf(
                    QuestionOptionUi(
                        index = 1,
                        id = "1",
                        label = "Release optimized",
                        description = "Enable LTO and ProGuard shrinking",
                        rawValue = "(Recommended) Release optimized",
                        isRecommended = true,
                    ),
                    QuestionOptionUi(
                        index = 2,
                        id = "2",
                        label = "Debug symbols",
                        description = "Fast incremental build",
                        rawValue = "Debug symbols",
                        isRecommended = false,
                    ),
                ),
            )
        ),
    )

    private fun sampleWaitingDetail(
        pendingQuestion: PendingQuestionUi = samplePendingQuestion(),
    ): SessionDetailState {
        val now = 1_765_082_195_198L
        return SessionDetailState(
            session = SessionSummaryUi(
                id = pendingQuestion.sessionId,
                source = "antigravity",
                title = "构建配置确认会话",
                project = "mobile-workspace",
                workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
                preview = "Which build profile should we use?",
                status = "waiting_input",
                stepCount = 6,
                subagentCount = 1,
                runningSubagentCount = 0,
                updatedAt = now,
                currentModelId = "gemini-4-carbon-high",
                currentModelLabel = "Gemini 4 Carbon (High)",
            ),
            cdpAvailable = true,
            availableModels = listOf(
                ModelOptionUi("gemini-4-carbon-high", "Gemini 4 Carbon (High)", "antigravity")
            ),
            messages = listOf(
                ChatMessageUi(
                    id = "msg-u1",
                    role = "user",
                    text = "帮我打包发布版 APK",
                    thinkingSummary = "",
                    toolSteps = emptyList(),
                    status = "done",
                    ts = now - 8_000L,
                ),
                ChatMessageUi(
                    id = "msg-a1",
                    role = "agent",
                    text = "在执行构建前，请先确认目标构建配置：",
                    thinkingSummary = "",
                    toolSteps = listOf("调用工具: ask_question"),
                    status = "done",
                    ts = now - 2_000L,
                ),
            ),
            subagents = listOf(
                SubagentUi("sub-1", "Builder", "Check Gradle", "done", 2, "就绪", now - 4_000L)
            ),
            pendingQuestion = pendingQuestion,
        )
    }

    @Test
    fun test01_rendersQuestionOptionsRecommendedBadge_andSubmitsTappedOption() {
        val pq = samplePendingQuestion()
        val detail = sampleWaitingDetail(pq)
        var capturedQuestionId: String? = null
        var capturedQuestionIndex = -1
        var capturedOptions: List<Int> = emptyList()
        var capturedFreeText = ""
        var capturedAnswers: List<QuestionAnswerItemUi> = emptyList()

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = detail,
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(),
                    settingsStore = null,
                    desktopOnline = true,
                    sessionApprovals = emptyList(),
                    actionFeedback = ActionFeedbackState(),
                    previewState = null,
                    downloadStatus = DownloadStatusState(),
                    uploadStatus = UploadStatusState(),
                    onBack = {},
                    onRefresh = {},
                    onSelectModel = {},
                    onRefreshModels = {},
                    onSendChat = {},
                    onSendQuickCommand = { _, _ -> },
                    onInspectUri = { null },
                    onUploadAttachment = { _, _, _ -> },
                    onClearUploadBanner = {},
                    onRespondApproval = { _, _, _ -> },
                    onAnswerQuestion = { qId, qIdx, opts, txt, answers ->
                        capturedQuestionId = qId
                        capturedQuestionIndex = qIdx
                        capturedOptions = opts
                        capturedFreeText = txt
                        capturedAnswers = answers
                    },
                    onClearActionFeedback = {},
                    onPreviewArtifact = {},
                    onDismissPreview = {},
                    onDownloadArtifact = { _, _ -> },
                    onDirectFileDownload = { _, _ -> },
                    onClearDownloadBanner = {},
                    onOpenDownloadedUri = { _, _ -> },
                )
            }
        }
        composeRule.waitForIdle()

        // Header "等回答" badge + PendingQuestionCard prompt, numbered options, description & "推荐" badge
        composeRule.onNodeWithTag("detail_header_waiting_input_badge").assertIsDisplayed()
        composeRule.onNodeWithText("等回答").assertIsDisplayed()
        composeRule.onNodeWithTag("pending_question_card").assertIsDisplayed()
        composeRule.onNodeWithText("等待您的回答").assertIsDisplayed()
        composeRule.onNodeWithText("Which build profile should we use?").assertIsDisplayed()
        composeRule.onNodeWithText("Release optimized").assertIsDisplayed()
        composeRule.onNodeWithText("Enable LTO and ProGuard shrinking").assertIsDisplayed()
        composeRule.onNodeWithText("Debug symbols").assertIsDisplayed()
        composeRule.onNodeWithTag("question_option_recommended_0_1", useUnmergedTree = true).assertIsDisplayed()
        composeRule.onNodeWithText("推荐", useUnmergedTree = true).assertIsDisplayed()

        // Initially disabled before selecting an option or typing free text
        composeRule.onNodeWithTag("question_submit_btn").assertIsNotEnabled()

        // Tap Option 1 -> selected -> submit
        composeRule.onNodeWithTag("question_option_0_1").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("question_option_0_1").assertIsSelected()
        composeRule.onNodeWithTag("question_submit_btn").assertIsEnabled().performClick()
        composeRule.waitForIdle()

        assertEquals(pq.questionId, capturedQuestionId)
        assertEquals(0, capturedQuestionIndex)
        assertEquals(listOf(1), capturedOptions)
        assertEquals("", capturedFreeText)
        assertTrue(capturedAnswers.isEmpty())
    }

    @Test
    fun test02_freeTextSubmission_clearsSingleSelectRadio_andSubmitsCustomAnswer() {
        val pq = samplePendingQuestion()
        var capturedOptions: List<Int> = listOf(-1)
        var capturedFreeText = ""

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = false)) {
                PendingQuestionCard(
                    pendingQuestion = pq,
                    desktopOnline = true,
                    sending = false,
                    onSubmitAnswer = { _, _, opts, txt, _ ->
                        capturedOptions = opts
                        capturedFreeText = txt
                    },
                )
            }
        }
        composeRule.waitForIdle()

        // Select Option 2 first, then type custom free text -> radio selection clears automatically
        composeRule.onNodeWithTag("question_option_0_2").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("question_option_0_2").assertIsSelected()

        composeRule.onNodeWithTag("question_free_text_0")
            .performTextInput("Custom profile: RelWithDebInfo + LTO")
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("question_option_0_2").assertIsNotSelected()

        composeRule.onNodeWithTag("question_submit_btn").assertIsEnabled().performClick()
        composeRule.waitForIdle()

        assertTrue(capturedOptions.isEmpty())
        assertEquals("Custom profile: RelWithDebInfo + LTO", capturedFreeText)
    }

    @Test
    fun test03_multiQuestionAndMultiSelect_submitsStructuredAnswersList_andJumpStripNavigatesBack() {
        val multiPq = PendingQuestionUi(
            questionId = "traj_multi_step_6",
            sessionId = "sess-multi-001",
            source = "antigravity",
            stepIndex = 6,
            allowFreeText = true,
            ts = 1_765_082_200_000L,
            questions = listOf(
                QuestionItemUi(
                    index = 0,
                    question = "Select target ABI architectures",
                    isMultiSelect = true,
                    allowFreeText = true,
                    recommendedOption = 1,
                    options = listOf(
                        QuestionOptionUi(1, "1", "arm64-v8a", isRecommended = true),
                        QuestionOptionUi(2, "2", "armeabi-v7a", isRecommended = false),
                        QuestionOptionUi(3, "3", "x86_64", isRecommended = false),
                    ),
                ),
                QuestionItemUi(
                    index = 1,
                    question = "Specify version tag suffix",
                    isMultiSelect = false,
                    allowFreeText = true,
                    options = listOf(
                        QuestionOptionUi(1, "1", "rc1", isRecommended = false),
                    ),
                ),
            ),
        )
        val detail = sampleWaitingDetail(multiPq)
        var submittedAnswers: List<QuestionAnswerItemUi> = emptyList()

        composeRule.setContent {
            ClawBridgeTheme {
                SessionDetailScreen(
                    detail = detail,
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(),
                    settingsStore = null,
                    desktopOnline = true,
                    sessionApprovals = emptyList(),
                    actionFeedback = ActionFeedbackState(),
                    previewState = null,
                    downloadStatus = DownloadStatusState(),
                    uploadStatus = UploadStatusState(),
                    onBack = {},
                    onRefresh = {},
                    onSelectModel = {},
                    onRefreshModels = {},
                    onSendChat = {},
                    onSendQuickCommand = { _, _ -> },
                    onInspectUri = { null },
                    onUploadAttachment = { _, _, _ -> },
                    onClearUploadBanner = {},
                    onRespondApproval = { _, _, _ -> },
                    onAnswerQuestion = { _, _, _, _, answers ->
                        submittedAnswers = answers
                    },
                    onClearActionFeedback = {},
                    onPreviewArtifact = {},
                    onDismissPreview = {},
                    onDownloadArtifact = { _, _ -> },
                    onDirectFileDownload = { _, _ -> },
                    onClearDownloadBanner = {},
                    onOpenDownloadedUri = { _, _ -> },
                )
            }
        }
        composeRule.waitForIdle()

        // Switch to subTab 1 (Subagents) -> compact jump strip appears under approvals; tap it -> returns to subTab 0
        composeRule.onNodeWithText("子代理 (1)").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("pending_question_jump_strip").assertIsDisplayed().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("pending_question_card").assertIsDisplayed()

        // Multi-select options 1 & 3 on Q1 + free text on Q2
        composeRule.onNodeWithTag("question_option_0_1").performClick()
        composeRule.onNodeWithTag("question_option_0_3").performClick()
        composeRule.onNodeWithTag("question_free_text_1").performTextInput("v2.4.0-hotfix")
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("question_submit_btn").assertIsEnabled().performClick()
        composeRule.waitForIdle()

        assertEquals(2, submittedAnswers.size)
        assertEquals(0, submittedAnswers[0].questionIndex)
        assertEquals(listOf(1, 3), submittedAnswers[0].optionIndices)
        assertEquals(1, submittedAnswers[1].questionIndex)
        assertEquals("v2.4.0-hotfix", submittedAnswers[1].freeText)
    }

    @Test
    fun test04_cacheAndMonitorRepositoryWireRoundTrip_andSessionListWaitingBadge() {
        runBlocking {
        // 1. SessionDetailCache round-trip preserves pendingQuestion across memory & disk
        val tmpDir = Files.createTempDirectory("pending_question_cache_test").toFile()
        try {
            val detail = sampleWaitingDetail()
            val writerCache = SessionDetailCache(tmpDir, maxEntries = 5)
            writerCache.put(detail)

            val readerCache = SessionDetailCache(tmpDir, maxEntries = 5)
            val restored = readerCache.get("antigravity", detail.session.id)
            assertNotNull(restored)
            assertNotNull(restored!!.pendingQuestion)
            assertEquals(detail.pendingQuestion!!.questionId, restored.pendingQuestion!!.questionId)
            assertEquals(1, restored.pendingQuestion!!.questions.size)
            assertTrue(restored.pendingQuestion!!.questions[0].options[0].isRecommended)
            assertEquals("Release optimized", restored.pendingQuestion!!.questions[0].options[0].label)
        } finally {
            tmpDir.deleteRecursively()
        }

        // 2. MonitorRepository parses session.stream pendingQuestion, sends session.question.answer, and handles session.question.ack
        val context = ApplicationProvider.getApplicationContext<Context>()
        val fakeTransport = FakeQuestionTransport()
        val repo = MonitorRepository(context, fakeTransport)
        val json = Json { ignoreUnknownKeys = true }

        val sessionId = "001dee2b-1aed-46fd-9930-7ee5080140d6"
        val questionId = "traj_6126f2d5-638e-4d9e-a12a-7446ef67a875_step_2"
        repo.openSessionById(sessionId, "antigravity")

        val streamPayload = json.parseToJsonElement(
            """
            {
              "mode": "snapshot",
              "session": {
                "id": "$sessionId",
                "source": "antigravity",
                "title": "Build Profile Check",
                "project": "mobile-workspace",
                "workspacePath": "c:/work",
                "preview": "Which build profile?",
                "status": "waiting_input",
                "stepCount": 4,
                "subagentCount": 0,
                "runningSubagentCount": 0,
                "updatedAt": 1765082195198
              },
              "messages": [],
              "subagents": [],
              "artifacts": [],
              "pendingQuestion": {
                "questionId": "$questionId",
                "sessionId": "$sessionId",
                "source": "antigravity",
                "trajectoryId": "6126f2d5-638e-4d9e-a12a-7446ef67a875",
                "stepIndex": 2,
                "toolCallId": "call_123",
                "allowFreeText": true,
                "ts": 1765082195198,
                "questions": [
                  {
                    "index": 0,
                    "question": "Which build profile should we use?",
                    "isMultiSelect": false,
                    "allowFreeText": true,
                    "recommendedOption": 1,
                    "options": [
                      {
                        "index": 1,
                        "id": "1",
                        "label": "Release optimized",
                        "description": "",
                        "rawValue": "(Recommended) Release optimized",
                        "isRecommended": true
                      }
                    ]
                  }
                ]
              }
            }
            """.trimIndent()
        ) as JsonObject
        fakeTransport.emitIncoming("session.stream", streamPayload)

        val deadline1 = System.currentTimeMillis() + 2_000L
        while (repo.activeDetail.value?.pendingQuestion == null && System.currentTimeMillis() < deadline1) {
            kotlinx.coroutines.delay(20L)
        }
        assertEquals("waiting_input", repo.activeDetail.value?.session?.status)
        assertEquals(questionId, repo.activeDetail.value?.pendingQuestion?.questionId)

        fakeTransport.sentFrames.clear()
        repo.answerSessionQuestion(
            sessionId = sessionId,
            source = "antigravity",
            questionId = questionId,
            questionIndex = 0,
            optionIndices = listOf(1),
        )
        val answerFrame = fakeTransport.sentFrames.last { it.first == "session.question.answer" }
        assertEquals(sessionId, answerFrame.second["sessionId"]?.jsonPrimitive?.content)
        assertEquals("antigravity", answerFrame.second["source"]?.jsonPrimitive?.content)
        assertEquals(questionId, answerFrame.second["questionId"]?.jsonPrimitive?.content)
        assertEquals(1, answerFrame.second["optionIndex"]?.jsonPrimitive?.intOrNull)
        assertEquals(listOf(1), answerFrame.second["optionIndices"]?.jsonArray?.map { it.jsonPrimitive.intOrNull })

        val ackOkPayload = json.parseToJsonElement(
            """{"ok":true,"sessionId":"$sessionId","source":"antigravity","questionId":"$questionId"}"""
        ) as JsonObject
        fakeTransport.emitIncoming("session.question.ack", ackOkPayload)

        val deadline2 = System.currentTimeMillis() + 2_000L
        while (repo.activeDetail.value?.pendingQuestion != null && System.currentTimeMillis() < deadline2) {
            kotlinx.coroutines.delay(20L)
        }
        assertNull(repo.activeDetail.value?.pendingQuestion)
        assertEquals("running", repo.activeDetail.value?.session?.status)
        assertEquals("已提交回答，任务继续执行", repo.actionFeedback.value.banner)
        assertFalse(repo.actionFeedback.value.isError)

        // Duplicate / already answered error ack
        val ackDupPayload = json.parseToJsonElement(
            """{"ok":false,"sessionId":"$sessionId","source":"antigravity","questionId":"$questionId","code":"already_answered","error":"该问题已被其他设备回答"}"""
        ) as JsonObject
        fakeTransport.emitIncoming("session.question.ack", ackDupPayload)
        val deadline3 = System.currentTimeMillis() + 2_000L
        while (!repo.actionFeedback.value.isError && System.currentTimeMillis() < deadline3) {
            kotlinx.coroutines.delay(20L)
        }
        assertTrue(repo.actionFeedback.value.isError)
        assertEquals("该问题已被其他设备回答", repo.actionFeedback.value.banner)

        // 3. Session list row renders "等回答" badge and matches SessionStatusFilter.WAITING
        val waitingSummary = sampleWaitingDetail().session
        val displayModel = buildSessionDisplayModel(waitingSummary)
        assertTrue(matchesSessionFilters(displayModel, "all", SessionStatusFilter.WAITING, ""))
        assertFalse(matchesSessionFilters(displayModel, "all", SessionStatusFilter.DONE, ""))

        composeRule.setContent {
            ClawBridgeTheme {
                SessionsScreen(
                    connState = ConnectionUiState(
                        socketStatus = SocketStatus.CONNECTED,
                        paired = true,
                        desktopOnline = true,
                    ),
                    sessions = listOf(waitingSummary),
                    pinnedIds = emptySet(),
                    onRefresh = {},
                    onTogglePin = {},
                    onOpenSession = {},
                    initialStatusFilter = SessionStatusFilter.WAITING,
                )
            }
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("session_waiting_input_badge_${waitingSummary.id}", useUnmergedTree = true).assertIsDisplayed()
        composeRule.onNodeWithText("等回答", useUnmergedTree = true).assertIsDisplayed()
        }
    }
}

private class FakeQuestionTransport : ConnectionTransport {
    private val _uiState = MutableStateFlow(
        ConnectionUiState(
            socketStatus = SocketStatus.CONNECTED,
            paired = true,
            desktopOnline = true,
        )
    )
    override val uiState: StateFlow<ConnectionUiState> = _uiState

    private val _incomingFrames = MutableSharedFlow<RelayFrame>(extraBufferCapacity = 32)
    override val incomingFrames: SharedFlow<RelayFrame> = _incomingFrames

    val sentFrames = mutableListOf<Pair<String, JsonObject>>()

    suspend fun emitIncoming(type: String, payload: JsonObject) {
        _incomingFrames.emit(RelayFrame(type = type, reqId = "req-1", ts = System.currentTimeMillis(), payload = payload))
    }

    override fun start() {}
    override fun stop() {}
    override fun reconnectNow() {}
    override fun sendPingNow() {}
    override fun pulseFromDoze() {}
    override fun submitPairingCode(code: String) {}
    override fun unpairAndReset() {}
    override fun sendEnvelope(type: String, payload: JsonObject, reqId: String): Boolean {
        sentFrames += type to payload
        return true
    }
}
