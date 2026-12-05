package com.clawbridge.mobile.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import com.clawbridge.mobile.data.SessionSummaryUi
import com.clawbridge.mobile.net.ConnectionUiState
import com.clawbridge.mobile.net.SocketStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.abs

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-xhdpi")
class SessionsHeaderVisualAuditTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    private fun connOnline() = ConnectionUiState(
        socketStatus = SocketStatus.CONNECTED,
        relayUrl = "wss://relay.example.com",
        paired = true,
        desktopOnline = true,
        latencyMs = 24L,
        networkTypeLabel = "Wi-Fi",
    )

    private fun buildSampleSessions(now: Long = System.currentTimeMillis()): List<SessionSummaryUi> = listOf(
        SessionSummaryUi(
            id = "agy-001",
            source = "antigravity",
            title = "Antigravity Multi-Agent Refactor",
            project = "SampleApp",
            workspacePath = "C:/Workspace/SampleApp",
            preview = "Completed UI hierarchy refactor",
            status = "running",
            stepCount = 12,
            subagentCount = 2,
            runningSubagentCount = 1,
            updatedAt = now - 60_000L,
            currentModelId = "gemini-4-carbon-high",
            currentModelLabel = "Gemini 4 Carbon (High)",
        ),
        SessionSummaryUi(
            id = "codex-001",
            source = "codex",
            title = "Codex CLI Test Harness",
            project = "SampleApp",
            workspacePath = "C:/Workspace/SampleApp",
            preview = "Waiting for command approval",
            status = "waiting_approval",
            stepCount = 8,
            subagentCount = 0,
            runningSubagentCount = 0,
            updatedAt = now - 120_000L,
            currentModelId = "gpt-6.2-sol",
            currentModelLabel = "gpt-6.2-sol",
        ),
    )

    @Test
    fun desktopSoftwareCards_equalHeightWidth_andDominateStatusTabs() {
        composeRule.setContent {
            ClawBridgeTheme(themeConfig = ThemeConfig(isDarkMode = true)) {
                ClawBridgeRootShell(
                    currentTab = 1,
                    onTabSelected = {},
                    connState = connOnline(),
                    tierCode = "PRO",
                    sessionCount = 2,
                    onTopRefresh = {}
                ) {
                    SessionsScreen(
                        connState = connOnline(),
                        sessions = buildSampleSessions(),
                        pinnedIds = emptySet(),
                        onRefresh = {},
                        onTogglePin = {},
                        onOpenSession = {},
                    )
                }
            }
        }

        composeRule.onNodeWithTag("desktop_software_section").assertIsDisplayed()
        composeRule.onNodeWithTag("filter_source_all").assertIsSelected()

        val agyBounds = composeRule.onNodeWithTag("filter_source_agy").getUnclippedBoundsInRoot()
        val codexBounds = composeRule.onNodeWithTag("filter_source_codex").getUnclippedBoundsInRoot()
        val statusBounds = composeRule.onNodeWithTag("status_filter_strip").getUnclippedBoundsInRoot()

        assertTrue("Cards must align top within 1dp", abs(agyBounds.top.value - codexBounds.top.value) <= 1f)
        assertTrue("Cards must have equal height within 1dp", abs(agyBounds.height.value - codexBounds.height.value) <= 1f)
        assertTrue("Cards must have equal width within 1dp", abs(agyBounds.width.value - codexBounds.width.value) <= 1f)
        assertTrue("Tier 1 software cards must be significantly taller than Tier 2 status tabs", agyBounds.height.value >= statusBounds.height.value + 20f)
        assertTrue("Tier 1 must appear above Tier 2", agyBounds.bottom.value < statusBounds.top.value)

        composeRule.onNodeWithTag("filter_source_codex").performClick()
        composeRule.onNodeWithTag("filter_source_codex").assertIsSelected()
        composeRule.onNodeWithText("待确认 1").assertIsDisplayed()

        assertEquals("C盘桌面", formatWorkspaceRootDisplay("C:\\Users\\Demo\\Desktop (C盘桌面)"))
    }
}
