package com.clawbridge.mobile.ui

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.ChatMessageUi
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.MonitorRepository
import com.clawbridge.mobile.data.SessionDetailCache
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.data.SymbolCandidateItemUi
import com.clawbridge.mobile.data.SymbolManifestState
import com.clawbridge.mobile.data.UploadStatusState
import com.clawbridge.mobile.net.ConnectionMode
import com.clawbridge.mobile.net.ConnectionTransport
import com.clawbridge.mobile.net.ConnectionUiState
import com.clawbridge.mobile.net.RelayFrame
import com.clawbridge.mobile.net.SocketStatus
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class SlashCommandBadgesTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private fun sampleSession(id: String = "sess-slash-001") = SessionSummaryUi(
        id = id,
        source = "antigravity",
        title = "ClawBridge 斜杠指令徽章验证",
        project = "mobile-workspace",
        workspacePath = "C:/Users/DevUser/Desktop/mobile-workspace",
        preview = "验证严格前缀解析、输入框胶囊与气泡指令徽章",
        status = "done",
        stepCount = 2,
        subagentCount = 0,
        runningSubagentCount = 0,
        updatedAt = System.currentTimeMillis(),
        currentModelId = "gemini-4-carbon-high",
        currentModelLabel = "Gemini 4 Carbon (High)",
    )

    private fun sampleManifest(sessionId: String = "sess-slash-001") = SymbolManifestState(
        sessionId = sessionId,
        source = "antigravity",
        workspacePath = "C:/Users/DevUser/Desktop/mobile-workspace",
        commands = SymbolManifestState.DEFAULT_FALLBACK_COMMANDS,
        skills = listOf(
            SymbolCandidateItemUi("frontend-design", "Professional Web Aesthetic & Frontend Design Skill."),
            SymbolCandidateItemUi("ui-ux-pro-max", "UI/UX design intelligence for web, mobile, and desktop."),
        ),
        files = listOf(
            "README.md",
            "bridge/src/index.mjs",
        ),
        fetchedAt = System.currentTimeMillis(),
        fromCache = false,
        isDefaultFallback = false,
    )

    private class FakeTransport(initialOnline: Boolean = true) : ConnectionTransport {
        override val uiState = MutableStateFlow(
            ConnectionUiState(
                connectionMode = ConnectionMode.LAN,
                socketStatus = if (initialOnline) SocketStatus.CONNECTED else SocketStatus.DISCONNECTED,
                paired = true,
                desktopOnline = initialOnline,
            )
        )
        val incoming = MutableSharedFlow<RelayFrame>(extraBufferCapacity = 16)
        override val incomingFrames: SharedFlow<RelayFrame> = incoming
        val sentFrames = CopyOnWriteArrayList<Pair<String, JsonObject>>()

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

    @Test
    fun leadingSwarmGoal_rendersComposerChips_andSentBubbleCommandBadges_andPersistsCache() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val transport = FakeTransport(initialOnline = true)
        val repo = MonitorRepository(context, transport)
        val session = sampleSession()
        val manifest = sampleManifest()
        repo.openSession(session)

        composeRule.setContent {
            val detail by repo.activeDetail.collectAsState()
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = detail ?: SessionDetailState(session = session),
                    symbolManifest = manifest,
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
                    onSendChat = { text -> repo.sendChatMessage(session.id, session.source, text) },
                    onSendQuickCommand = { _, _ -> },
                    onInspectUri = { null },
                    onUploadAttachment = { _, _, _ -> },
                    onClearUploadBanner = {},
                    onRespondApproval = { _, _, _ -> },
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

        // 1. Typing leading `/swarm /goal Build feature` renders composer_structured_chips_row
        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/swarm /goal Build feature")
        composeRule.onNodeWithTag("composer_structured_chips_row").assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_/swarm").assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_/goal").assertIsDisplayed()

        // 2. Sending message clears composer chips and renders user_bubble_command_badges
        composeRule.onNodeWithTag("chat_composer_send_btn").performClick()
        composeRule.waitForIdle()

        assertEquals(0, composeRule.onAllNodesWithTag("composer_structured_chips_row").fetchSemanticsNodes().size)
        composeRule.onNodeWithTag("user_bubble_command_badges").assertIsDisplayed()
        composeRule.onNodeWithTag("user_bubble_badge_/swarm").assertIsDisplayed()
        composeRule.onNodeWithTag("user_bubble_badge_/goal").assertIsDisplayed()
        composeRule.onNodeWithText("Build feature").assertIsDisplayed()

        val optimisticMsg = repo.activeDetail.value?.messages?.single()
        assertNotNull(optimisticMsg)
        assertEquals(listOf("/swarm", "/goal"), optimisticMsg!!.commands)

        // 3. Verify SessionDetailCache persists & restores `commands`
        val tmpCacheDir = Files.createTempDirectory("cb-slash-cache").toFile()
        try {
            val writerCache = SessionDetailCache(tmpCacheDir)
            writerCache.put(repo.activeDetail.value!!)
            val readerCache = SessionDetailCache(tmpCacheDir)
            val restored = readerCache.get(session.source, session.id)
            assertNotNull(restored)
            assertEquals(listOf("/swarm", "/goal"), restored!!.messages.single().commands)
        } finally {
            tmpCacheDir.deleteRecursively()
        }
    }

    @Test
    fun midSentenceSwarm_rendersZeroComposerChips_andZeroBubbleBadges() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val transport = FakeTransport(initialOnline = true)
        val repo = MonitorRepository(context, transport)
        val session = sampleSession("sess-slash-mid")
        val manifest = sampleManifest(session.id)
        repo.openSession(session)

        // Pure parser checks on mid-sentence commands & code spans
        val midParsed = parseStructuredMessageTokens("Please explain what /swarm does", manifest = manifest)
        assertTrue(midParsed.tokens.isEmpty())
        assertTrue(midParsed.executableCommands.isEmpty())
        assertTrue(midParsed.bubbleCommandBadges.isEmpty())

        val codeParsed = parseStructuredMessageTokens("`/swarm` and `/goal` are slash commands", manifest = manifest)
        assertTrue(codeParsed.tokens.isEmpty())
        assertTrue(codeParsed.executableCommands.isEmpty())

        composeRule.setContent {
            val detail by repo.activeDetail.collectAsState()
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = false)) {
                SessionDetailScreen(
                    detail = detail ?: SessionDetailState(session = session),
                    symbolManifest = manifest,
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
                    onSendChat = { text -> repo.sendChatMessage(session.id, session.source, text) },
                    onSendQuickCommand = { _, _ -> },
                    onInspectUri = { null },
                    onUploadAttachment = { _, _, _ -> },
                    onClearUploadBanner = {},
                    onRespondApproval = { _, _, _ -> },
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

        // Mid-sentence `/swarm` in composer -> ZERO chips
        composeRule.onNodeWithTag("chat_composer_input").performTextInput("Please explain what /swarm does")
        assertEquals(0, composeRule.onAllNodesWithTag("composer_structured_chips_row").fetchSemanticsNodes().size)

        // After sending -> ZERO command badges in UserMessageBubble
        composeRule.onNodeWithTag("chat_composer_send_btn").performClick()
        composeRule.waitForIdle()

        assertEquals(0, composeRule.onAllNodesWithTag("user_bubble_command_badges").fetchSemanticsNodes().size)
        composeRule.onNodeWithText("Please explain what /swarm does").assertIsDisplayed()
        assertEquals(emptyList<String>(), repo.activeDetail.value?.messages?.single()?.commands)
    }

    @Test
    fun composerChipRemoveButton_removesLeadingTokensCleanly_andMarksUiOnlyCommandsWithWarning() {
        val manifest = sampleManifest()
        val sentPayloads = mutableListOf<String>()

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = SessionDetailState(session = sampleSession("sess-remove-chip")),
                    symbolManifest = manifest,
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
                    onSendChat = { sentPayloads += it },
                    onSendQuickCommand = { _, _ -> },
                    onInspectUri = { null },
                    onUploadAttachment = { _, _, _ -> },
                    onClearUploadBanner = {},
                    onRespondApproval = { _, _, _ -> },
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

        // 1. UI-only `/usage` renders warning chip ("仅桌面端") and is excluded from executableCommands
        val usageParsed = parseStructuredMessageTokens("/usage Check quota", manifest = manifest)
        assertEquals(StructuredTokenKind.UNSUPPORTED_COMMAND, usageParsed.tokens.single().kind)
        assertTrue(usageParsed.executableCommands.isEmpty())

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/usage Check quota")
        composeRule.onNodeWithTag("composer_chip_/usage").assertIsDisplayed()
        composeRule.onNodeWithText("仅桌面端").assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_remove_/usage").performClick()
        composeRule.waitForIdle()
        assertEquals(0, composeRule.onAllNodesWithTag("composer_structured_chips_row").fetchSemanticsNodes().size)
        composeRule.onNodeWithText("Check quota").assertIsDisplayed()

        // 2. Clear and type `/swarm /goal $frontend-design @README.md Build UI`, then tap `×` on `/swarm`
        composeRule.onNodeWithTag("chat_composer_input").performTextClearance()
        composeRule.onNodeWithTag("chat_composer_input")
            .performTextInput("/swarm /goal \$frontend-design @README.md Build UI")
        composeRule.onNodeWithTag("composer_chip_/swarm").assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_/goal").assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_\$frontend-design").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("composer_chip_@README.md").performScrollTo().assertIsDisplayed()

        composeRule.onNodeWithTag("composer_chip_remove_/swarm").performScrollTo().performClick()
        composeRule.waitForIdle()

        assertEquals(0, composeRule.onAllNodesWithTag("composer_chip_/swarm").fetchSemanticsNodes().size)
        composeRule.onNodeWithTag("composer_chip_/goal").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_composer_send_btn").performClick()
        assertEquals(
            listOf("/goal \$frontend-design @README.md Build UI"),
            sentPayloads,
        )
    }

    @Test
    fun optimisticBubbleDedup_matchesDollarSkillAndAtFile_againstServerEchoedSlashSkillAndBracketPath() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val transport = FakeTransport(initialOnline = true)
        val repo = MonitorRepository(context, transport)
        val session = sampleSession("sess-dedup-001")
        repo.openSession(session)

        // Send optimistic `$frontend-design @README.md`
        repo.sendChatMessage(session.id, session.source, "\$frontend-design @README.md")
        val beforeEcho = repo.activeDetail.value!!.messages
        assertEquals(1, beforeEcho.size)
        assertTrue(beforeEcho.single().id.startsWith("local-"))

        // Server echoes Antigravity transcript representation: `/frontend-design @[README.md]`
        val streamSnapshot = buildJsonObject {
            put("mode", JsonPrimitive("snapshot"))
            put(
                "session",
                buildJsonObject {
                    put("id", JsonPrimitive(session.id))
                    put("source", JsonPrimitive(session.source))
                    put("title", JsonPrimitive(session.title))
                    put("project", JsonPrimitive(session.project))
                    put("workspacePath", JsonPrimitive(session.workspacePath))
                    put("status", JsonPrimitive("running"))
                    put("stepCount", JsonPrimitive(3))
                    put("updatedAt", JsonPrimitive(System.currentTimeMillis()))
                }
            )
            put(
                "messages",
                buildJsonArray {
                    add(
                        buildJsonObject {
                            put("id", JsonPrimitive("step-0"))
                            put("role", JsonPrimitive("user"))
                            put("text", JsonPrimitive("/frontend-design @[README.md]"))
                            put("thinkingSummary", JsonPrimitive(""))
                            put("toolSteps", buildJsonArray {})
                            put("status", JsonPrimitive("done"))
                            put("ts", JsonPrimitive(System.currentTimeMillis()))
                            put(
                                "commands",
                                buildJsonArray {
                                    add(JsonPrimitive("/frontend-design"))
                                }
                            )
                        }
                    )
                }
            )
        }
        transport.incoming.tryEmit(
            RelayFrame(
                type = "session.stream",
                reqId = "",
                ts = System.currentTimeMillis(),
                payload = streamSnapshot,
            )
        )
        Thread.sleep(90)
        shadowOf(Looper.getMainLooper()).idle()

        // Optimistic `local-*` bubble MUST be deduplicated cleanly (no duplicate 45s optimistic bubble!)
        val afterEcho = repo.activeDetail.value!!.messages
        assertEquals(
            "Expected optimistic bubble to deduplicate against /frontend-design @[README.md], got: $afterEcho",
            1,
            afterEcho.size,
        )
        val mergedMsg: ChatMessageUi = afterEcho.single()
        assertEquals("step-0", mergedMsg.id)
        assertEquals(listOf("/frontend-design"), mergedMsg.commands)

        // Also verify direct normalizer equivalence for absolute workspace bracketed paths
        assertEquals(
            normalizePromptForOptimisticMatch(
                "\$frontend-design @README.md",
                session.workspacePath,
            ),
            normalizePromptForOptimisticMatch(
                "/frontend-design @[C:\\Users\\DevUser\\Desktop\\mobile-workspace\\README.md]",
                session.workspacePath,
            ),
        )

        // Verify Bridge `chat.ack` `unsupported_slash_command` error rolls back optimistic bubble cleanly
        repo.sendChatMessage(session.id, session.source, "/usage")
        assertEquals(2, repo.activeDetail.value!!.messages.size)
        transport.incoming.tryEmit(
            RelayFrame(
                type = "chat.ack",
                reqId = "req-unsupported",
                ts = System.currentTimeMillis(),
                payload = buildJsonObject {
                    put("ok", JsonPrimitive(false))
                    put("sessionId", JsonPrimitive(session.id))
                    put("source", JsonPrimitive("antigravity"))
                    put("code", JsonPrimitive("unsupported_slash_command"))
                    put(
                        "error",
                        JsonPrimitive("'/usage' 仅限桌面本地界面/CLI 使用，不支持远程下发（配额/技能可在手机端界面直接查看）")
                    )
                },
            )
        )
        Thread.sleep(80)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, repo.activeDetail.value!!.messages.size)
        assertTrue(repo.actionFeedback.value.isError)
        assertTrue(repo.actionFeedback.value.banner.orEmpty().contains("/usage"))
    }
}
