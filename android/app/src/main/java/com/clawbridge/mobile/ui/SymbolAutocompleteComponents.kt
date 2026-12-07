package com.clawbridge.mobile.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material.icons.rounded.WarningAmber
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

enum class StructuredTokenKind {
    COMMAND,
    UNSUPPORTED_COMMAND,
    SKILL,
    FILE,
}

data class StructuredTokenUi(
    val kind: StructuredTokenKind,
    val displayToken: String,
    val rawToken: String,
    val rawRange: IntRange,
)

data class ParsedStructuredMessageUi(
    val tokens: List<StructuredTokenUi>,
    val executableCommands: List<String>,
    val bubbleCommandBadges: List<StructuredTokenUi>,
    val remainingBody: String,
)

val KNOWN_SERVER_SLASH_COMMANDS: Set<String> = setOf(
    "swarm",
    "goal",
    "plan",
    "grill-me",
    "boost",
    "teamwork",
    "learn",
    "compact",
    "schedule",
    "browser",
    "automation",
    "plugin",
)

val UNSUPPORTED_UI_ONLY_COMMANDS: Set<String> = setOf(
    "usage",
    "mcp",
    "skills",
    "feedback",
    "btw",
    "help",
)

private val SLASH_IDENT_REGEX = Regex("^[A-Za-z][A-Za-z0-9_-]{0,63}$")
private val SKILL_IDENT_REGEX = Regex("^[a-z][a-z0-9_-]{1,63}$")
private val BRACKET_AT_PATH_REGEX = Regex("""@\[([^\]]+)\]""")

private fun computeCodeSpanMask(text: String): BooleanArray {
    val mask = BooleanArray(text.length)
    var i = 0
    while (i < text.length) {
        if (i + 2 < text.length && text[i] == '`' && text[i + 1] == '`' && text[i + 2] == '`') {
            val start = i
            var end = text.indexOf("```", start + 3)
            end = if (end < 0) text.length else (end + 3)
            for (k in start until end) mask[k] = true
            i = end
        } else if (text[i] == '`') {
            val start = i
            var j = start + 1
            while (j < text.length && text[j] != '`' && text[j] != '\n') {
                j++
            }
            if (j < text.length && text[j] == '`') {
                for (k in start..j) mask[k] = true
                i = j + 1
            } else {
                i++
            }
        } else {
            i++
        }
    }
    return mask
}

private fun isPathChar(c: Char): Boolean {
    return c.isLetterOrDigit() ||
        c == '_' || c == '-' || c == '.' || c == '/' || c == '\\' ||
        c in '\u4e00'..'\u9fa5'
}

private fun relativizeWorkspaceMention(rawPath: String, workspacePath: String): String {
    var clean = rawPath.trim().replace('\\', '/')
    val wsNorm = workspacePath.trim().replace('\\', '/').trimEnd('/')
    if (wsNorm.isNotEmpty() && clean.startsWith("$wsNorm/", ignoreCase = true)) {
        clean = clean.substring(wsNorm.length + 1)
    }
    clean = clean.removePrefix("./")
    return clean
}

/**
 * Strict leading-prefix parser for `/command` and `$skill` tokens (index-0 whitespace-delimited chain),
 * plus non-code `@file` / `@[path]` workspace mentions.
 *
 * Mid-sentence `/swarm` or `/goal` NEVER triggers command chips or badges.
 * Desktop-UI/CLI-only commands (`/usage`, `/mcp`, `/skills`, `/feedback`, `/btw`, `/help`) are marked
 * as [StructuredTokenKind.UNSUPPORTED_COMMAND] for warning feedback in the composer and excluded from
 * [ParsedStructuredMessageUi.executableCommands] and [ParsedStructuredMessageUi.bubbleCommandBadges].
 */
fun parseStructuredMessageTokens(
    text: String,
    serverCommands: List<String> = emptyList(),
    manifest: SymbolManifestState? = null,
): ParsedStructuredMessageUi {
    if (text.isEmpty() && serverCommands.isEmpty()) {
        return ParsedStructuredMessageUi(
            tokens = emptyList(),
            executableCommands = emptyList(),
            bubbleCommandBadges = emptyList(),
            remainingBody = "",
        )
    }

    val normalizedServerCmds = serverCommands.mapNotNull { raw ->
        val t = raw.trim()
        when {
            t.isEmpty() -> null
            t.startsWith("/") || t.startsWith("$") -> t
            else -> "/$t"
        }
    }
    val serverCmdNamesLower = normalizedServerCmds
        .map { it.removePrefix("/").removePrefix("$").lowercase() }
        .filter { it !in UNSUPPORTED_UI_ONLY_COMMANDS }
        .toSet()

    val manifestCmdNamesLower = manifest?.commands
        ?.map { it.name.lowercase() }
        ?.toSet()
        .orEmpty()
    val manifestSkillNamesLower = manifest?.skills
        ?.map { it.name.lowercase() }
        ?.toSet()
        .orEmpty()
    val manifestFilesNorm = manifest?.files
        ?.mapNotNull { it.trim().replace('\\', '/').trimStart('/').takeIf { p -> p.isNotEmpty() } }
        ?.toSet()
        .orEmpty()
    val manifestTopDirsLower = manifestFilesNorm
        .mapNotNull { p -> p.substringBefore('/', "").takeIf { it.isNotEmpty() }?.lowercase() }
        .toSet()
    val wsPath = manifest?.workspacePath.orEmpty()

    // Phase 1: Strict index-0 leading whitespace-delimited command/skill chain
    val leadingTokens = mutableListOf<StructuredTokenUi>()
    var scanPos = 0
    while (scanPos < text.length && (text[scanPos] == ' ' || text[scanPos] == '\t')) {
        scanPos++
    }
    var executablePrefixCutOffset = 0
    var allLeadingSoFarExecutable = true

    while (scanPos < text.length) {
        val tokenStart = scanPos
        var tokenEnd = tokenStart
        while (tokenEnd < text.length && !text[tokenEnd].isWhitespace()) {
            tokenEnd++
        }
        if (tokenEnd <= tokenStart) break
        val rawToken = text.substring(tokenStart, tokenEnd)
        val atVeryEndWithoutSpace = (tokenEnd == text.length)

        var matchedKind: StructuredTokenKind? = null
        var displayToken: String = rawToken

        if (rawToken.startsWith("/") && !rawToken.startsWith("//") && rawToken.length >= 2) {
            val name = rawToken.substring(1)
            if (SLASH_IDENT_REGEX.matches(name)) {
                val lower = name.lowercase()
                val isUnsupported = lower in UNSUPPORTED_UI_ONLY_COMMANDS
                val isKnown = lower in KNOWN_SERVER_SLASH_COMMANDS ||
                    lower in serverCmdNamesLower ||
                    (lower in manifestCmdNamesLower && !isUnsupported) ||
                    lower in manifestSkillNamesLower
                val allowCustom = if (manifest != null && atVeryEndWithoutSpace) {
                    false
                } else {
                    name.length >= 2
                }
                if (isUnsupported) {
                    matchedKind = StructuredTokenKind.UNSUPPORTED_COMMAND
                    displayToken = "/$lower"
                } else if (isKnown || allowCustom) {
                    matchedKind = StructuredTokenKind.COMMAND
                    displayToken = "/$name"
                }
            }
        } else if (rawToken.startsWith("$") && rawToken.length >= 2) {
            val name = rawToken.substring(1)
            val lower = name.lowercase()
            val isKnownSkill = lower in manifestSkillNamesLower || lower in serverCmdNamesLower
            val allowSkill = if (manifest != null && manifest.skills.isNotEmpty() && atVeryEndWithoutSpace) {
                false
            } else {
                SKILL_IDENT_REGEX.matches(name)
            }
            if (isKnownSkill || allowSkill) {
                matchedKind = StructuredTokenKind.SKILL
                displayToken = "$$name"
            }
        }

        if (matchedKind == null) {
            break
        }

        leadingTokens += StructuredTokenUi(
            kind = matchedKind,
            displayToken = displayToken,
            rawToken = rawToken,
            rawRange = tokenStart until tokenEnd,
        )

        var afterHorizWs = tokenEnd
        while (afterHorizWs < text.length && (text[afterHorizWs] == ' ' || text[afterHorizWs] == '\t')) {
            afterHorizWs++
        }
        val cutCandidate = if (afterHorizWs < text.length && (text[afterHorizWs] == '\n' || text[afterHorizWs] == '\r')) {
            if (text[afterHorizWs] == '\r' && afterHorizWs + 1 < text.length && text[afterHorizWs + 1] == '\n') {
                afterHorizWs + 2
            } else {
                afterHorizWs + 1
            }
        } else {
            afterHorizWs
        }

        if (matchedKind == StructuredTokenKind.COMMAND || matchedKind == StructuredTokenKind.SKILL) {
            if (allLeadingSoFarExecutable) {
                executablePrefixCutOffset = cutCandidate
            }
        } else {
            allLeadingSoFarExecutable = false
        }

        var nextScan = tokenEnd
        while (nextScan < text.length && text[nextScan].isWhitespace()) {
            nextScan++
        }
        scanPos = nextScan
    }

    // Phase 2: Outside code spans, detect @file and @[path] mentions
    val codeMask = computeCodeSpanMask(text)
    val fileTokens = mutableListOf<StructuredTokenUi>()
    var idx = 0
    while (idx < text.length) {
        if (codeMask[idx] || text[idx] != '@') {
            idx++
            continue
        }
        if (idx > 0 && !text[idx - 1].isWhitespace()) {
            idx++
            continue
        }
        if (idx + 1 < text.length && text[idx + 1] == '[') {
            val closeIdx = text.indexOf(']', idx + 2)
            if (closeIdx > idx + 2 && !(idx..closeIdx).any { codeMask[it] }) {
                val inner = text.substring(idx + 2, closeIdx).trim()
                val rel = relativizeWorkspaceMention(inner, wsPath)
                if (rel.isNotEmpty()) {
                    fileTokens += StructuredTokenUi(
                        kind = StructuredTokenKind.FILE,
                        displayToken = "@$rel",
                        rawToken = text.substring(idx, closeIdx + 1),
                        rawRange = idx..closeIdx,
                    )
                }
                idx = closeIdx + 1
                continue
            }
        }
        var end = idx + 1
        while (end < text.length && !codeMask[end] && isPathChar(text[end])) {
            end++
        }
        // Trim trailing sentence dot (e.g. "@README.md.") without stripping file extensions
        while (end > idx + 1 && text[end - 1] == '.') {
            end--
        }
        if (end > idx + 2) {
            val rawPath = text.substring(idx + 1, end)
            val normPath = relativizeWorkspaceMention(rawPath, wsPath)
            val hasSlash = '/' in normPath
            val ext = normPath.substringAfterLast('.', "")
            val hasExtension = '.' in normPath && ext.length in 1..12 && '/' !in ext
            val inManifest = manifestFilesNorm.any { it.equals(normPath, ignoreCase = true) } ||
                normPath.lowercase() in manifestTopDirsLower
            val atEndTyping = (end == text.length && manifest != null && manifestFilesNorm.isNotEmpty())
            val validFileMention = if (atEndTyping) {
                inManifest || hasExtension || rawPath.endsWith('/') || rawPath.endsWith('\\')
            } else {
                hasSlash || hasExtension || inManifest
            }
            if (validFileMention && normPath.isNotEmpty()) {
                fileTokens += StructuredTokenUi(
                    kind = StructuredTokenKind.FILE,
                    displayToken = "@$normPath",
                    rawToken = text.substring(idx, end),
                    rawRange = idx until end,
                )
            }
        }
        idx = end.coerceAtLeast(idx + 1)
    }

    val allTokens = (leadingTokens + fileTokens).sortedBy { it.rawRange.first }

    // Phase 3: Deduplicated executable command list & bubble badges in first-seen order
    val badgeByCanonical = LinkedHashMap<String, StructuredTokenUi>()
    for (tok in leadingTokens) {
        if (tok.kind == StructuredTokenKind.COMMAND || tok.kind == StructuredTokenKind.SKILL) {
            val canonical = tok.displayToken.removePrefix("/").removePrefix("$").lowercase()
            badgeByCanonical.putIfAbsent(canonical, tok)
        }
    }
    for (srvCmd in normalizedServerCmds) {
        val canonical = srvCmd.removePrefix("/").removePrefix("$").lowercase()
        if (canonical.isNotEmpty() && canonical !in UNSUPPORTED_UI_ONLY_COMMANDS && canonical !in badgeByCanonical) {
            val kind = if (
                srvCmd.startsWith("$") ||
                (canonical in manifestSkillNamesLower && canonical !in KNOWN_SERVER_SLASH_COMMANDS)
            ) {
                StructuredTokenKind.SKILL
            } else {
                StructuredTokenKind.COMMAND
            }
            badgeByCanonical[canonical] = StructuredTokenUi(
                kind = kind,
                displayToken = srvCmd,
                rawToken = srvCmd,
                rawRange = 0..-1,
            )
        }
    }

    val bubbleBadges = badgeByCanonical.values.toList()
    val executableCommands = bubbleBadges.map { it.displayToken }

    val slicedBody = if (bubbleBadges.isNotEmpty() && executablePrefixCutOffset in 1..text.length) {
        text.substring(executablePrefixCutOffset)
    } else if (bubbleBadges.isNotEmpty() && executablePrefixCutOffset == 0) {
        text
    } else {
        text
    }

    val normalizedBody = BRACKET_AT_PATH_REGEX.replace(slicedBody) { m ->
        val rel = relativizeWorkspaceMention(m.groupValues[1], wsPath)
        if (rel.isNotEmpty()) "@$rel" else m.value
    }.trim()

    return ParsedStructuredMessageUi(
        tokens = allTokens,
        executableCommands = executableCommands,
        bubbleCommandBadges = bubbleBadges,
        remainingBody = normalizedBody,
    )
}

/**
 * Removes [token] (plus adjacent single separating space) from [current] while keeping cursor selection valid.
 */
fun removeStructuredTokenFromDraft(
    current: TextFieldValue,
    token: StructuredTokenUi,
): TextFieldValue {
    val text = current.text
    if (text.isEmpty() || token.rawRange.isEmpty()) return current
    val start = token.rawRange.first.coerceIn(0, text.length)
    val endExclusive = (token.rawRange.last + 1).coerceIn(start, text.length)

    var deleteStart = start
    var deleteEnd = endExclusive

    // Prefer consuming trailing horizontal spaces after the removed token;
    // if none exist (token is at end of draft), consume preceding horizontal spaces instead.
    if (deleteEnd < text.length && (text[deleteEnd] == ' ' || text[deleteEnd] == '\t')) {
        while (deleteEnd < text.length && (text[deleteEnd] == ' ' || text[deleteEnd] == '\t')) {
            deleteEnd++
        }
    } else {
        while (deleteStart > 0 && (text[deleteStart - 1] == ' ' || text[deleteStart - 1] == '\t')) {
            deleteStart--
        }
    }

    val nextText = text.removeRange(deleteStart, deleteEnd)
    val oldCursor = current.selection.end.coerceIn(0, text.length)
    val nextCursor = when {
        oldCursor <= deleteStart -> oldCursor
        oldCursor >= deleteEnd -> oldCursor - (deleteEnd - deleteStart)
        else -> deleteStart
    }.coerceIn(0, nextText.length)

    return TextFieldValue(
        text = nextText,
        selection = TextRange(nextCursor),
    )
}

/**
 * Canonicalizes a user prompt so optimistic mobile bubbles (`$skill @path`) deterministically match
 * Antigravity Hub transcript echoes (`/skill @[path]` or `/skill @[absWorkspacePath]`).
 */
fun normalizePromptForOptimisticMatch(
    rawText: String,
    workspacePath: String = "",
): String {
    val trimmed = rawText.replace("\r\n", "\n").trim()
    if (trimmed.isEmpty()) return ""

    // 1. Normalize bracketed @[path] -> @relPath
    val unbracketed = BRACKET_AT_PATH_REGEX.replace(trimmed) { m ->
        val rel = relativizeWorkspaceMention(m.groupValues[1], workspacePath)
        if (rel.isNotEmpty()) "@$rel" else m.value
    }

    // 2. Normalize leading /command and $skill chain ($skill <-> /skill, lowercase, deduplicated)
    val leadingCanonical = LinkedHashSet<String>()
    var pos = 0
    var bodyStart = 0
    while (pos < unbracketed.length) {
        val tokStart = pos
        var tokEnd = tokStart
        while (tokEnd < unbracketed.length && !unbracketed[tokEnd].isWhitespace()) {
            tokEnd++
        }
        if (tokEnd <= tokStart) break
        val tok = unbracketed.substring(tokStart, tokEnd)
        val isCmd = tok.startsWith("/") && !tok.startsWith("//") && tok.length >= 2 &&
            SLASH_IDENT_REGEX.matches(tok.substring(1)) &&
            tok.substring(1).lowercase() !in UNSUPPORTED_UI_ONLY_COMMANDS
        val isSkill = tok.startsWith("$") && tok.length >= 2 &&
            SLASH_IDENT_REGEX.matches(tok.substring(1))

        if (!isCmd && !isSkill) {
            break
        }
        leadingCanonical.add("/${tok.substring(1).lowercase()}")
        var nextPos = tokEnd
        while (nextPos < unbracketed.length && unbracketed[nextPos].isWhitespace()) {
            nextPos++
        }
        bodyStart = nextPos
        pos = nextPos
    }

    // 3. Normalize backslashes in standalone @rel\path tokens inside remaining body
    val bodyPart = unbracketed.substring(bodyStart).trim().replace(
        Regex("""(^|(?<=\s))@([A-Za-z0-9_./\\-\u4e00-\u9fa5]+)""")
    ) { m ->
        val rel = relativizeWorkspaceMention(m.groupValues[2], workspacePath)
        "@$rel"
    }

    val prefixPart = leadingCanonical.joinToString(" ")
    return when {
        prefixPart.isEmpty() -> bodyPart
        bodyPart.isEmpty() -> prefixPart
        else -> "$prefixPart $bodyPart"
    }
}

@Composable
internal fun ComposerStructuredTokensRow(
    tokens: List<StructuredTokenUi>,
    onRemoveToken: (StructuredTokenUi) -> Unit,
    modifier: Modifier = Modifier,
) {
    if (tokens.isEmpty()) return
    val seenDisplayTokens = HashSet<String>()

    Row(
        modifier = modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .testTag("composer_structured_chips_row"),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        tokens.forEachIndexed { idx, token ->
            val isFirstOccurrence = seenDisplayTokens.add(token.displayToken)
            val tagSuffix = if (isFirstOccurrence) token.displayToken else "${token.displayToken}_$idx"
            val cmdNameLower = token.displayToken.removePrefix("/").removePrefix("$").lowercase()

            val bgColor: androidx.compose.ui.graphics.Color
            val borderColor: androidx.compose.ui.graphics.Color
            val fgColor: androidx.compose.ui.graphics.Color
            val icon = when (token.kind) {
                StructuredTokenKind.COMMAND -> when (cmdNameLower) {
                    "swarm" -> Icons.Rounded.Bolt
                    "goal" -> Icons.Rounded.Flag
                    else -> Icons.Rounded.Terminal
                }
                StructuredTokenKind.UNSUPPORTED_COMMAND -> Icons.Rounded.WarningAmber
                StructuredTokenKind.SKILL -> Icons.Rounded.AutoAwesome
                StructuredTokenKind.FILE -> Icons.Rounded.Description
            }
            val categoryLabel: String? = when (token.kind) {
                StructuredTokenKind.COMMAND -> "命令"
                StructuredTokenKind.UNSUPPORTED_COMMAND -> "仅桌面端"
                StructuredTokenKind.SKILL -> null
                StructuredTokenKind.FILE -> null
            }

            when (token.kind) {
                StructuredTokenKind.COMMAND -> {
                    if (cmdNameLower == "swarm") {
                        bgColor = ClawColors.PrimarySoft
                        borderColor = ClawColors.PrimaryBorder
                        fgColor = ClawColors.Primary
                    } else {
                        bgColor = ClawColors.AccentSoft
                        borderColor = ClawColors.AccentBorder
                        fgColor = ClawColors.Accent
                    }
                }
                StructuredTokenKind.UNSUPPORTED_COMMAND -> {
                    bgColor = ClawColors.WarningBg
                    borderColor = ClawColors.WarningBorder
                    fgColor = ClawColors.Warning
                }
                StructuredTokenKind.SKILL -> {
                    bgColor = ClawColors.BadgeCodexBg
                    borderColor = ClawColors.BadgeCodexBorder
                    fgColor = ClawColors.BadgeCodexText
                }
                StructuredTokenKind.FILE -> {
                    bgColor = ClawColors.BadgeDshBg
                    borderColor = ClawColors.BadgeDshBorder
                    fgColor = ClawColors.BadgeDshText
                }
            }

            Surface(
                color = bgColor,
                contentColor = fgColor,
                shape = RoundedCornerShape(8.dp),
                border = BorderStroke(1.dp, borderColor),
                modifier = Modifier
                    .heightIn(min = 26.dp)
                    .testTag("composer_chip_$tagSuffix")
            ) {
                Row(
                    modifier = Modifier.padding(start = 8.dp, end = 4.dp, top = 3.dp, bottom = 3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = fgColor,
                        modifier = Modifier.size(13.dp)
                    )
                    if (categoryLabel != null) {
                        Text(
                            text = categoryLabel,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.SemiBold,
                            ),
                            color = fgColor.copy(alpha = 0.88f),
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                    Text(
                        text = token.displayToken,
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 12.sp,
                        ),
                        color = fgColor,
                        maxLines = 1,
                        softWrap = false,
                    )
                    Box(
                        modifier = Modifier
                            .size(18.dp)
                            .clip(CircleShape)
                            .clickable { onRemoveToken(token) }
                            .testTag("composer_chip_remove_$tagSuffix"),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "移除 ${token.displayToken}",
                            tint = fgColor.copy(alpha = 0.85f),
                            modifier = Modifier.size(11.dp)
                        )
                    }
                }
            }
        }
    }
}
