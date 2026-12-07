package com.clawbridge.mobile.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import androidx.test.core.app.ApplicationProvider
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.ArtifactItemUi
import com.clawbridge.mobile.data.ChatMessageUi
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.ModelOptionUi
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionMetricsState
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.data.SettingsStore
import com.clawbridge.mobile.data.SubagentUi
import com.clawbridge.mobile.data.SymbolManifestState
import com.clawbridge.mobile.data.UploadStatusState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.io.FileOutputStream

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class ChatJumpToCurrentAuditTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private val screenshotDir: File by lazy {
        val overridePath = System.getProperty("clawbridge.screenshot.dir")?.takeIf { it.isNotBlank() }
        val defaultPath = "build/ui_screenshots_jump"
        File(overridePath ?: defaultPath).apply { mkdirs() }
    }

    private fun saveScreenshot(fileName: String) {
        composeRule.waitForIdle()
        var bitmap: Bitmap? = null
        composeRule.runOnUiThread {
            val decorView: View = composeRule.activity.window.decorView
            val width = decorView.width.coerceAtLeast(1)
            val height = decorView.height.coerceAtLeast(1)
            val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            decorView.draw(Canvas(bmp))
            bitmap = bmp
        }
        val outFile = File(screenshotDir, fileName)
        FileOutputStream(outFile).use { out ->
            bitmap!!.compress(Bitmap.CompressFormat.PNG, 100, out)
        }
        assertTrue("Screenshot $fileName failed to save", outFile.exists() && outFile.length() > 1024L)
    }

    private fun buildGiantProjectDescription(lineCount: Int = 220): String = buildString {
        appendLine("【项目总体需求规格说明书 · 共 ${lineCount} 行】")
        for (line in 2 until lineCount) {
            val moduleName = when (line % 5) {
                0 -> "多端 WebSocket TLS 中继网关与心跳保活模块"
                1 -> "桌面端 Antigravity / Codex / DSH 三源状态同步协议"
                2 -> "移动端 360dp 响应式安全排版与触控热区规范"
                3 -> "超长项目描述场景下一键回到当前对话锚点机制"
                else -> "离线草稿持久化、PIN 鉴权门禁与远程文件双向传输"
            }
            appendLine("[规格第%03d行] 模块细则：$moduleName —— 严禁任何静默降级或视野截断。".format(line))
        }
        append("[规格第%03d行] === 项目需求规格说明书最底部终点行 ===".format(lineCount))
    }

    private fun buildTallAgentReply(lineCount: Int = 180): String = buildString {
        appendLine("已完成全量架构审查与实现方案落地，核心变更清单如下（共 ${lineCount} 行）：")
        for (line in 2 until lineCount) {
            appendLine("[Agent回复第%03d行] 逐项核验通过：MessageStreamList 末尾锚点对齐、0ms 瞬时直达与子标签联动。".format(line))
        }
        append("[Agent回复第%03d行] === 当前对话最新回复真实底部终点 ===".format(lineCount))
    }

    private fun sampleSession(
        id: String,
        source: String,
        title: String,
        subagentCount: Int = 0,
    ) = SessionSummaryUi(
        id = id,
        source = source,
        title = title,
        project = "mobile-workspace",
        workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
        preview = "验证超长项目描述下一键回到当前对话交互",
        status = "running",
        stepCount = 28,
        subagentCount = subagentCount,
        runningSubagentCount = if (subagentCount > 0) 1 else 0,
        updatedAt = 1_765_000_000_000L,
        currentModelId = "gemini-4-carbon-high",
        currentModelLabel = when (source) {
            "dsh" -> "DeepSeek-V3.2 Official"
            "codex" -> "GPT-5.4 Codex"
            else -> "Gemini 4 Carbon (High)"
        },
    )

    private fun sampleMetrics(sessionId: String, source: String) = SessionMetricsState(
        enabled = true,
        available = true,
        sessionId = sessionId,
        source = source,
        model = "Gemini 4 Carbon",
        state = "idle",
        decodeTps = 68.4,
        ttftMs = 420L,
        outputTokens = 3840L,
        contextPct = 34.5,
        estCostSession = 0.08,
    )

    @Test
    fun test01_singleGiantProjectDescription_dark_showsJumpPillImmediately_andSnapsToTrueBottom() {
        val sessionId = "sess-jump-single-giant-001"
        val now = 1_765_000_000_000L
        val detail = SessionDetailState(
            session = sampleSession(
                id = sessionId,
                source = "antigravity",
                title = "超长单条项目描述直达底部验收",
            ),
            cdpAvailable = true,
            availableModels = listOf(
                ModelOptionUi("gemini-4-carbon-high", "Gemini 4 Carbon (High)", "antigravity", "推荐", "", 92)
            ),
            messages = listOf(
                ChatMessageUi(
                    id = "msg-giant-spec-only",
                    role = "user",
                    text = buildGiantProjectDescription(lineCount = 220),
                    thinkingSummary = "",
                    toolSteps = emptyList(),
                    status = "done",
                    ts = now - 120_000L,
                )
            ),
        )

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = detail,
                    metrics = sampleMetrics(sessionId, "antigravity"),
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(themeConfig = ThemeConfig(isDarkMode = true)),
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
                    isDarkMode = true,
                    initialStartAtTop = true,
                )
            }
        }
        composeRule.waitForIdle()

        // 1. Even with messages.size == 1, a 220-line project spec has canScrollForward == true,
        //    so BOTH btn_jump_current_chat ("一键回到当前对话") and btn_subtab_jump_bottom ("直达底部") MUST display!
        composeRule.onNodeWithTag("btn_jump_current_chat").assertIsDisplayed()
        composeRule.onNodeWithText("一键回到当前对话").assertIsDisplayed()
        composeRule.onNodeWithTag("btn_subtab_jump_bottom").assertIsDisplayed()
        composeRule.onNodeWithText("直达底部").assertIsDisplayed()

        // Confirm bottom anchor is off-screen below (proving we are at top & canScrollForward == true)
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("chat_stream_bottom_anchor").fetchSemanticsNodes().size
        )

        // Verify 360dp unclipped bounds & zero overlap with composer input bar
        val jumpPillBounds = composeRule.onNodeWithTag("btn_jump_current_chat").getUnclippedBoundsInRoot()
        val subtabJumpBounds = composeRule.onNodeWithTag("btn_subtab_jump_bottom").getUnclippedBoundsInRoot()
        val composerBounds = composeRule.onNodeWithTag("chat_composer_input").getUnclippedBoundsInRoot()

        assertTrue("Floating jump pill clipped on left: $jumpPillBounds", jumpPillBounds.left >= 0.dp)
        assertTrue("Floating jump pill clipped on right: $jumpPillBounds", jumpPillBounds.right <= 360.dp)
        assertTrue("Floating jump pill height too small: $jumpPillBounds", jumpPillBounds.height >= 40.dp)
        assertTrue("Floating jump pill width too narrow: $jumpPillBounds", jumpPillBounds.width >= 130.dp)
        assertTrue(
            "Floating jump pill overlaps composer input ($jumpPillBounds vs $composerBounds)",
            jumpPillBounds.bottom <= composerBounds.top
        )
        assertTrue("Sub-tab quick jump clipped on 360dp: $subtabJumpBounds", subtabJumpBounds.right <= 360.dp)

        saveScreenshot("01_jump_btn_giant_project_desc_dark.png")

        // 2. Tap "一键回到当前对话" -> instant snap to TRUE bottom anchor & hide jump buttons
        composeRule.onNodeWithTag("btn_jump_current_chat").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("chat_stream_bottom_anchor").assertIsDisplayed()
        val listBounds = composeRule.onNodeWithTag("chat_message_list").getUnclippedBoundsInRoot()
        val anchorBounds = composeRule.onNodeWithTag("chat_stream_bottom_anchor").getUnclippedBoundsInRoot()
        assertTrue(
            "Bottom anchor must rest right at the bottom of chat_message_list ($anchorBounds vs $listBounds)",
            (listBounds.bottom - anchorBounds.bottom) <= 20.dp
        )

        // With canScrollForward == false at bottom, both jump buttons MUST disappear
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_jump_current_chat").fetchSemanticsNodes().size
        )
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_subtab_jump_bottom").fetchSemanticsNodes().size
        )

        saveScreenshot("02_after_jump_bottom_dark.png")
    }

    @Test
    fun test02_twoMessageGiantDescAndTall180LineReply_light_landsAtTrueBottomOfSecondMessage() {
        val sessionId = "sess-jump-two-tall-light-002"
        val now = 1_765_000_000_000L
        val detail = SessionDetailState(
            session = sampleSession(
                id = sessionId,
                source = "dsh",
                title = "DSH 长项目说明与180行回复验证",
            ),
            cdpAvailable = true,
            messages = listOf(
                ChatMessageUi(
                    id = "msg-spec-1",
                    role = "user",
                    text = buildGiantProjectDescription(lineCount = 220),
                    thinkingSummary = "",
                    toolSteps = emptyList(),
                    status = "done",
                    ts = now - 240_000L,
                ),
                ChatMessageUi(
                    id = "msg-tall-reply-2",
                    role = "agent",
                    text = buildTallAgentReply(lineCount = 180),
                    thinkingSummary = "已完成超长上下文与滚动锚点路径推导",
                    toolSteps = listOf("read_file: SessionDetailScreen.kt", "edit_file: SessionDetailScreen.kt"),
                    status = "done",
                    ts = now - 30_000L,
                ),
            ),
        )

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = false)) {
                SessionDetailScreen(
                    detail = detail,
                    metrics = sampleMetrics(sessionId, "dsh"),
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(themeConfig = ThemeConfig(isDarkMode = false)),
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
                    isDarkMode = false,
                    initialStartAtTop = true,
                )
            }
        }
        composeRule.waitForIdle()

        // 1. Verify both jump controls are displayed & unclipped at top in Light Mode
        composeRule.onNodeWithTag("btn_jump_current_chat").assertIsDisplayed()
        composeRule.onNodeWithTag("btn_subtab_jump_bottom").assertIsDisplayed()
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("chat_stream_bottom_anchor").fetchSemanticsNodes().size
        )

        val jumpBounds = composeRule.onNodeWithTag("btn_jump_current_chat").getUnclippedBoundsInRoot()
        val subtabBounds = composeRule.onNodeWithTag("btn_subtab_jump_bottom").getUnclippedBoundsInRoot()
        val composerBounds = composeRule.onNodeWithTag("chat_composer_input").getUnclippedBoundsInRoot()
        assertTrue("Light mode jump pill clipped: $jumpBounds", jumpBounds.left >= 0.dp && jumpBounds.right <= 360.dp)
        assertTrue("Light mode subtab jump clipped: $subtabBounds", subtabBounds.right <= 360.dp)
        assertTrue("Light mode jump pill overlaps composer: $jumpBounds vs $composerBounds", jumpBounds.bottom <= composerBounds.top)

        saveScreenshot("03_jump_btn_light.png")

        // 2. Click btn_jump_current_chat -> MUST land at the TRUE bottom of the tall 180-line 2nd message
        //    (if it mistakenly scrolled to index = lastIndex offset = 0, chat_stream_bottom_anchor would be
        //     ~3,000dp below the viewport and canScrollForward would remain true!).
        composeRule.onNodeWithTag("btn_jump_current_chat").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("chat_stream_bottom_anchor").assertIsDisplayed()
        val listBounds = composeRule.onNodeWithTag("chat_message_list").getUnclippedBoundsInRoot()
        val anchorBounds = composeRule.onNodeWithTag("chat_stream_bottom_anchor").getUnclippedBoundsInRoot()
        assertTrue(
            "Expected TRUE bottom of 180-line reply, not top of message #2 ($anchorBounds vs $listBounds)",
            (listBounds.bottom - anchorBounds.bottom) <= 20.dp
        )
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_jump_current_chat").fetchSemanticsNodes().size
        )
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_subtab_jump_bottom").fetchSemanticsNodes().size
        )

        saveScreenshot("04_after_jump_bottom_light.png")
    }

    @Test
    fun test03_multiTurn35Messages_subTabSwitchHidesJump_andSubTabQuickJumpLandsAtBottom() {
        val sessionId = "sess-jump-multiturn-35-003"
        val now = 1_765_000_000_000L
        val messages = (1..35).map { turn ->
            val isUser = turn % 2 == 1
            ChatMessageUi(
                id = "msg-turn-$turn",
                role = if (isUser) "user" else "agent",
                text = if (turn == 1) {
                    "【第 1 轮 · 项目背景说明】请协助推进 35 轮多智能体联合调优并在底部展示最新状态。"
                } else if (turn == 35) {
                    "【第 35 轮 · 当前最新对话】全部 35 轮迭代验证通过，已抵达最新对话最底部！"
                } else {
                    "【第 $turn 轮对话】阶段检查点 #$turn：连接稳定，桌面与手机端消息流同步正常。\n补充说明行 A-$turn\n补充说明行 B-$turn"
                },
                thinkingSummary = if (!isUser) "第 $turn 轮推理摘要" else "",
                toolSteps = if (!isUser) listOf("check_step_$turn") else emptyList(),
                status = "done",
                ts = now - (36 - turn) * 30_000L,
            )
        }
        val subagents = listOf(
            SubagentUi("sub-1", "scroll-ux-auditor", "UX Audit", "done", 8, "360dp 触控与防遮挡契约已确认", now - 90_000L),
            SubagentUi("sub-2", "chat-jump-impl", "UI Implementation", "done", 12, "SessionDetailScreen 底部锚点已合入", now - 60_000L),
            SubagentUi("sub-3", "verifier-scroll", "QA Verifier", "running", 4, "正在核验多轮对话直达底部表现", now - 15_000L),
        )
        val artifacts = listOf(
            ArtifactItemUi(
                artifactId = "art-1",
                name = "SessionDetailScreen.kt",
                kind = "diff",
                mimeType = "text/x-kotlin",
                sizeBytes = 18_420L,
                updatedAt = now - 20_000L,
                addLines = 64,
                delLines = 12,
                filePath = "android/app/src/main/java/com/clawbridge/mobile/ui/SessionDetailScreen.kt",
            )
        )

        val detail = SessionDetailState(
            session = sampleSession(
                id = sessionId,
                source = "codex",
                title = "Codex 35轮长对话与子标签切换验收",
                subagentCount = subagents.size,
            ),
            messages = messages,
            subagents = subagents,
            artifacts = artifacts,
        )

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = detail,
                    metrics = sampleMetrics(sessionId, "codex"),
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(themeConfig = ThemeConfig(isDarkMode = true)),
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
                    isDarkMode = true,
                    initialStartAtTop = true,
                )
            }
        }
        composeRule.waitForIdle()

        // 1. On 消息流 (35) at top, both jump buttons are displayed
        composeRule.onNodeWithTag("btn_jump_current_chat").assertIsDisplayed()
        composeRule.onNodeWithTag("btn_subtab_jump_bottom").assertIsDisplayed()
        saveScreenshot("05_multi_turn_subtab_jump_dark.png")

        // 2. Switch to 子代理 (3) sub-tab -> both jump buttons MUST hide immediately
        composeRule.onNodeWithText("子代理 (3)").performClick()
        composeRule.waitForIdle()

        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_jump_current_chat").fetchSemanticsNodes().size
        )
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_subtab_jump_bottom").fetchSemanticsNodes().size
        )
        composeRule.onNodeWithText("scroll-ux-auditor", substring = true).assertIsDisplayed()
        saveScreenshot("06_subagents_tab_hides_jump_dark.png")

        // 3. Switch back to 消息流 (35) -> jump buttons reappear; tap btn_subtab_jump_bottom ("直达底部") -> lands at turn 35 & bottom anchor
        composeRule.onNodeWithText("消息流 (35)").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("btn_jump_current_chat").assertIsDisplayed()
        composeRule.onNodeWithTag("btn_subtab_jump_bottom").assertIsDisplayed()

        composeRule.onNodeWithTag("btn_subtab_jump_bottom").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("chat_stream_bottom_anchor").assertIsDisplayed()
        composeRule.onNodeWithText("【第 35 轮 · 当前最新对话】全部 35 轮迭代验证通过，已抵达最新对话最底部！").assertIsDisplayed()
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_jump_current_chat").fetchSemanticsNodes().size
        )
        assertEquals(
            0,
            composeRule.onAllNodesWithTag("btn_subtab_jump_bottom").fetchSemanticsNodes().size
        )
        saveScreenshot("07_after_subtab_jump_bottom_dark.png")
    }

    @Test
    fun test04_savedScrollAtTopOfGiantProjectDesc_restoresEscapeButton_andPersistsBottomAnchor() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val store = SettingsStore(context)
        val sessionId = "sess-jump-saved-restore-004"
        val msgId = "msg-saved-giant-spec"
        store.saveSessionScrollPosition(
            sessionId = sessionId,
            anchorMessageId = msgId,
            index = 0,
            offset = 80,
        )

        val detail = SessionDetailState(
            session = sampleSession(
                id = sessionId,
                source = "antigravity",
                title = "历史阅读位置恢复与一键直达持久化验证",
            ),
            messages = listOf(
                ChatMessageUi(
                    id = msgId,
                    role = "user",
                    text = buildGiantProjectDescription(lineCount = 220),
                    thinkingSummary = "",
                    toolSteps = emptyList(),
                    status = "done",
                    ts = 1_765_000_000_000L,
                )
            ),
        )

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionDetailScreen(
                    detail = detail,
                    symbolManifest = SymbolManifestState(),
                    appSettings = AppSettings(themeConfig = ThemeConfig(isDarkMode = true)),
                    settingsStore = store,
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
                    isDarkMode = true,
                    initialStartAtTop = false,
                )
            }
        }
        composeRule.waitForIdle()

        // Restored near top of 1-message giant spec -> escape jump button MUST be immediately shown!
        composeRule.onNodeWithTag("btn_jump_current_chat").assertIsDisplayed()

        // Tap jump button -> lands at bottom AND updates saved scroll position to CHAT_STREAM_BOTTOM_ANCHOR_KEY
        composeRule.onNodeWithTag("btn_jump_current_chat").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("chat_stream_bottom_anchor").assertIsDisplayed()
        val persisted = store.getSessionScrollPosition(sessionId)
        assertEquals(CHAT_STREAM_BOTTOM_ANCHOR_KEY, persisted?.anchorMessageId)
        assertEquals(1, persisted?.index)
    }
}
