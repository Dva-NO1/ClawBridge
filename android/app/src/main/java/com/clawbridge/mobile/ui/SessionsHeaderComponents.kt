package com.clawbridge.mobile.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Immutable
internal data class DesktopSoftwareStat(
    val sourceKey: String,
    val total: Int,
    val running: Int,
    val waiting: Int,
)

/**
 * Formats workspace root path into a concise single-line label without duplicating "(C盘桌面)".
 */
internal fun formatWorkspaceRootDisplay(effectiveProjectsRoot: String): String {
    val clean = effectiveProjectsRoot.trim().trimEnd('\\', '/')
    if (clean.isEmpty()) return "C盘桌面"
    val leaf = clean.substringAfterLast('\\').substringAfterLast('/').trim()
    val isUsersDesktop = clean.contains("Desktop", ignoreCase = true) &&
        clean.contains("Users", ignoreCase = true)
    return when {
        isUsersDesktop && (
            leaf.equals("Desktop", ignoreCase = true) ||
                leaf.contains("C盘桌面")
            ) -> "C盘桌面"
        isUsersDesktop && leaf.isNotBlank() -> "C盘桌面 / $leaf"
        leaf.isNotBlank() -> leaf
        else -> clean
    }
}

/**
 * Row 0: Compact Workspace Root Strip + New Project CTA.
 */
@Composable
internal fun SessionsWorkspaceBar(
    effectiveProjectsRoot: String,
    canCreateOnline: Boolean,
    onOpenSettings: () -> Unit,
    onNewProjectClick: () -> Unit,
) {
    val shortRootDisplay = remember(effectiveProjectsRoot) {
        formatWorkspaceRootDisplay(effectiveProjectsRoot)
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(
                start = ClawDimens.ScreenPadding,
                end = ClawDimens.ScreenPadding,
                top = 6.dp,
                bottom = 4.dp
            ),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .weight(1f)
                .clip(RoundedCornerShape(8.dp))
                .clickable(onClick = onOpenSettings)
                .padding(vertical = 4.dp)
        ) {
            Icon(
                imageVector = Icons.Rounded.FolderOpen,
                contentDescription = null,
                tint = ClawColors.Accent,
                modifier = Modifier.size(14.dp)
            )
            Spacer(Modifier.width(5.dp))
            Text(
                text = "工作区：$shortRootDisplay",
                style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.5.sp),
                color = ClawColors.TextSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
            Spacer(Modifier.width(2.dp))
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                tint = ClawColors.TextMuted,
                modifier = Modifier.size(14.dp)
            )
        }
        Spacer(Modifier.width(8.dp))
        Box(
            modifier = Modifier
                .clip(RoundedCornerShape(9.dp))
                .background(
                    if (canCreateOnline) ClawColors.PrimaryGradientBrush
                    else Brush.horizontalGradient(
                        listOf(ClawColors.SurfaceElevated, ClawColors.SurfaceElevated)
                    )
                )
                .clickable(onClick = onNewProjectClick)
                .testTag("btn_new_project")
                .padding(horizontal = 10.dp, vertical = 6.dp),
            contentAlignment = Alignment.Center
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.CreateNewFolder,
                    contentDescription = null,
                    tint = if (canCreateOnline) ClawColors.OnPrimary else ClawColors.TextSecondary,
                    modifier = Modifier.size(14.dp)
                )
                Text(
                    text = "新建项目",
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = if (canCreateOnline) ClawColors.OnPrimary else ClawColors.TextSecondary,
                    maxLines = 1,
                    softWrap = false
                )
            }
        }
    }
}

/**
 * Tier 1 HERO: Primary Desktop Software Switcher (反重力 Antigravity / Codex / DSH)
 * Placed directly on ClawColors.Canvas for crisp surface elevation in both Dark & Light themes.
 */
@Composable
internal fun DesktopSoftwareSelectorBlock(
    totalSessions: Int,
    agyStat: DesktopSoftwareStat,
    codexStat: DesktopSoftwareStat,
    dshStat: DesktopSoftwareStat,
    selectedSource: String,
    onSelectSource: (String) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("desktop_software_section")
    ) {
        // Section Header Row: "桌面软件" + "全部 (N)" capsule toggle
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(
                    start = ClawDimens.ScreenPadding,
                    end = ClawDimens.ScreenPadding,
                    top = 4.dp,
                    bottom = 6.dp
                ),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.DesktopWindows,
                    contentDescription = null,
                    tint = ClawColors.TextSecondary,
                    modifier = Modifier.size(14.dp)
                )
                Text(
                    text = "桌面软件",
                    style = MaterialTheme.typography.labelMedium.copy(
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold
                    ),
                    color = ClawColors.TextSecondary,
                    maxLines = 1
                )
            }

            AllSourcesToggleCapsule(
                totalSessions = totalSessions,
                selected = selectedSource == "all",
                onClick = { onSelectSource("all") }
            )
        }

        // 3-Column Equal-Width, Equal-Height Branded Desktop App Cards
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClawDimens.ScreenPadding)
                .height(IntrinsicSize.Max),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.Top
        ) {
            DesktopSoftwareCard(
                title = "反重力",
                subtitle = "Antigravity",
                stat = agyStat,
                isSelected = selectedSource == "antigravity",
                brandBg = ClawColors.BadgeAgyBg,
                brandBorder = ClawColors.BadgeAgyBorder,
                brandText = ClawColors.BadgeAgyText,
                tag = "filter_source_agy",
                onClick = { onSelectSource("antigravity") },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
            )
            DesktopSoftwareCard(
                title = "Codex",
                subtitle = "OpenAI CLI",
                stat = codexStat,
                isSelected = selectedSource == "codex",
                brandBg = ClawColors.BadgeCodexBg,
                brandBorder = ClawColors.BadgeCodexBorder,
                brandText = ClawColors.BadgeCodexText,
                tag = "filter_source_codex",
                onClick = { onSelectSource("codex") },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
            )
            DesktopSoftwareCard(
                title = "DSH",
                subtitle = "DeepSeek",
                stat = dshStat,
                isSelected = selectedSource == "dsh",
                brandBg = ClawColors.BadgeDshBg,
                brandBorder = ClawColors.BadgeDshBorder,
                brandText = ClawColors.BadgeDshText,
                tag = "filter_source_dsh",
                onClick = { onSelectSource("dsh") },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
            )
        }
    }
}

@Composable
private fun AllSourcesToggleCapsule(
    totalSessions: Int,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val capsuleShape = RoundedCornerShape(999.dp)
    val bgColor = if (selected) ClawColors.PrimarySoft else ClawColors.Surface
    val borderColor = when {
        selected -> ClawColors.Primary
        ClawColors.isDark -> ClawColors.Border
        else -> ClawColors.BorderStrong.copy(alpha = 0.65f)
    }

    Surface(
        color = bgColor,
        shape = capsuleShape,
        border = BorderStroke(1.dp, borderColor),
        modifier = Modifier
            .heightIn(min = 26.dp)
            .clip(capsuleShape)
            .clickable(onClick = onClick, role = Role.Tab)
            .semantics { this.selected = selected }
            .testTag("filter_source_all")
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            if (selected) {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    tint = ClawColors.Primary,
                    modifier = Modifier.size(12.dp)
                )
            }
            Text(
                text = "全部 ($totalSessions)",
                style = MaterialTheme.typography.labelSmall.copy(
                    fontSize = 11.5.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                ),
                color = if (selected) ClawColors.TextPrimary else ClawColors.TextSecondary,
                maxLines = 1,
                softWrap = false
            )
        }
    }
}

@Composable
private fun DesktopSoftwareCard(
    title: String,
    subtitle: String,
    stat: DesktopSoftwareStat,
    isSelected: Boolean,
    brandBg: Color,
    brandBorder: Color,
    brandText: Color,
    tag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val cardShape = RoundedCornerShape(12.dp)
    val surfaceBg = if (isSelected) brandBg else ClawColors.Surface
    val cardBorder = if (isSelected) {
        BorderStroke(
            width = 1.5.dp,
            color = if (ClawColors.isDark) lerp(brandBorder, brandText, 0.55f) else brandText
        )
    } else {
        BorderStroke(
            width = 1.dp,
            color = if (ClawColors.isDark) ClawColors.Border else ClawColors.BorderStrong.copy(alpha = 0.65f)
        )
    }

    val iconBadgeBg = if (isSelected) brandText else brandBg
    val iconBadgeBorder = if (isSelected) {
        null
    } else {
        BorderStroke(
            width = 1.dp,
            color = if (ClawColors.isDark) brandBorder else brandText.copy(alpha = 0.35f)
        )
    }
    val selectedBadgeIconTint = if (brandText.luminance() > 0.45f) {
        Color(0xFF0A1220)
    } else {
        Color.White
    }

    val countText = if (stat.total > 999) "999+" else "${stat.total}"
    val countColor = when {
        isSelected -> brandText
        stat.total > 0 -> ClawColors.TextPrimary
        ClawColors.isDark -> ClawColors.TextSecondary
        else -> ClawColors.TextMuted
    }

    Surface(
        color = surfaceBg,
        shape = cardShape,
        border = cardBorder,
        modifier = modifier
            .heightIn(min = 68.dp)
            .clip(cardShape)
            .clickable(onClick = onClick, role = Role.Tab)
            .semantics { selected = isSelected }
            .testTag(tag)
    ) {
        Box(modifier = Modifier.fillMaxSize()) {
            // Top accent strip overlaid inside clipped card so unselected/selected never shifts vertically
            if (isSelected) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(2.5.dp)
                        .align(Alignment.TopCenter)
                        .background(brandText)
                )
            }

            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 9.dp, vertical = 7.dp),
                verticalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Surface(
                        color = iconBadgeBg,
                        shape = RoundedCornerShape(7.dp),
                        border = iconBadgeBorder,
                        modifier = Modifier.size(24.dp)
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            ClientBrandIcon(
                                source = stat.sourceKey,
                                tint = if (isSelected) selectedBadgeIconTint else Color.Unspecified,
                                modifier = Modifier.size(15.dp)
                            )
                        }
                    }

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        when {
                            stat.running > 0 -> PulsingStatusDot(
                                color = ClawColors.Success,
                                sizeDp = 6
                            )
                            stat.waiting > 0 -> Box(
                                modifier = Modifier
                                    .size(6.dp)
                                    .clip(CircleShape)
                                    .background(ClawColors.Warning)
                            )
                        }
                        Text(
                            text = countText,
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontSize = 14.5.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                platformStyle = PlatformTextStyle(includeFontPadding = false),
                                lineHeightStyle = LineHeightStyle(
                                    alignment = LineHeightStyle.Alignment.Center,
                                    trim = LineHeightStyle.Trim.None
                                )
                            ),
                            color = countColor,
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }

                Column(modifier = Modifier.fillMaxWidth()) {
                    Spacer(Modifier.height(4.dp))

                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleSmall.copy(
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            fontWeight = if (isSelected) FontWeight.Bold else FontWeight.SemiBold,
                            platformStyle = PlatformTextStyle(includeFontPadding = false),
                            lineHeightStyle = LineHeightStyle(
                                alignment = LineHeightStyle.Alignment.Center,
                                trim = LineHeightStyle.Trim.None
                            )
                        ),
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )

                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontSize = 10.sp,
                            lineHeight = 13.sp,
                            fontWeight = FontWeight.Medium,
                            platformStyle = PlatformTextStyle(includeFontPadding = false),
                            lineHeightStyle = LineHeightStyle(
                                alignment = LineHeightStyle.Alignment.Center,
                                trim = LineHeightStyle.Trim.None
                            )
                        ),
                        color = if (isSelected) brandText else ClawColors.TextSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
    }
}

/**
 * Row 2: Instant Search Bar + Segmented View Switcher (时间 | 项目).
 * Naturally separates Tier 1 (Desktop Software cards) from Tier 2 (Inline Status tabs).
 */
@Composable
internal fun SessionsSearchAndViewBar(
    searchQuery: String,
    onSearchQueryChange: (String) -> Unit,
    viewMode: SessionViewMode,
    onSelectViewMode: (SessionViewMode) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(
                start = ClawDimens.ScreenPadding,
                end = ClawDimens.ScreenPadding,
                top = 8.dp,
                bottom = 2.dp
            ),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Surface(
            color = ClawColors.Surface,
            shape = RoundedCornerShape(10.dp),
            border = ClawDimens.HairlineBorder,
            modifier = Modifier
                .weight(1f)
                .height(36.dp)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Rounded.Search,
                    contentDescription = "搜索",
                    tint = ClawColors.TextMuted,
                    modifier = Modifier.size(16.dp)
                )
                Spacer(Modifier.width(8.dp))
                Box(
                    modifier = Modifier.weight(1f),
                    contentAlignment = Alignment.CenterStart
                ) {
                    if (searchQuery.isEmpty()) {
                        Text(
                            text = "搜索标题、项目、模型或内容...",
                            style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp),
                            color = ClawColors.TextMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    BasicTextField(
                        value = searchQuery,
                        onValueChange = onSearchQueryChange,
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodySmall.copy(
                            fontSize = 13.sp,
                            color = ClawColors.TextPrimary
                        ),
                        cursorBrush = SolidColor(ClawColors.Primary),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("session_search_input")
                    )
                }
                if (searchQuery.isNotEmpty()) {
                    Box(
                        modifier = Modifier
                            .size(24.dp)
                            .clip(CircleShape)
                            .clickable { onSearchQueryChange("") }
                            .testTag("session_search_clear"),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "清空搜索",
                            tint = ClawColors.TextSecondary,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }
            }
        }

        // Segmented control: 时间 | 项目
        Surface(
            color = ClawColors.Surface,
            shape = RoundedCornerShape(10.dp),
            border = ClawDimens.HairlineBorder,
            modifier = Modifier.height(36.dp)
        ) {
            Row(
                modifier = Modifier.padding(2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                SegmentedViewTab(
                    label = "时间",
                    selected = viewMode == SessionViewMode.TIME,
                    tag = "view_mode_time",
                    onClick = { onSelectViewMode(SessionViewMode.TIME) }
                )
                SegmentedViewTab(
                    label = "项目",
                    selected = viewMode == SessionViewMode.PROJECT,
                    tag = "view_mode_project",
                    onClick = { onSelectViewMode(SessionViewMode.PROJECT) }
                )
            }
        }
    }
}

@Composable
private fun SegmentedViewTab(
    label: String,
    selected: Boolean,
    tag: String,
    onClick: () -> Unit,
) {
    Surface(
        color = if (selected) ClawColors.Primary else Color.Transparent,
        shape = RoundedCornerShape(8.dp),
        modifier = Modifier
            .fillMaxHeight()
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick, role = Role.Tab)
            .semantics { this.selected = selected }
            .testTag(tag)
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.padding(horizontal = 10.dp)
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall.copy(
                    fontSize = 12.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                ),
                color = if (selected) ClawColors.OnPrimary else ClawColors.TextSecondary,
                maxLines = 1,
                softWrap = false
            )
        }
    }
}

/**
 * Tier 2 SECONDARY: Flat Borderless Inline Status Tabs hugging the list top hairline divider.
 * Uses a completely distinct visual grammar from Tier 1 cards (no rounded box frames).
 */
@Composable
internal fun SessionsStatusFilterStrip(
    statusFilter: SessionStatusFilter,
    selectedSource: String,
    runningCount: Int,
    waitingCount: Int,
    doneCount: Int,
    onSelectStatus: (SessionStatusFilter) -> Unit,
) {
    val activeIndicatorColor = when (selectedSource) {
        "antigravity" -> ClawColors.BadgeAgyText
        "codex" -> ClawColors.BadgeCodexText
        "dsh" -> ClawColors.BadgeDshText
        else -> ClawColors.Primary
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = ClawDimens.ScreenPadding)
            .testTag("status_filter_strip"),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        StatusUnderlineTab(
            label = "全部状态",
            selected = statusFilter == SessionStatusFilter.ALL,
            indicatorColor = activeIndicatorColor,
            tag = "filter_status_all",
            onClick = { onSelectStatus(SessionStatusFilter.ALL) }
        )
        StatusUnderlineTab(
            label = if (runningCount > 0) "进行中 $runningCount" else "进行中",
            selected = statusFilter == SessionStatusFilter.RUNNING,
            dotColor = if (runningCount > 0) ClawColors.Success else null,
            indicatorColor = activeIndicatorColor,
            tag = "filter_status_running",
            onClick = { onSelectStatus(SessionStatusFilter.RUNNING) }
        )
        StatusUnderlineTab(
            label = if (waitingCount > 0) "待确认 $waitingCount" else "待确认",
            selected = statusFilter == SessionStatusFilter.WAITING,
            dotColor = if (waitingCount > 0) ClawColors.Warning else null,
            indicatorColor = activeIndicatorColor,
            tag = "filter_status_waiting",
            onClick = { onSelectStatus(SessionStatusFilter.WAITING) }
        )
        StatusUnderlineTab(
            label = "已完成 $doneCount",
            selected = statusFilter == SessionStatusFilter.DONE,
            indicatorColor = activeIndicatorColor,
            tag = "filter_status_done",
            onClick = { onSelectStatus(SessionStatusFilter.DONE) }
        )
    }
}

@Composable
private fun StatusUnderlineTab(
    label: String,
    selected: Boolean,
    indicatorColor: Color,
    tag: String,
    dotColor: Color? = null,
    onClick: () -> Unit,
) {
    Column(
        modifier = Modifier
            .height(34.dp)
            .clip(RoundedCornerShape(topStart = 6.dp, topEnd = 6.dp))
            .clickable(onClick = onClick, role = Role.Tab)
            .semantics { this.selected = selected }
            .testTag(tag),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 8.dp),
            contentAlignment = Alignment.Center
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                if (dotColor != null) {
                    Box(
                        modifier = Modifier
                            .size(5.dp)
                            .clip(CircleShape)
                            .background(dotColor)
                    )
                }
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium.copy(
                        fontSize = 12.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                    ),
                    color = if (selected) ClawColors.TextPrimary else ClawColors.TextSecondary,
                    maxLines = 1,
                    softWrap = false
                )
            }
        }
        Box(
            modifier = Modifier
                .width(22.dp)
                .height(2.dp)
                .background(
                    color = if (selected) indicatorColor else Color.Transparent,
                    shape = RoundedCornerShape(topStart = 2.dp, topEnd = 2.dp)
                )
        )
    }
}
