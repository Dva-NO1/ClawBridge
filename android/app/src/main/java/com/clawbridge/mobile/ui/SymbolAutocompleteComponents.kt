package com.clawbridge.mobile.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.clawbridge.mobile.data.SymbolManifestState

enum class SymbolTriggerKind(val symbol: Char, val headerTitle: String) {
    COMMAND('/', "内置命令"),
    SKILL('$', "已安装 Skill"),
    FILE('@', "工作区文件"),
}

data class ActiveSymbolTrigger(
    val kind: SymbolTriggerKind,
    val tokenStart: Int,
    val cursorIndex: Int,
    val query: String,
) {
    val signature: String
        get() = "$tokenStart:${kind.symbol}:$query"
}

data class SymbolSuggestionUi(
    val kind: SymbolTriggerKind,
    val displayTitle: String,
    val subtitle: String,
    val insertToken: String,
)

/**
 * Detects an active `/`, `$`, or `@` token immediately preceding [cursorIndex] when placed at
 * start-of-input, start-of-line, or right after whitespace.
 */
fun detectActiveSymbolTrigger(text: String, cursorIndex: Int): ActiveSymbolTrigger? {
    if (text.isEmpty()) return null
    val cursor = cursorIndex.coerceIn(0, text.length)
    if (cursor <= 0) return null

    var i = cursor - 1
    while (i >= 0 && !text[i].isWhitespace()) {
        i--
    }
    val tokenStart = i + 1
    if (tokenStart >= cursor) return null
    if (tokenStart > 0 && !text[tokenStart - 1].isWhitespace()) return null

    val kind = when (text[tokenStart]) {
        '/' -> SymbolTriggerKind.COMMAND
        '$' -> SymbolTriggerKind.SKILL
        '@' -> SymbolTriggerKind.FILE
        else -> return null
    }
    val query = text.substring(tokenStart + 1, cursor)
    return ActiveSymbolTrigger(
        kind = kind,
        tokenStart = tokenStart,
        cursorIndex = cursor,
        query = query,
    )
}

/**
 * Filters desktop manifest candidates in real time by prefix.
 */
fun filterSymbolSuggestions(
    trigger: ActiveSymbolTrigger,
    manifest: SymbolManifestState,
    maxFileItems: Int = 80,
): List<SymbolSuggestionUi> {
    val q = trigger.query.trim()
    return when (trigger.kind) {
        SymbolTriggerKind.COMMAND -> {
            manifest.commands
                .filter { q.isEmpty() || it.name.startsWith(q, ignoreCase = true) }
                .map { item ->
                    SymbolSuggestionUi(
                        kind = SymbolTriggerKind.COMMAND,
                        displayTitle = "/${item.name}",
                        subtitle = item.description,
                        insertToken = "/${item.name}",
                    )
                }
        }

        SymbolTriggerKind.SKILL -> {
            manifest.skills
                .filter { q.isEmpty() || it.name.startsWith(q, ignoreCase = true) }
                .map { item ->
                    SymbolSuggestionUi(
                        kind = SymbolTriggerKind.SKILL,
                        displayTitle = "$${item.name}",
                        subtitle = item.description,
                        insertToken = "$${item.name}",
                    )
                }
        }

        SymbolTriggerKind.FILE -> {
            val normalized = manifest.files.mapNotNull { raw ->
                raw.trim().replace('\\', '/').trimStart('/').takeIf { it.isNotEmpty() }
            }
            val matchedPaths = if (q.isEmpty()) {
                normalized.take(maxFileItems)
            } else {
                val qNorm = q.replace('\\', '/').trimStart('/')
                val seen = LinkedHashSet<String>()
                // 1. Direct relative-path prefix match
                for (p in normalized) {
                    if (p.startsWith(qNorm, ignoreCase = true)) {
                        seen.add(p)
                        if (seen.size >= maxFileItems) break
                    }
                }
                // 2. File basename prefix match (when user types filename directly after @)
                if (seen.size < maxFileItems && !qNorm.contains('/')) {
                    for (p in normalized) {
                        val base = p.substringAfterLast('/')
                        if (base.startsWith(qNorm, ignoreCase = true)) {
                            seen.add(p)
                            if (seen.size >= maxFileItems) break
                        }
                    }
                }
                seen.toList()
            }
            matchedPaths.map { relPath ->
                SymbolSuggestionUi(
                    kind = SymbolTriggerKind.FILE,
                    displayTitle = relPath,
                    subtitle = "",
                    insertToken = "@$relPath",
                )
            }
        }
    }
}

/**
 * Inserts [suggestion.insertToken] + a trailing space at [trigger.tokenStart .. trigger.cursorIndex]
 * and places the cursor immediately after the trailing space so consecutive tokens (e.g. `/swarm /goal `)
 * can be selected seamlessly without closing the keyboard.
 */
fun applySymbolSuggestion(
    current: TextFieldValue,
    trigger: ActiveSymbolTrigger,
    suggestion: SymbolSuggestionUi,
): TextFieldValue {
    val text = current.text
    val start = trigger.tokenStart.coerceIn(0, text.length)
    val end = trigger.cursorIndex.coerceIn(start, text.length)
    val before = text.substring(0, start)
    val after = text.substring(end)
    val cleanAfter = if (after.startsWith(' ')) after.substring(1) else after
    val inserted = "${suggestion.insertToken} "
    val nextText = before + inserted + cleanAfter
    val nextCursor = before.length + inserted.length
    return TextFieldValue(
        text = nextText,
        selection = TextRange(nextCursor),
    )
}

@Composable
internal fun SymbolAutocompletePopupBar(
    trigger: ActiveSymbolTrigger,
    suggestions: List<SymbolSuggestionUi>,
    fromCache: Boolean,
    isDefaultFallback: Boolean,
    desktopOnline: Boolean,
    onSelectSuggestion: (SymbolSuggestionUi) -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val accentColor = when (trigger.kind) {
        SymbolTriggerKind.COMMAND -> ClawColors.Accent
        SymbolTriggerKind.SKILL -> ClawColors.BadgeCodexText
        SymbolTriggerKind.FILE -> ClawColors.BadgeDshText
    }
    val headerIcon = when (trigger.kind) {
        SymbolTriggerKind.COMMAND -> Icons.Rounded.Terminal
        SymbolTriggerKind.SKILL -> Icons.Rounded.AutoAwesome
        SymbolTriggerKind.FILE -> Icons.Rounded.Description
    }

    Surface(
        color = ClawColors.SurfaceElevated,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, ClawColors.AccentBorder),
        shadowElevation = 6.dp,
        modifier = modifier
            .fillMaxWidth()
            .testTag("symbol_autocomplete_popup")
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            // Compact header bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(ClawColors.Surface)
                    .padding(start = 12.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(
                        imageVector = headerIcon,
                        contentDescription = null,
                        tint = accentColor,
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = "${trigger.kind.symbol} ${trigger.kind.headerTitle}",
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                    )
                    if (trigger.query.isNotBlank()) {
                        Text(
                            text = "· 匹配 \"${trigger.query}\"",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = accentColor,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (!desktopOnline || fromCache || isDefaultFallback) {
                        val sourceHint = when {
                            isDefaultFallback -> "默认兜底"
                            !desktopOnline -> "离线缓存"
                            else -> "本地缓存"
                        }
                        Text(
                            text = "($sourceHint)",
                            style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                            color = ClawColors.TextMuted,
                            maxLines = 1,
                        )
                    }
                }

                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = "${suggestions.size} 项",
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = ClawColors.TextMuted,
                    )
                    Spacer(Modifier.width(2.dp))
                    IconButton(
                        onClick = onDismiss,
                        modifier = Modifier
                            .size(24.dp)
                            .testTag("symbol_autocomplete_close")
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "关闭候选栏",
                            tint = ClawColors.TextSecondary,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }
            }

            HorizontalDivider(color = ClawColors.Border, thickness = 1.dp)

            if (suggestions.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 14.dp)
                        .testTag("symbol_autocomplete_empty"),
                    contentAlignment = Alignment.CenterStart
                ) {
                    Text(
                        text = "无匹配",
                        style = MaterialTheme.typography.bodySmall,
                        color = ClawColors.TextMuted
                    )
                }
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 196.dp)
                        .testTag("symbol_autocomplete_list"),
                    contentPadding = PaddingValues(vertical = 2.dp)
                ) {
                    itemsIndexed(
                        items = suggestions,
                        key = { idx, item -> "${item.insertToken}-$idx" }
                    ) { index, item ->
                        SymbolCandidateRow(
                            item = item,
                            accentColor = accentColor,
                            onClick = { onSelectSuggestion(item) }
                        )
                        if (index < suggestions.lastIndex) {
                            HorizontalDivider(
                                color = ClawColors.Border.copy(alpha = 0.45f),
                                thickness = 0.5.dp,
                                modifier = Modifier.padding(horizontal = 12.dp)
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SymbolCandidateRow(
    item: SymbolSuggestionUi,
    accentColor: androidx.compose.ui.graphics.Color,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(6.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 9.dp)
            .testTag("symbol_candidate_${item.insertToken}"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (item.kind == SymbolTriggerKind.FILE) {
            Text(
                text = "@",
                style = MaterialTheme.typography.labelMedium.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                ),
                color = accentColor,
            )
            Text(
                text = item.displayTitle,
                style = MaterialTheme.typography.bodySmall.copy(
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.5.sp,
                ),
                color = ClawColors.TextPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
        } else {
            Text(
                text = item.displayTitle,
                style = MaterialTheme.typography.labelLarge.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 13.sp,
                ),
                color = accentColor,
                maxLines = 1,
                softWrap = false,
            )
            if (item.subtitle.isNotBlank()) {
                Text(
                    text = item.subtitle,
                    style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp),
                    color = ClawColors.TextSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
        }
    }
}
