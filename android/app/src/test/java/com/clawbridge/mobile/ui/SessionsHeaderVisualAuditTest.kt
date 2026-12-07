package com.clawbridge.mobile.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color as AndroidColor
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.DpRect
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.ChatMessageUi
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.ModelOptionUi
import com.clawbridge.mobile.data.ProjectCreationState
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.data.UploadStatusState
import com.clawbridge.mobile.data.WorkspaceConfigState
import com.clawbridge.mobile.net.ConnectionUiState
import com.clawbridge.mobile.net.SocketStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.io.FileOutputStream
import kotlin.math.abs

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class SessionsHeaderVisualAuditTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private val outDir: File by lazy {
        val envPath = System.getenv("CLAWBRIDGE_SCREENSHOT_DIR")?.takeIf { it.isNotBlank() }
        val propPath = System.getProperty("clawbridge.screenshot.dir")?.takeIf { it.isNotBlank() }
        val defaultPath = "build/ui_screenshots_header"
        File(envPath ?: propPath ?: defaultPath).apply { mkdirs() }
    }

    private fun connOnline() = ConnectionUiState(
        socketStatus = SocketStatus.CONNECTED,
        relayUrl = "wss://relay.example.com",
        paired = true,
        desktopOnline = true,
        latencyMs = 24L,
        networkTypeLabel = "5G",
    )

    /**
     * Realistic multi-source dataset covering Antigravity (18), Codex (24), and DSH (6) = 48 sessions,
     * with running, waiting_approval, done, and error statuses across Today / Yesterday / Earlier.
     */
    private fun buildTriSourceSessions(now: Long = System.currentTimeMillis()): List<SessionSummaryUi> {
        val hour = 3600_000L
        val day = 24 * hour
        val list = mutableListOf(
            SessionSummaryUi(
                id = "agy-pin-001",
                source = "antigravity",
                title = "Antigravity与Codex项目开发",
                project = "mobile-workspace",
                workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
                preview = "Antigravity与Codex项目开发",
                status = "running",
                stepCount = 48,
                subagentCount = 2,
                runningSubagentCount = 1,
                updatedAt = now - 2 * 60_000L,
                currentModelId = "gemini-4-carbon-medium",
                currentModelLabel = "Gemini 4 Carbon (Medium)",
            ),
            SessionSummaryUi(
                id = "codex-wait-001",
                source = "codex",
                title = "Codex 会话 01a20cb6",
                project = "mobile-workspace",
                workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
                preview = "[gpt-6.2-sol]",
                status = "waiting_approval",
                stepCount = 14,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - 6 * 60_000L,
                currentModelId = "gpt-6.2-sol",
                currentModelLabel = "gpt-6.2-sol",
            ),
            SessionSummaryUi(
                id = "dsh-run-001",
                source = "dsh",
                title = "DeepSeek Harness 多代理重构与协议适配",
                project = "dsh-agent",
                workspacePath = "c:/Users/DevUser/Desktop/dsh-agent",
                preview = "已完成核心协议适配，正在执行回归脚本。",
                status = "running",
                stepCount = 21,
                subagentCount = 2,
                runningSubagentCount = 1,
                updatedAt = now - 4 * 60_000L,
                currentModelId = "deepseek-official/deepseek-v4-pro",
                currentModelLabel = "DeepSeek-V4-Pro",
            ),
            SessionSummaryUi(
                id = "codex-done-002",
                source = "codex",
                title = "# ESP32-C5 双频 WiFi 安全实验项目：完整开发交接提示词",
                project = "ESP32",
                workspacePath = "c:/Users/DevUser/Documents/ESP32",
                preview = "已写好项目交接文档，记录工程入口和实板日志。",
                status = "done",
                stepCount = 31,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - 40 * 60_000L,
                currentModelId = "gpt-6.2-astra",
                currentModelLabel = "gpt-6.2-astra",
            ),
            SessionSummaryUi(
                id = "dsh-wait-002",
                source = "dsh",
                title = "DSH 分布式任务队列内存泄漏排查",
                project = "dsh-agent",
                workspacePath = "c:/Users/DevUser/Desktop/dsh-agent",
                preview = "等待确认：清理僵尸 worker 进程并重启守护进程。",
                status = "waiting_approval",
                stepCount = 11,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - 25 * 60_000L,
                currentModelId = "deepseek-official/deepseek-flash",
                currentModelLabel = "DeepSeek-V4.1-Flash",
            ),
            SessionSummaryUi(
                id = "agy-done-002",
                source = "antigravity",
                title = "ClawBridge 会话页视觉层级重构",
                project = "mobile-workspace",
                workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
                preview = "完成桌面软件卡片与轻量状态标签的层级解耦。",
                status = "done",
                stepCount = 19,
                subagentCount = 1,
                runningSubagentCount = 0,
                updatedAt = now - 2 * hour,
                currentModelId = "claude-5.5-sonnet",
                currentModelLabel = "Claude 5.5 Sonnet",
            ),
        )

        val projects = listOf("mobile-workspace", "ESP32", "dsh-agent", "Relay 运维")
        for (i in 1..16) {
            list += SessionSummaryUi(
                id = "agy-extra-$i",
                source = "antigravity",
                title = "${projects[i % projects.size]} 核心模块排查 #$i",
                project = projects[i % projects.size],
                workspacePath = "c:/work/${projects[i % projects.size]}",
                preview = "已完成日志核对与稳定性验证 #$i",
                status = "done",
                stepCount = 8 + i,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - (i + 1) * day,
                currentModelId = "gemini-4-carbon-medium",
                currentModelLabel = "Gemini 4 Carbon",
            )
        }
        for (i in 1..22) {
            list += SessionSummaryUi(
                id = "codex-extra-$i",
                source = "codex",
                title = "Codex 会话 ${String.format("%08x", 0x01a40000 + i)}",
                project = projects[i % projects.size],
                workspacePath = "c:/work/${projects[i % projects.size]}",
                preview = "已完成第 $i 项 ESP32 固件与自动化单测回归。",
                status = "done",
                stepCount = 10 + i,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - (i + 1) * day - 2 * hour,
                currentModelId = "gpt-6.2-sol",
                currentModelLabel = "gpt-6.2-sol",
            )
        }
        for (i in 1..4) {
            list += SessionSummaryUi(
                id = "dsh-extra-$i",
                source = "dsh",
                title = "DeepSeek Harness 工具链巡检 #$i",
                project = "dsh-agent",
                workspacePath = "c:/work/dsh-agent",
                preview = "所有沙箱检查通过，耗时 1.8s。",
                status = "done",
                stepCount = 6 + i,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - (i + 2) * day,
                currentModelId = "deepseek-official/deepseek-v4-pro",
                currentModelLabel = "DeepSeek-V4-Pro",
            )
        }
        return list
    }

    /**
     * Stress edge-case dataset:
     * - Antigravity: 1050 sessions (displays "999+", running dot)
     * - Codex: 128 sessions (displays "128", waiting dot)
     * - DSH: 0 sessions (displays "0", muted zero state)
     */
    private fun buildLargeCountEdgeSessions(now: Long = System.currentTimeMillis()): List<SessionSummaryUi> {
        val list = ArrayList<SessionSummaryUi>(1178)
        for (i in 0 until 1050) {
            list += SessionSummaryUi(
                id = "agy-big-$i",
                source = "antigravity",
                title = if (i == 0) "ESP32 超大规模压测与性能剖析" else "反重力历史归档任务 #$i",
                project = if (i % 2 == 0) "mobile-workspace" else "ESP32",
                workspacePath = "c:/work/stress",
                preview = "已完成批处理节点 #$i 验证。",
                status = if (i < 12) "running" else "done",
                stepCount = 15,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - i * 60_000L,
                currentModelId = "gemini-4-carbon-medium",
                currentModelLabel = "Gemini 4 Carbon",
            )
        }
        for (i in 0 until 128) {
            list += SessionSummaryUi(
                id = "codex-big-$i",
                source = "codex",
                title = if (i == 0) "ESP32 硬件驱动等待人工审批" else "Codex 自动化任务 #$i",
                project = "ESP32",
                workspacePath = "c:/work/ESP32",
                preview = "等待审批：刷写固件并校验串口日志。",
                status = if (i < 5) "waiting_approval" else "done",
                stepCount = 9,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - (i + 1) * 90_000L,
                currentModelId = "gpt-6.2-sol",
                currentModelLabel = "gpt-6.2-sol",
            )
        }
        return list
    }

    private fun renderAndSave(
        fileName: String,
        isDarkMode: Boolean,
        content: @Composable () -> Unit,
    ) {
        val themeCfg = ThemeConfig(isDarkMode = isDarkMode)
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = themeCfg) {
                content()
            }
        }
        composeRule.waitForIdle()
        var bitmap: Bitmap? = null
        composeRule.runOnUiThread {
            val root: View = composeRule.activity.window.decorView
            val w = root.width.coerceAtLeast(1)
            val h = root.height.coerceAtLeast(1)
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            root.draw(Canvas(bmp))
            bitmap = bmp
        }
        val outFile = File(outDir, fileName)
        FileOutputStream(outFile).use { fos ->
            bitmap!!.compress(Bitmap.CompressFormat.PNG, 100, fos)
        }
        assertTrue("Screenshot $fileName failed to save", outFile.exists() && outFile.length() > 1024L)
    }

    @Composable
    private fun SessionsInShell(
        sessions: List<SessionSummaryUi>,
        isDarkMode: Boolean = true,
        initialSourceFilter: String = "all",
        initialStatusFilter: SessionStatusFilter = SessionStatusFilter.ALL,
        initialViewMode: SessionViewMode = SessionViewMode.TIME,
        initialSearchQuery: String = "",
        pinnedIds: Set<String> = setOf("agy-pin-001"),
        workspaceConfig: WorkspaceConfigState = WorkspaceConfigState(),
    ) {
        ClawBridgeRootShell(
            currentTab = 1,
            onTabSelected = {},
            connState = connOnline(),
            tierCode = "ULTRA",
            sessionCount = sessions.size,
            isDarkMode = isDarkMode,
            onTopRefresh = {},
        ) {
            SessionsScreen(
                connState = connOnline(),
                sessions = sessions,
                pinnedIds = pinnedIds,
                onRefresh = {},
                onTogglePin = {},
                onOpenSession = {},
                initialViewMode = initialViewMode,
                initialSearchQuery = initialSearchQuery,
                initialSourceFilter = initialSourceFilter,
                initialStatusFilter = initialStatusFilter,
                workspaceConfig = workspaceConfig,
            )
        }
    }

    @Test
    fun verifyWorkspaceDisplayFormattingHasNoDuplicateLabel() {
        assertEquals("C盘桌面", formatWorkspaceRootDisplay(""))
        assertEquals("C盘桌面", formatWorkspaceRootDisplay("C:\\Users\\<用户>\\Desktop (C盘桌面)"))
        assertEquals("C盘桌面", formatWorkspaceRootDisplay("C:\\Users\\DevUser\\Desktop"))
        assertEquals("C盘桌面 / mobile-workspace", formatWorkspaceRootDisplay("C:\\Users\\DevUser\\Desktop\\mobile-workspace"))
        assertEquals("MyProjects", formatWorkspaceRootDisplay("D:\\MyProjects"))
    }

    @Test
    fun verifyVisualHierarchyGeometryAndInteractiveSwitchingOn360dp() {
        val sessions = buildTriSourceSessions()

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionsInShell(sessions = sessions, isDarkMode = true)
            }
        }
        composeRule.waitForIdle()

        // 1. All core sections and 3 desktop software cards visible simultaneously without scrolling
        composeRule.onNodeWithTag("desktop_software_section").assertIsDisplayed()
        composeRule.onNodeWithTag("status_filter_strip").assertIsDisplayed()
        composeRule.onNodeWithTag("filter_source_all").assertIsDisplayed().assertIsSelected()
        composeRule.onNodeWithTag("filter_source_agy").assertIsDisplayed().assertIsNotSelected()
        composeRule.onNodeWithTag("filter_source_codex").assertIsDisplayed().assertIsNotSelected()
        composeRule.onNodeWithTag("filter_source_dsh").assertIsDisplayed().assertIsNotSelected()

        // Workspace label must NOT duplicate "(Desktop (C盘桌面))"
        composeRule.onNodeWithText("工作区：C盘桌面").assertIsDisplayed()

        // 2. Geometry & hierarchy invariants on 360dp viewport
        val agyBounds = composeRule.onNodeWithTag("filter_source_agy").getUnclippedBoundsInRoot()
        val codexBounds = composeRule.onNodeWithTag("filter_source_codex").getUnclippedBoundsInRoot()
        val dshBounds = composeRule.onNodeWithTag("filter_source_dsh").getUnclippedBoundsInRoot()
        val allCapsuleBounds = composeRule.onNodeWithTag("filter_source_all").getUnclippedBoundsInRoot()
        val newProjBounds = composeRule.onNodeWithTag("btn_new_project").getUnclippedBoundsInRoot()
        val softwareSectionBounds = composeRule.onNodeWithTag("desktop_software_section").getUnclippedBoundsInRoot()
        val searchBounds = composeRule.onNodeWithTag("session_search_input").getUnclippedBoundsInRoot()
        val statusStripBounds = composeRule.onNodeWithTag("status_filter_strip").getUnclippedBoundsInRoot()
        val statusAllBounds = composeRule.onNodeWithTag("filter_status_all").getUnclippedBoundsInRoot()
        val listBounds = composeRule.onNodeWithTag("sessions_lazy_list").getUnclippedBoundsInRoot()

        // Desktop cards are prominent (>= 68dp tall, equal ~104dp width, inside 360dp bounds)
        assertTrue("AGY card height should be >= 68dp, got ${agyBounds.height}", agyBounds.height >= 68.dp)
        assertTrue("Codex card height should be >= 68dp, got ${codexBounds.height}", codexBounds.height >= 68.dp)
        assertTrue("DSH card height should be >= 68dp, got ${dshBounds.height}", dshBounds.height >= 68.dp)
        assertTrue("AGY card width should be >= 96dp, got ${agyBounds.width}", agyBounds.width >= 96.dp)
        assertTrue(
            "3 software cards must have balanced equal width (<= 1dp): agy=${agyBounds.width}, codex=${codexBounds.width}, dsh=${dshBounds.width}",
            abs(agyBounds.width.value - codexBounds.width.value) <= 1f &&
                abs(codexBounds.width.value - dshBounds.width.value) <= 1f
        )
        assertTrue(
            "3 software cards must have identical height & top alignment (no CJK vs Latin vertical drift): " +
                "agy=${agyBounds.height}@${agyBounds.top}, codex=${codexBounds.height}@${codexBounds.top}, dsh=${dshBounds.height}@${dshBounds.top}",
            abs(agyBounds.height.value - codexBounds.height.value) <= 1f &&
                abs(codexBounds.height.value - dshBounds.height.value) <= 1f &&
                abs(agyBounds.top.value - codexBounds.top.value) <= 1f &&
                abs(codexBounds.top.value - dshBounds.top.value) <= 1f
        )
        assertTrue("DSH card must not clip past 360dp right edge: ${dshBounds.right}", dshBounds.right <= 360.dp)
        assertTrue("All capsule must not clip past 360dp right edge: ${allCapsuleBounds.right}", allCapsuleBounds.right <= 360.dp)
        assertTrue("New Project button must not clip past 360dp right edge: ${newProjBounds.right}", newProjBounds.right <= 360.dp)

        // Tier 1 vs Tier 2 unmistakable scale separation
        assertTrue(
            "Desktop software card (${agyBounds.height}) must be >= 20dp taller than inline status tab (${statusAllBounds.height})",
            agyBounds.height > statusAllBounds.height + 20.dp
        )

        // Vertical order: Tier 1 desktop software -> Search/View bar -> Tier 2 status strip -> LazyColumn
        assertTrue("Tier 1 must sit above search bar", softwareSectionBounds.bottom <= searchBounds.top)
        assertTrue("Search bar must separate Tier 1 from Tier 2 status tabs", searchBounds.bottom <= statusStripBounds.top)
        assertTrue("Status tabs must sit directly above session list", statusStripBounds.bottom <= listBounds.top + 4.dp)

        // Generous above-the-fold session list visibility (>= 300dp visible list height)
        assertTrue(
            "Above-the-fold list height must be >= 300dp on 360x800dp, got ${listBounds.height}",
            listBounds.height >= 300.dp
        )

        // 3. Interactive desktop software switching updates selection + scoped list + status counts
        composeRule.onNodeWithTag("filter_source_dsh").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("filter_source_dsh").assertIsSelected()
        composeRule.onNodeWithTag("filter_source_all").assertIsNotSelected()
        composeRule.onNodeWithText("DeepSeek Harness 多代理重构与协议适配").assertIsDisplayed()
        composeRule.onNodeWithText("进行中 1").assertIsDisplayed()
        composeRule.onNodeWithText("待确认 1").assertIsDisplayed()
        composeRule.onNodeWithText("已完成 4").assertIsDisplayed()

        // Combine DSH + Waiting status tab
        composeRule.onNodeWithTag("filter_status_waiting").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("filter_status_waiting").assertIsSelected()
        composeRule.onNodeWithText("DSH 分布式任务队列内存泄漏排查").assertIsDisplayed()

        // Switch to Antigravity + All status
        composeRule.onNodeWithTag("filter_status_all").performClick()
        composeRule.onNodeWithTag("filter_source_agy").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("filter_source_agy").assertIsSelected()
        composeRule.onNodeWithText("Antigravity与Codex项目开发").assertIsDisplayed()

        // Switch to Codex + search
        composeRule.onNodeWithTag("filter_source_codex").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("filter_source_codex").assertIsSelected()
        composeRule.onNodeWithTag("session_search_input").performTextInput("ESP32")
        composeRule.waitForIdle()
        assertTrue(composeRule.onAllNodesWithText("匹配", substring = true).fetchSemanticsNodes().isNotEmpty())
        composeRule.onNodeWithTag("session_search_clear").performClick()
        composeRule.waitForIdle()

        // Return to All sources
        composeRule.onNodeWithTag("filter_source_all").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("filter_source_all").assertIsSelected()
    }

    @Test
    fun verifyLargeCount999PlusEdgeCaseNoClipping() {
        val sessions = buildLargeCountEdgeSessions()
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                SessionsInShell(
                    sessions = sessions,
                    isDarkMode = true,
                    initialSourceFilter = "antigravity",
                    pinnedIds = emptySet(),
                )
            }
        }
        composeRule.waitForIdle()

        composeRule.onNodeWithText("999+").assertIsDisplayed()
        composeRule.onNodeWithText("128").assertIsDisplayed()
        composeRule.onNodeWithText("0").assertIsDisplayed()
        composeRule.onNodeWithText("全部 (1178)").assertIsDisplayed()

        val agyBounds = composeRule.onNodeWithTag("filter_source_agy").getUnclippedBoundsInRoot()
        val dshBounds = composeRule.onNodeWithTag("filter_source_dsh").getUnclippedBoundsInRoot()
        assertTrue("999+ card height must remain compact (<= 82dp), got ${agyBounds.height}", agyBounds.height <= 82.dp)
        assertTrue("DSH card right edge must stay within 360dp, got ${dshBounds.right}", dshBounds.right <= 360.dp)
    }

    // ─── Dark Mode 360dp x 800dp Screenshots ───────────────────────────────────

    @Test
    fun capture01_DarkAllSources360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("01_dark_all_sources_360dp.png", isDarkMode = true) {
            SessionsInShell(sessions = sessions, isDarkMode = true, initialSourceFilter = "all")
        }
    }

    @Test
    fun capture02_DarkAntigravitySelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("02_dark_agy_selected_360dp.png", isDarkMode = true) {
            SessionsInShell(sessions = sessions, isDarkMode = true, initialSourceFilter = "antigravity")
        }
    }

    @Test
    fun capture03_DarkCodexSelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("03_dark_codex_selected_360dp.png", isDarkMode = true) {
            SessionsInShell(sessions = sessions, isDarkMode = true, initialSourceFilter = "codex")
        }
    }

    @Test
    fun capture04_DarkDshSelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("04_dark_dsh_selected_360dp.png", isDarkMode = true) {
            SessionsInShell(sessions = sessions, isDarkMode = true, initialSourceFilter = "dsh")
        }
    }

    @Test
    fun capture05_DarkProjectView360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("05_dark_project_view_360dp.png", isDarkMode = true) {
            SessionsInShell(
                sessions = sessions,
                isDarkMode = true,
                initialSourceFilter = "all",
                initialViewMode = SessionViewMode.PROJECT,
            )
        }
    }

    // ─── Light Mode 360dp x 800dp Screenshots ──────────────────────────────────

    @Test
    fun capture06_LightAllSources360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("06_light_all_sources_360dp.png", isDarkMode = false) {
            SessionsInShell(sessions = sessions, isDarkMode = false, initialSourceFilter = "all")
        }
    }

    @Test
    fun capture07_LightAntigravitySelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("07_light_agy_selected_360dp.png", isDarkMode = false) {
            SessionsInShell(sessions = sessions, isDarkMode = false, initialSourceFilter = "antigravity")
        }
    }

    @Test
    fun capture08_LightCodexSelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("08_light_codex_selected_360dp.png", isDarkMode = false) {
            SessionsInShell(sessions = sessions, isDarkMode = false, initialSourceFilter = "codex")
        }
    }

    @Test
    fun capture09_LightDshSelected360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("09_light_dsh_selected_360dp.png", isDarkMode = false) {
            SessionsInShell(sessions = sessions, isDarkMode = false, initialSourceFilter = "dsh")
        }
    }

    // ─── Edge Case 360dp x 800dp Screenshots ───────────────────────────────────

    @Test
    fun capture10_DarkEdgeLargeCountsBadges360dp() {
        val sessions = buildLargeCountEdgeSessions()
        renderAndSave("10_dark_edge_large_counts_badges_360dp.png", isDarkMode = true) {
            SessionsInShell(
                sessions = sessions,
                isDarkMode = true,
                initialSourceFilter = "all",
                initialStatusFilter = SessionStatusFilter.WAITING,
                pinnedIds = emptySet(),
            )
        }
    }

    @Test
    fun capture11_DarkEdgeSearchActive360dp() {
        val sessions = buildTriSourceSessions()
        renderAndSave("11_dark_edge_search_active_360dp.png", isDarkMode = true) {
            SessionsInShell(
                sessions = sessions,
                isDarkMode = true,
                initialSourceFilter = "codex",
                initialSearchQuery = "ESP32",
            )
        }
    }

    @Test
    fun capture12_LightEdgeLargeCountsSearch360dp() {
        val sessions = buildLargeCountEdgeSessions()
        renderAndSave("12_light_edge_large_counts_search_360dp.png", isDarkMode = false) {
            SessionsInShell(
                sessions = sessions,
                isDarkMode = false,
                initialSourceFilter = "antigravity",
                initialSearchQuery = "ESP32",
                pinnedIds = emptySet(),
            )
        }
    }

    // ─── Official Client Brand Icons Verification & 360dp Screenshots ──────────

    private fun captureDecorBitmap(): Bitmap {
        composeRule.waitForIdle()
        var bitmap: Bitmap? = null
        composeRule.runOnUiThread {
            val root: View = composeRule.activity.window.decorView
            val w = root.width.coerceAtLeast(1)
            val h = root.height.coerceAtLeast(1)
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            root.draw(Canvas(bmp))
            bitmap = bmp
        }
        return bitmap!!
    }

    private fun saveBitmap(bitmap: Bitmap, fileName: String) {
        val outFile = File(outDir, fileName)
        FileOutputStream(outFile).use { fos ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)
        }
        assertTrue("Screenshot $fileName failed to save", outFile.exists() && outFile.length() > 1024L)
    }

    private fun assertRegionHasCrispContrast(
        bitmap: Bitmap,
        boundsInComposeRoot: DpRect,
        label: String,
        minRgbSpread: Int = 60,
    ) {
        var offsetX = 0
        var offsetY = 0
        composeRule.runOnUiThread {
            val decor = composeRule.activity.window.decorView
            val contentGroup = composeRule.activity.findViewById<ViewGroup>(android.R.id.content)
            val composeRoot = contentGroup?.getChildAt(0) ?: decor
            val rootLoc = IntArray(2)
            val decorLoc = IntArray(2)
            composeRoot.getLocationInWindow(rootLoc)
            decor.getLocationInWindow(decorLoc)
            offsetX = rootLoc[0] - decorLoc[0]
            offsetY = rootLoc[1] - decorLoc[1]
        }

        val density = composeRule.density.density
        val left = (offsetX + boundsInComposeRoot.left.value * density).toInt().coerceIn(0, bitmap.width - 1)
        val top = (offsetY + boundsInComposeRoot.top.value * density).toInt().coerceIn(0, bitmap.height - 1)
        val right = (offsetX + boundsInComposeRoot.right.value * density).toInt().coerceIn(left + 1, bitmap.width)
        val bottom = (offsetY + boundsInComposeRoot.bottom.value * density).toInt().coerceIn(top + 1, bitmap.height)

        var minR = 255
        var maxR = 0
        var minG = 255
        var maxG = 0
        var minB = 255
        var maxB = 0
        for (y in top until bottom) {
            for (x in left until right) {
                val px = bitmap.getPixel(x, y)
                val r = AndroidColor.red(px)
                val g = AndroidColor.green(px)
                val b = AndroidColor.blue(px)
                if (r < minR) minR = r
                if (r > maxR) maxR = r
                if (g < minG) minG = g
                if (g > maxG) maxG = g
                if (b < minB) minB = b
                if (b > maxB) maxB = b
            }
        }
        val spread = (maxR - minR) + (maxG - minG) + (maxB - minB)
        assertTrue(
            "$label icon region [$left,$top..$right,$bottom] must have visible contrast (spread=$spread, required >= $minRgbSpread)",
            spread >= minRgbSpread
        )
    }

    private fun assertEqualSoftwareCardGeometry() {
        val agyBounds = composeRule.onNodeWithTag("filter_source_agy").getUnclippedBoundsInRoot()
        val codexBounds = composeRule.onNodeWithTag("filter_source_codex").getUnclippedBoundsInRoot()
        val dshBounds = composeRule.onNodeWithTag("filter_source_dsh").getUnclippedBoundsInRoot()

        assertTrue(
            "Cards must keep <= 1dp equal height: agy=${agyBounds.height}, codex=${codexBounds.height}, dsh=${dshBounds.height}",
            abs(agyBounds.height.value - codexBounds.height.value) <= 1f &&
                abs(codexBounds.height.value - dshBounds.height.value) <= 1f
        )
        assertTrue(
            "Cards must keep <= 1dp equal width: agy=${agyBounds.width}, codex=${codexBounds.width}, dsh=${dshBounds.width}",
            abs(agyBounds.width.value - codexBounds.width.value) <= 1f &&
                abs(codexBounds.width.value - dshBounds.width.value) <= 1f
        )
        assertTrue("DSH card must stay inside 360dp viewport: ${dshBounds.right}", dshBounds.right <= 360.dp)
    }

    private fun verifySessionsBrandIconsInTheme(isDarkMode: Boolean) {
        val modeLabel = if (isDarkMode) "Dark" else "Light"
        val sessions = buildTriSourceSessions()

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = isDarkMode)) {
                SessionsInShell(sessions = sessions, isDarkMode = isDarkMode, initialSourceFilter = "all")
            }
        }
        composeRule.waitForIdle()

        assertEqualSoftwareCardGeometry()

        // 1. Verify all 3 official brand icons inside DesktopSoftwareSelectorBlock
        val cardSpecs = listOf(
            "filter_source_agy" to "client_brand_icon_antigravity",
            "filter_source_codex" to "client_brand_icon_codex",
            "filter_source_dsh" to "client_brand_icon_dsh",
        )
        val unselectedBmp = captureDecorBitmap()

        for ((cardTag, iconTag) in cardSpecs) {
            val iconNode = composeRule.onAllNodes(
                hasTestTag(iconTag) and hasAnyAncestor(hasTestTag(cardTag)),
                useUnmergedTree = true,
            ).onFirst()
            iconNode.assertIsDisplayed()
            val iconBounds = iconNode.getUnclippedBoundsInRoot()
            assertTrue(
                "$modeLabel $cardTag->$iconTag size should be ~15dp, got ${iconBounds.width}x${iconBounds.height}",
                abs(iconBounds.width.value - 15f) <= 1.5f && abs(iconBounds.height.value - 15f) <= 1.5f
            )
            assertRegionHasCrispContrast(unselectedBmp, iconBounds, "$modeLabel unselected $cardTag->$iconTag")
        }

        // 2. Verify all 3 official brand icons inside CompactSourceBadge across session rows
        for (iconTag in listOf(
            "client_brand_icon_antigravity",
            "client_brand_icon_codex",
            "client_brand_icon_dsh",
        )) {
            val rowIcons = composeRule.onAllNodes(
                hasTestTag(iconTag) and hasAnyAncestor(hasTestTag("sessions_lazy_list")),
                useUnmergedTree = true,
            )
            assertTrue(
                "$modeLabel CompactSourceBadge must render $iconTag inside sessions_lazy_list",
                rowIcons.fetchSemanticsNodes().isNotEmpty()
            )
            val firstRowIcon = rowIcons.onFirst()
            firstRowIcon.assertIsDisplayed()
            val rowIconBounds = firstRowIcon.getUnclippedBoundsInRoot()
            assertTrue(
                "$modeLabel CompactSourceBadge $iconTag size should be ~12dp, got ${rowIconBounds.width}x${rowIconBounds.height}",
                abs(rowIconBounds.width.value - 12f) <= 1.5f && abs(rowIconBounds.height.value - 12f) <= 1.5f
            )
            assertRegionHasCrispContrast(unselectedBmp, rowIconBounds, "$modeLabel CompactSourceBadge $iconTag")
        }

        // 3. Click each DesktopSoftwareCard (DSH, Codex, Antigravity) to verify inverted/selected icon contrast & <=1dp parity
        for ((cardTag, iconTag) in listOf(
            "filter_source_dsh" to "client_brand_icon_dsh",
            "filter_source_codex" to "client_brand_icon_codex",
            "filter_source_agy" to "client_brand_icon_antigravity",
        )) {
            composeRule.onNodeWithTag(cardTag).performClick()
            composeRule.waitForIdle()
            composeRule.onNodeWithTag(cardTag).assertIsSelected()
            assertEqualSoftwareCardGeometry()

            val selectedBmp = captureDecorBitmap()
            val selectedIconBounds = composeRule.onAllNodes(
                hasTestTag(iconTag) and hasAnyAncestor(hasTestTag(cardTag)),
                useUnmergedTree = true,
            ).onFirst().getUnclippedBoundsInRoot()
            assertRegionHasCrispContrast(selectedBmp, selectedIconBounds, "$modeLabel selected $cardTag->$iconTag")
        }
    }

    private fun buildSampleDetailState(
        source: String,
        withMessages: Boolean = true,
        now: Long = System.currentTimeMillis(),
    ): SessionDetailState {
        val norm = normalizeClientSource(source)
        val summary = when (norm) {
            "dsh" -> SessionSummaryUi(
                id = "detail-dsh-001",
                source = "dsh",
                title = "DeepSeek Harness 多代理重构与协议适配",
                project = "dsh-agent",
                workspacePath = "c:/Users/DevUser/Desktop/dsh-agent",
                preview = "已完成核心协议适配，正在执行回归脚本。",
                status = "running",
                stepCount = 21,
                subagentCount = 2,
                runningSubagentCount = 1,
                updatedAt = now - 3 * 60_000L,
                currentModelId = "deepseek-official/deepseek-v4-pro",
                currentModelLabel = "DeepSeek-V4-Pro",
            )
            "codex" -> SessionSummaryUi(
                id = "detail-codex-001",
                source = "codex",
                title = "ESP32-C5 双频 WiFi 固件协议栈联调",
                project = "ESP32",
                workspacePath = "c:/Users/DevUser/Documents/ESP32",
                preview = "已完成自动化单测与串口日志校验。",
                status = "waiting_approval",
                stepCount = 14,
                subagentCount = 0,
                runningSubagentCount = 0,
                updatedAt = now - 5 * 60_000L,
                currentModelId = "gpt-6.2-sol",
                currentModelLabel = "gpt-6.2-sol",
            )
            else -> SessionSummaryUi(
                id = "detail-agy-001",
                source = "antigravity",
                title = "ClawBridge 官方品牌图标与导航体验重构",
                project = "mobile-workspace",
                workspacePath = "c:/Users/DevUser/Desktop/mobile-workspace",
                preview = "已完成三端官方品牌图标与一键回到底部重构。",
                status = "running",
                stepCount = 32,
                subagentCount = 3,
                runningSubagentCount = 1,
                updatedAt = now - 60_000L,
                currentModelId = "gemini-4-carbon-high",
                currentModelLabel = "Gemini 4 Carbon (High)",
            )
        }

        val messages = if (!withMessages) {
            emptyList()
        } else {
            when (norm) {
                "dsh" -> listOf(
                    ChatMessageUi(
                        id = "dsh-m1",
                        role = "user",
                        text = "核查 DeepSeek Harness 多代理通信队列状态，确保重连恢复零丢包。",
                        thinkingSummary = "",
                        toolSteps = emptyList(),
                        status = "done",
                        ts = now - 4 * 60_000L,
                    ),
                    ChatMessageUi(
                        id = "dsh-m2",
                        role = "agent",
                        text = "已完成 DSH 协议帧序号校验与重连缓冲回放验证，24 组并发压测全部通过。",
                        thinkingSummary = "校验心跳恢复窗口与幂等重放队列",
                        toolSteps = listOf("Run dsh protocol regression suite (24/24 green)"),
                        status = "done",
                        ts = now - 3 * 60_000L,
                    ),
                )
                "codex" -> listOf(
                    ChatMessageUi(
                        id = "codex-m1",
                        role = "user",
                        text = "检查 ESP32-C5 5GHz 信道扫描回调并输出构建摘要。",
                        thinkingSummary = "",
                        toolSteps = emptyList(),
                        status = "done",
                        ts = now - 6 * 60_000L,
                    ),
                    ChatMessageUi(
                        id = "codex-m2",
                        role = "agent",
                        text = "已定位并修复 5GHz 扫描超时重入问题，固件镜像大小减少 14.2 KB。",
                        thinkingSummary = "分析 Wi-Fi 事件循环锁粒度",
                        toolSteps = listOf("idf.py build && pytest wifi_scan_test.py"),
                        status = "done",
                        ts = now - 5 * 60_000L,
                    ),
                )
                else -> listOf(
                    ChatMessageUi(
                        id = "agy-m1",
                        role = "user",
                        text = "把三个桌面软件客户端图标全部替换为官方品牌矢量图标，并在深浅色下验收。",
                        thinkingSummary = "",
                        toolSteps = emptyList(),
                        status = "done",
                        ts = now - 2 * 60_000L,
                    ),
                    ChatMessageUi(
                        id = "agy-m2",
                        role = "agent",
                        text = "已完成 Antigravity、Codex、DSH 官方矢量图标替换，卡片与顶栏徽章在深浅色下均清晰锐利。",
                        thinkingSummary = "提取官方客户端矢量路径并验证 EvenOdd 负空间镂空",
                        toolSteps = listOf("Verify SessionsHeaderVisualAuditTest on 360x800dp"),
                        status = "done",
                        ts = now - 60_000L,
                    ),
                )
            }
        }

        return SessionDetailState(
            session = summary,
            cdpAvailable = true,
            availableModels = listOf(
                ModelOptionUi(
                    modelId = summary.currentModelId,
                    label = summary.currentModelLabel,
                    source = norm,
                )
            ),
            messages = messages,
        )
    }

    @Composable
    private fun DetailScreenUnderTest(
        detail: SessionDetailState,
        isDarkMode: Boolean,
    ) {
        SessionDetailScreen(
            detail = detail,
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
            isDarkMode = isDarkMode,
        )
    }

    private fun renderVerifyAndSaveSessionDetailBadge(
        source: String,
        expectedBadgeLabel: String,
        isDarkMode: Boolean,
        fileName: String,
    ) {
        val norm = normalizeClientSource(source)
        val detail = buildSampleDetailState(source = norm, withMessages = true)
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = isDarkMode)) {
                DetailScreenUnderTest(detail = detail, isDarkMode = isDarkMode)
            }
        }
        composeRule.waitForIdle()

        val badgeTag = "source_badge_$norm"
        val iconTag = "client_brand_icon_$norm"

        composeRule.onNodeWithTag(badgeTag).assertIsDisplayed()
        composeRule.onNodeWithText(expectedBadgeLabel).assertIsDisplayed()

        val badgeBounds = composeRule.onNodeWithTag(badgeTag).getUnclippedBoundsInRoot()
        assertTrue("TopAppBar $badgeTag must stay inside 360dp viewport: ${badgeBounds.right}", badgeBounds.right <= 360.dp)
        assertTrue(
            "TopAppBar $badgeTag must stay compact (<= 24dp tall, not bloated by TopAppBar titleLarge lineHeight), got ${badgeBounds.height}",
            badgeBounds.height <= 24.dp
        )

        val iconNode = composeRule.onAllNodes(
            hasTestTag(iconTag) and hasAnyAncestor(hasTestTag(badgeTag)),
            useUnmergedTree = true,
        ).onFirst()
        iconNode.assertIsDisplayed()
        val iconBounds = iconNode.getUnclippedBoundsInRoot()
        assertTrue(
            "SourceBadge $iconTag size should be ~12dp, got ${iconBounds.width}x${iconBounds.height}",
            abs(iconBounds.width.value - 12f) <= 1.5f && abs(iconBounds.height.value - 12f) <= 1.5f
        )

        val bmp = captureDecorBitmap()
        assertRegionHasCrispContrast(bmp, iconBounds, "${if (isDarkMode) "Dark" else "Light"} SessionDetail $badgeTag->$iconTag")
        saveBitmap(bmp, fileName)
    }

    @Test
    fun verifyOfficialBrandIconVectorsAndSourceNormalization() {
        assertEquals("antigravity", normalizeClientSource("antigravity"))
        assertEquals("antigravity", normalizeClientSource("AGY"))
        assertEquals("codex", normalizeClientSource("codex"))
        assertEquals("codex", normalizeClientSource("OpenAI"))
        assertEquals("dsh", normalizeClientSource("dsh"))
        assertEquals("dsh", normalizeClientSource("DeepSeek"))

        val agyVec = clientBrandImageVector("antigravity")
        val codexVec = clientBrandImageVector("codex")
        val dshVec = clientBrandImageVector("dsh")

        for ((label, vec) in listOf("agy" to agyVec, "codex" to codexVec, "dsh" to dshVec)) {
            assertEquals("$label defaultWidth", 24.dp, vec.defaultWidth)
            assertEquals("$label defaultHeight", 24.dp, vec.defaultHeight)
            assertEquals("$label viewportWidth", 24f, vec.viewportWidth)
            assertEquals("$label viewportHeight", 24f, vec.viewportHeight)
            assertTrue("$label vector root must contain path nodes", vec.root.size > 0)
        }
        assertNotEquals(agyVec.name, codexVec.name)
        assertNotEquals(codexVec.name, dshVec.name)
        assertNotEquals(agyVec.name, dshVec.name)
    }

    @Test
    fun verifySessionsScreenOfficialBrandIconsAndCardParityDark() {
        verifySessionsBrandIconsInTheme(isDarkMode = true)
    }

    @Test
    fun verifySessionsScreenOfficialBrandIconsAndCardParityLight() {
        verifySessionsBrandIconsInTheme(isDarkMode = false)
    }

    @Test
    fun verifyEmptySessionDetailAndCreateProjectDialogBrandIconsDarkAndLight() {
        var activeSource by mutableStateOf("antigravity")
        var darkTheme by mutableStateOf(true)
        var showCreateDialog by mutableStateOf(false)

        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = darkTheme)) {
                if (showCreateDialog) {
                    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        CreateProjectDialogCard(
                            desktopOnline = true,
                            effectiveProjectsRoot = "C:\\Users\\DevUser\\Desktop",
                            projectCreation = ProjectCreationState(),
                            antigravityModels = emptyList(),
                            codexModels = emptyList(),
                            dshModels = emptyList(),
                            onOpenSettings = {},
                            onConfirmCreate = { _, _, _, _, _ -> },
                            onDismiss = {},
                        )
                    }
                } else {
                    DetailScreenUnderTest(
                        detail = buildSampleDetailState(source = activeSource, withMessages = false),
                        isDarkMode = darkTheme,
                    )
                }
            }
        }

        // Verify SessionDetailScreen SourceBadge + empty-state brand icon across all 3 sources in Dark & Light
        for (isDark in listOf(true, false)) {
            darkTheme = isDark
            for (src in listOf("antigravity", "codex", "dsh")) {
                activeSource = src
                composeRule.waitForIdle()
                composeRule.onNodeWithTag("source_badge_$src").assertIsDisplayed()
                composeRule.onAllNodesWithTag("client_brand_icon_$src", useUnmergedTree = true).onFirst().assertIsDisplayed()
                composeRule.onNodeWithTag("chat_empty_brand_icon_$src").assertIsDisplayed()
            }
        }

        // Verify CreateProjectDialogCard source pills render all 3 official brand icons in Dark & Light
        showCreateDialog = true
        for (isDark in listOf(true, false)) {
            darkTheme = isDark
            composeRule.waitForIdle()
            for (src in listOf("antigravity", "codex", "dsh")) {
                composeRule.onNodeWithTag("new_proj_source_$src").assertIsDisplayed()
                composeRule.onAllNodes(
                    hasTestTag("client_brand_icon_$src") and hasAnyAncestor(hasTestTag("new_proj_source_$src")),
                    useUnmergedTree = true,
                ).onFirst().assertIsDisplayed()
            }
        }
    }

    @Test
    fun capture13_DarkSessionDetailDshBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "dsh",
            expectedBadgeLabel = "DSH",
            isDarkMode = true,
            fileName = "13_dark_detail_dsh_badge_360dp.png",
        )
    }

    @Test
    fun capture14_LightSessionDetailDshBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "dsh",
            expectedBadgeLabel = "DSH",
            isDarkMode = false,
            fileName = "14_light_detail_dsh_badge_360dp.png",
        )
    }

    @Test
    fun capture15_DarkSessionDetailCodexBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "codex",
            expectedBadgeLabel = "Codex",
            isDarkMode = true,
            fileName = "15_dark_detail_codex_badge_360dp.png",
        )
    }

    @Test
    fun capture16_LightSessionDetailCodexBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "codex",
            expectedBadgeLabel = "Codex",
            isDarkMode = false,
            fileName = "16_light_detail_codex_badge_360dp.png",
        )
    }

    @Test
    fun capture17_DarkSessionDetailAgyBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "antigravity",
            expectedBadgeLabel = "AGY",
            isDarkMode = true,
            fileName = "17_dark_detail_agy_badge_360dp.png",
        )
    }

    @Test
    fun capture18_LightSessionDetailAgyBadge360dp() {
        renderVerifyAndSaveSessionDetailBadge(
            source = "antigravity",
            expectedBadgeLabel = "AGY",
            isDarkMode = false,
            fileName = "18_light_detail_agy_badge_360dp.png",
        )
    }
}
