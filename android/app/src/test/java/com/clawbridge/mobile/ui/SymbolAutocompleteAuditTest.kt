package com.clawbridge.mobile.ui

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.MonitorRepository
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.data.SymbolCandidateItemUi
import com.clawbridge.mobile.data.SymbolManifestState
import com.clawbridge.mobile.data.SymbolManifestStore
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class SymbolAutocompleteAuditTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private fun sampleSession() = SessionSummaryUi(
        id = "sess-symbol-001",
        source = "antigravity",
        title = "ClawBridge Symbol Autocomplete",
        project = "SampleWorkspace",
        workspacePath = "C:/Workspace/ClawBridge",
        preview = "Verifying / $ @ symbol autocomplete",
        status = "done",
        stepCount = 6,
        subagentCount = 0,
        runningSubagentCount = 0,
        updatedAt = System.currentTimeMillis(),
        currentModelId = "gemini-4-carbon-high",
        currentModelLabel = "Gemini 4 Carbon (High)",
    )

    private fun sampleLiveManifest() = SymbolManifestState(
        sessionId = "sess-symbol-001",
        source = "antigravity",
        workspacePath = "C:/Workspace/ClawBridge",
        commands = SymbolManifestState.DEFAULT_FALLBACK_COMMANDS,
        skills = listOf(
            SymbolCandidateItemUi("ui-ux-pro-max", "UI/UX design intelligence for web, mobile, and desktop."),
            SymbolCandidateItemUi("frontend-design", "Professional Web Aesthetic & Frontend Design Skill."),
        ),
        files = listOf(
            "README.md",
            "bridge/src/index.mjs",
            "bridge/src/symbol-manifest.mjs",
            "android/app/build.gradle.kts",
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
        val sentFrames = mutableListOf<Pair<String, JsonObject>>()
        var allowSend: Boolean = initialOnline

        override fun start() {}
        override fun stop() {}
        override fun reconnectNow() {}
        override fun sendPingNow() {}
        override fun pulseFromDoze() {}
        override fun submitPairingCode(code: String) {}
        override fun unpairAndReset() {}

        override fun sendEnvelope(type: String, payload: JsonObject, reqId: String): Boolean {
            if (!allowSend) return false
            sentFrames += type to payload
            return true
        }
    }

    @Test
    fun selfTest1_slashTrigger_prefixFilter_noMatch_andInsertWithTrailingSpace() {
        val manifest = sampleLiveManifest()
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = SessionDetailState(session = sampleSession()),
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
                    onSendChat = {},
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

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/")
        composeRule.onNodeWithTag("symbol_autocomplete_popup").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_candidate_/swarm").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_candidate_/goal").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("sw")
        composeRule.onNodeWithTag("symbol_candidate_/swarm").assertIsDisplayed()
        assertEquals(0, composeRule.onAllNodesWithTag("symbol_candidate_/goal").fetchSemanticsNodes().size)

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("zzz")
        composeRule.onNodeWithTag("symbol_autocomplete_popup").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_autocomplete_empty").assertIsDisplayed()
        composeRule.onNodeWithText("无匹配").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_composer_input").performTextClearance()
        assertEquals(0, composeRule.onAllNodesWithTag("symbol_autocomplete_popup").fetchSemanticsNodes().size)

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/sw")
        composeRule.onNodeWithTag("symbol_candidate_/swarm").performClick()
        assertEquals(0, composeRule.onAllNodesWithTag("symbol_autocomplete_popup").fetchSemanticsNodes().size)
        composeRule.onNodeWithText("/swarm ").assertIsDisplayed()
    }

    @Test
    fun selfTest2_dollarSkillAndAtFilePopup_andOutsideDismiss() {
        val manifest = sampleLiveManifest()
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = SessionDetailState(session = sampleSession()),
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
                    onSendChat = {},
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

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("$")
        composeRule.onNodeWithTag("symbol_autocomplete_popup").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_candidate_\$ui-ux-pro-max").assertIsDisplayed()
        composeRule.onNodeWithText("UI/UX design intelligence for web, mobile, and desktop.").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_content_area").performClick()
        assertEquals(0, composeRule.onAllNodesWithTag("symbol_autocomplete_popup").fetchSemanticsNodes().size)

        composeRule.onNodeWithTag("chat_composer_input").performTextClearance()
        composeRule.onNodeWithTag("chat_composer_input").performTextInput("@")
        composeRule.onNodeWithTag("symbol_autocomplete_popup").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_candidate_@bridge/src/index.mjs").assertIsDisplayed()

        composeRule.onNodeWithTag("symbol_candidate_@bridge/src/index.mjs").performClick()
        assertEquals(0, composeRule.onAllNodesWithTag("symbol_autocomplete_popup").fetchSemanticsNodes().size)
        composeRule.onNodeWithText("@bridge/src/index.mjs ").assertIsDisplayed()
    }

    @Test
    fun selfTest3_chainedSelection_swarmGoalSkill_andSendPlainText() {
        val manifest = sampleLiveManifest()
        val sentMessages = mutableListOf<String>()

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = false)) {
                SessionDetailScreen(
                    detail = SessionDetailState(session = sampleSession()),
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
                    onSendChat = { sentMessages += it },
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

        composeRule.onNodeWithText("发图片").assertIsDisplayed()
        composeRule.onNodeWithText("传文件").assertIsDisplayed()
        composeRule.onNodeWithText("继续").assertIsDisplayed()
        composeRule.onNodeWithText("按计划开工").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/")
        composeRule.onNodeWithTag("symbol_candidate_/swarm").performClick()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/go")
        composeRule.onNodeWithTag("symbol_candidate_/goal").performClick()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("\$ui-ux")
        composeRule.onNodeWithTag("symbol_candidate_\$ui-ux-pro-max").performClick()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("检查会话标题样式")
        composeRule.onNodeWithTag("chat_composer_send_btn").performClick()
        assertEquals(
            listOf("/swarm /goal \$ui-ux-pro-max 检查会话标题样式"),
            sentMessages
        )
    }

    @Test
    fun selfTest4_offlineCachedManifest_andColdDefaultFallback() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val cleanStore = SymbolManifestStore(context)
        cleanStore.clearAllForTesting()

        val coldFallback = cleanStore.resolve("sess-cold", "antigravity", "")
        assertTrue(coldFallback.isDefaultFallback)
        val coldNames = coldFallback.commands.map { it.name }.toSet()
        listOf("swarm", "goal", "usage", "mcp", "skills", "plugin", "learn").forEach { reqCmd ->
            assertTrue("Missing fallback command /$reqCmd", reqCmd in coldNames)
        }

        val onlineTransport = FakeTransport(initialOnline = true)
        val onlineRepo = MonitorRepository(context, onlineTransport)
        onlineRepo.openSession(sampleSession())
        assertTrue(onlineTransport.sentFrames.any { it.first == "symbol.manifest.get" })

        val manifestPayload = buildJsonObject {
            put("ok", JsonPrimitive(true))
            put("sessionId", JsonPrimitive("sess-symbol-001"))
            put("source", JsonPrimitive("antigravity"))
            put("workspacePath", JsonPrimitive("C:/Workspace/ClawBridge"))
            put("fetchedAt", JsonPrimitive(1796445000000L))
            put(
                "commands",
                buildJsonArray {
                    SymbolManifestState.DEFAULT_FALLBACK_COMMANDS.forEach { c ->
                        add(buildJsonObject {
                            put("name", JsonPrimitive(c.name))
                            put("description", JsonPrimitive(c.description))
                        })
                    }
                    add(buildJsonObject {
                        put("name", JsonPrimitive("custom-bridge-cmd"))
                        put("description", JsonPrimitive("来自桌面桥接缓存的动态命令"))
                    })
                }
            )
            put(
                "skills",
                buildJsonArray {
                    add(buildJsonObject {
                        put("name", JsonPrimitive("cached-desktop-skill"))
                        put("description", JsonPrimitive("断网后依然可用的缓存技能"))
                    })
                }
            )
            put(
                "files",
                buildJsonArray {
                    add(JsonPrimitive("bridge/src/symbol-manifest.mjs"))
                }
            )
        }
        onlineTransport.incoming.tryEmit(
            RelayFrame(
                type = "symbol.manifest.data",
                reqId = "req-1",
                ts = 1796445000000L,
                payload = manifestPayload
            )
        )
        Thread.sleep(80)
        shadowOf(Looper.getMainLooper()).idle()

        val offlineTransport = FakeTransport(initialOnline = false)
        val offlineRepo = MonitorRepository(context, offlineTransport)
        offlineRepo.openSession(sampleSession())
        val cachedManifest = offlineRepo.activeSymbolManifest.value
        assertTrue(cachedManifest.fromCache)
        assertFalse(cachedManifest.isDefaultFallback)

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = SessionDetailState(session = sampleSession()),
                    symbolManifest = cachedManifest,
                    appSettings = AppSettings(),
                    settingsStore = null,
                    desktopOnline = false,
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

        composeRule.onNodeWithTag("chat_composer_send_btn").assertIsNotEnabled()
        composeRule.onNodeWithTag("chat_composer_input").performTextInput("/")
        composeRule.onNodeWithTag("symbol_autocomplete_popup").assertIsDisplayed()
        composeRule.onNodeWithTag("symbol_candidate_/swarm").assertIsDisplayed()

        composeRule.onNodeWithTag("chat_composer_input").performTextInput("cu")
        composeRule.onNodeWithTag("symbol_candidate_/custom-bridge-cmd").assertIsDisplayed()

        assertNull(detectActiveSymbolTrigger("https://antigravity.google/docs", 31))
        assertNull(detectActiveSymbolTrigger("user@example.com", 16))
        assertNotNull(detectActiveSymbolTrigger("请参考 @README.md", 14))
    }
}
