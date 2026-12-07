package com.clawbridge.mobile.ui

import android.graphics.BitmapFactory
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.LiveHelp
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.AttachFile
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Inventory2
import androidx.compose.material.icons.rounded.KeyboardDoubleArrowDown
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.RocketLaunch
import androidx.compose.material.icons.rounded.SmartToy
import androidx.compose.material.icons.rounded.Summarize
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material.icons.rounded.Upload
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.clawbridge.mobile.data.ActionFeedbackState
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.ArtifactItemUi
import com.clawbridge.mobile.data.ArtifactPreviewState
import com.clawbridge.mobile.data.ChatMessageUi
import com.clawbridge.mobile.data.DownloadStatusState
import com.clawbridge.mobile.data.ModelOptionUi
import com.clawbridge.mobile.data.PendingApprovalUi
import com.clawbridge.mobile.data.PendingQuestionUi
import com.clawbridge.mobile.data.QuestionAnswerItemUi
import com.clawbridge.mobile.data.QuestionItemUi
import com.clawbridge.mobile.data.QuestionOptionUi
import com.clawbridge.mobile.data.SessionDetailState
import com.clawbridge.mobile.data.SessionMetricsState
import com.clawbridge.mobile.data.SettingsStore
import com.clawbridge.mobile.data.StagedAttachmentUi
import com.clawbridge.mobile.data.SubagentUi
import com.clawbridge.mobile.data.SymbolManifestState
import com.clawbridge.mobile.data.UploadStatusState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class, FlowPreview::class)
@Composable
fun SessionDetailScreen(
    detail: SessionDetailState,
    metrics: SessionMetricsState? = null,
    symbolManifest: SymbolManifestState = SymbolManifestState(),
    initialMetricsExpanded: Boolean = false,
    appSettings: AppSettings,
    settingsStore: SettingsStore?,
    desktopOnline: Boolean,
    sessionApprovals: List<PendingApprovalUi>,
    actionFeedback: ActionFeedbackState,
    previewState: ArtifactPreviewState?,
    downloadStatus: DownloadStatusState,
    uploadStatus: UploadStatusState,
    onBack: () -> Unit,
    onRefresh: () -> Unit,
    onSelectModel: (ModelOptionUi) -> Unit,
    onRefreshModels: () -> Unit,
    onSendChat: (String) -> Unit,
    onSendQuickCommand: (String, String) -> Unit,
    onInspectUri: (Uri) -> StagedAttachmentUi?,
    onUploadAttachment: (StagedAttachmentUi, Boolean, String) -> Unit,
    onClearUploadBanner: () -> Unit,
    onRespondApproval: (PendingApprovalUi, String, Boolean) -> Unit,
    onAnswerQuestion: (String, Int, List<Int>, String, List<QuestionAnswerItemUi>) -> Unit = { _, _, _, _, _ -> },
    onClearActionFeedback: () -> Unit,
    onPreviewArtifact: (ArtifactItemUi) -> Unit,
    onDismissPreview: () -> Unit,
    onDownloadArtifact: (String, String) -> Unit,
    onDirectFileDownload: (String, String) -> Unit,
    onClearDownloadBanner: () -> Unit,
    onOpenDownloadedUri: (String, String?) -> Unit,
    isDarkMode: Boolean = ClawColors.isDark,
    onToggleDarkMode: () -> Unit = {},
    initialStartAtTop: Boolean = false,
) {
    BackHandler(onBack = onBack)

    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    var subTab by rememberSaveable { mutableIntStateOf(0) }
    var draftFieldValue by remember(detail.session.id) {
        val initDraft = settingsStore?.getSessionDraft(detail.session.id).orEmpty()
        mutableStateOf(TextFieldValue(text = initDraft, selection = TextRange(initDraft.length)))
    }
    val draftMessage = draftFieldValue.text
    val latestDraft by rememberUpdatedState(draftMessage)
    val inputFocusRequester = remember { FocusRequester() }
    var dismissedTriggerSignature by remember(detail.session.id) { mutableStateOf<String?>(null) }
    val rawSymbolTrigger = remember(draftFieldValue.text, draftFieldValue.selection) {
        detectActiveSymbolTrigger(draftFieldValue.text, draftFieldValue.selection.end)
    }
    LaunchedEffect(rawSymbolTrigger) {
        if (rawSymbolTrigger == null) {
            dismissedTriggerSignature = null
        }
    }
    val activeSymbolTrigger = rawSymbolTrigger?.takeIf { it.signature != dismissedTriggerSignature }
    val symbolSuggestions = remember(activeSymbolTrigger, symbolManifest) {
        if (activeSymbolTrigger == null) emptyList()
        else filterSymbolSuggestions(activeSymbolTrigger, symbolManifest)
    }
    BackHandler(enabled = activeSymbolTrigger != null) {
        dismissedTriggerSignature = activeSymbolTrigger?.signature
    }
    var showModelPicker by remember { mutableStateOf(false) }
    var stagedAttachment by remember(detail.session.id) { mutableStateOf<StagedAttachmentUi?>(null) }
    var freeCopyDialogText by remember { mutableStateOf<String?>(null) }
    val listState = rememberLazyListState()

    val pickImageLauncher = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            val meta = onInspectUri(uri)
            if (meta != null) stagedAttachment = meta.copy(isImage = true)
        }
    }

    val pickFileLauncher = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            val meta = onInspectUri(uri)
            if (meta != null) stagedAttachment = meta
        }
    }

    fun copyTextWithToast(textToCopy: String, label: String = "已复制到剪贴板") {
        if (textToCopy.isBlank()) return
        clipboard.setText(AnnotatedString(textToCopy))
        Toast.makeText(context, label, Toast.LENGTH_SHORT).show()
    }

    var pendingPinGate by remember { mutableStateOf<Triple<String, String, () -> Unit>?>(null) }

    // ─── Last-Seen Reading Position Restoration & Persistence ────────────────
    var initialScrollRestored by remember(detail.session.id) { mutableStateOf(false) }
    var lastAutoScrolledQuestionId by remember(detail.session.id) { mutableStateOf<String?>(null) }
    val currentMessages by rememberUpdatedState(detail.messages)
    val currentPendingQuestion by rememberUpdatedState(detail.pendingQuestion)
    val streamContentCount = detail.messages.size + (if (detail.pendingQuestion != null) 1 else 0)

    fun jumpToCurrentConversation() {
        subTab = 0
        val targetCount = detail.messages.size + (if (detail.pendingQuestion != null) 1 else 0)
        if (targetCount <= 0) return
        settingsStore?.saveSessionScrollPosition(
            sessionId = detail.session.id,
            anchorMessageId = CHAT_STREAM_BOTTOM_ANCHOR_KEY,
            index = targetCount,
            offset = 0,
        )
        scope.launch {
            runCatching {
                listState.scrollToBottomAnchor(targetCount)
            }
        }
    }

    fun jumpToPendingQuestion() {
        subTab = 0
        val pq = detail.pendingQuestion ?: return
        val targetCount = detail.messages.size + 1
        settingsStore?.saveSessionScrollPosition(
            sessionId = detail.session.id,
            anchorMessageId = CHAT_STREAM_BOTTOM_ANCHOR_KEY,
            index = targetCount,
            offset = 0,
        )
        scope.launch {
            runCatching {
                listState.scrollToBottomAnchor(targetCount)
                val cardInfo = listState.layoutInfo.visibleItemsInfo.firstOrNull {
                    it.key == "pending_question_${pq.questionId}"
                }
                if (cardInfo == null || cardInfo.offset < 0) {
                    listState.scrollToItem(detail.messages.size, 0)
                }
            }
        }
    }

    LaunchedEffect(detail.session.id, streamContentCount > 0) {
        if (!initialScrollRestored && streamContentCount > 0) {
            runCatching {
                if (initialStartAtTop) {
                    listState.scrollToItem(0, 0)
                } else if (detail.pendingQuestion != null) {
                    val pq = detail.pendingQuestion
                    lastAutoScrolledQuestionId = pq.questionId
                    listState.scrollToBottomAnchor(streamContentCount)
                    val cardInfo = listState.layoutInfo.visibleItemsInfo.firstOrNull {
                        it.key == "pending_question_${pq.questionId}"
                    }
                    if (cardInfo == null || cardInfo.offset < 0) {
                        listState.scrollToItem(detail.messages.size, 0)
                    }
                } else {
                    val saved = settingsStore?.getSessionScrollPosition(detail.session.id)
                    if (saved != null && saved.anchorMessageId != CHAT_STREAM_BOTTOM_ANCHOR_KEY) {
                        val anchorIdx = detail.messages.indexOfFirst { it.id == saved.anchorMessageId }
                        if (anchorIdx >= 0) {
                            listState.scrollToItem(anchorIdx, saved.offset)
                        } else if (saved.index >= detail.messages.size) {
                            listState.scrollToBottomAnchor(streamContentCount)
                        } else {
                            val boundedIdx = saved.index.coerceIn(0, detail.messages.lastIndex)
                            listState.scrollToItem(boundedIdx, saved.offset)
                        }
                    } else {
                        listState.scrollToBottomAnchor(streamContentCount)
                    }
                }
            }
            initialScrollRestored = true
        }
    }

    LaunchedEffect(detail.pendingQuestion?.questionId, initialScrollRestored) {
        val pq = detail.pendingQuestion ?: return@LaunchedEffect
        if (!initialScrollRestored) return@LaunchedEffect
        if (lastAutoScrolledQuestionId != pq.questionId) {
            lastAutoScrolledQuestionId = pq.questionId
            if (!initialStartAtTop && subTab == 0) {
                val targetCount = detail.messages.size + 1
                runCatching {
                    listState.scrollToBottomAnchor(targetCount)
                    val cardInfo = listState.layoutInfo.visibleItemsInfo.firstOrNull {
                        it.key == "pending_question_${pq.questionId}"
                    }
                    if (cardInfo == null || cardInfo.offset < 0) {
                        listState.scrollToItem(detail.messages.size, 0)
                    }
                }
            }
        }
    }

    LaunchedEffect(detail.session.id, initialScrollRestored) {
        if (!initialScrollRestored || settingsStore == null) return@LaunchedEffect
        snapshotFlow {
            Triple(
                listState.firstVisibleItemIndex,
                listState.firstVisibleItemScrollOffset,
                listState.canScrollForward,
            )
        }
            .distinctUntilChanged()
            .debounce(180L)
            .collect { (idx, offset, canForward) ->
                val msgs = currentMessages
                val totalCount = msgs.size + (if (currentPendingQuestion != null) 1 else 0)
                if (msgs.isNotEmpty()) {
                    if (!canForward) {
                        settingsStore.saveSessionScrollPosition(
                            sessionId = detail.session.id,
                            anchorMessageId = CHAT_STREAM_BOTTOM_ANCHOR_KEY,
                            index = totalCount,
                            offset = 0
                        )
                    } else if (idx in msgs.indices) {
                        settingsStore.saveSessionScrollPosition(
                            sessionId = detail.session.id,
                            anchorMessageId = msgs[idx].id,
                            index = idx,
                            offset = offset
                        )
                    }
                }
            }
    }

    DisposableEffect(detail.session.id) {
        onDispose {
            settingsStore?.saveSessionDraft(detail.session.id, latestDraft)
            if (initialScrollRestored && settingsStore != null && currentMessages.isNotEmpty()) {
                val totalCount = currentMessages.size + (if (currentPendingQuestion != null) 1 else 0)
                if (!listState.canScrollForward) {
                    settingsStore.saveSessionScrollPosition(
                        sessionId = detail.session.id,
                        anchorMessageId = CHAT_STREAM_BOTTOM_ANCHOR_KEY,
                        index = totalCount,
                        offset = 0
                    )
                } else {
                    val idx = listState.firstVisibleItemIndex.coerceIn(0, currentMessages.lastIndex)
                    val offset = listState.firstVisibleItemScrollOffset
                    settingsStore.saveSessionScrollPosition(
                        sessionId = detail.session.id,
                        anchorMessageId = currentMessages[idx].id,
                        index = idx,
                        offset = offset
                    )
                }
            }
        }
    }

    val lastMsgKey = remember(detail.messages, detail.pendingQuestion?.questionId) {
        val last = detail.messages.lastOrNull()
        "${detail.messages.size}:${last?.id}:${last?.text?.length ?: 0}:${last?.status}:${detail.pendingQuestion?.questionId.orEmpty()}"
    }
    LaunchedEffect(lastMsgKey) {
        if (initialScrollRestored && subTab == 0 && streamContentCount > 0) {
            val nearBottom = !listState.canScrollForward ||
                listState.layoutInfo.visibleItemsInfo.any {
                    it.key == CHAT_STREAM_BOTTOM_ANCHOR_KEY || it.index >= detail.messages.size
                }
            if (nearBottom) {
                runCatching {
                    listState.scrollToBottomAnchor(streamContentCount)
                }
            }
        }
    }

    val showJumpToBottom by remember {
        derivedStateOf {
            subTab == 0 && streamContentCount > 0 && listState.canScrollForward
        }
    }

    // ─── Modals ──────────────────────────────────────────────────────────────
    val pinGate = pendingPinGate
    if (pinGate != null && settingsStore != null) {
        PinVerifyOrSetupDialog(
            hasPinConfigured = appSettings.hasPin,
            promptTitle = pinGate.first,
            promptSubtitle = pinGate.second,
            settingsStore = settingsStore,
            onVerified = {
                val cb = pinGate.third
                pendingPinGate = null
                cb()
            },
            onDismiss = { pendingPinGate = null }
        )
    }

    if (previewState != null) {
        ArtifactPreviewDialog(
            preview = previewState,
            onDismiss = onDismissPreview,
            onDownload = {
                onDownloadArtifact(previewState.artifactId, previewState.name)
            }
        )
    }

    if (showModelPicker) {
        ModelPickerDialog(
            source = detail.session.source,
            currentModelId = detail.session.currentModelId,
            currentModelLabel = detail.session.currentModelLabel,
            availableModels = detail.availableModels,
            desktopOnline = desktopOnline,
            onRefreshModels = onRefreshModels,
            onSelect = { chosen ->
                showModelPicker = false
                onSelectModel(chosen)
            },
            onDismiss = { showModelPicker = false }
        )
    }

    val activeCopyModalText = freeCopyDialogText
    if (activeCopyModalText != null) {
        FreeTextCopyDialog(
            text = activeCopyModalText,
            onCopyAll = {
                copyTextWithToast(activeCopyModalText, "已复制整条消息")
                freeCopyDialogText = null
            },
            onDismiss = { freeCopyDialogText = null }
        )
    }

    // ─── 3-Second Auto-Dismiss for All Chat Window Transient Banners ─────────
    LaunchedEffect(actionFeedback.banner, actionFeedback.seq) {
        if (actionFeedback.banner != null) {
            delay(3_000L)
            onClearActionFeedback()
        }
    }

    LaunchedEffect(uploadStatus.active, uploadStatus.message, uploadStatus.error) {
        if (!uploadStatus.active && (uploadStatus.message != null || uploadStatus.error != null)) {
            delay(3_000L)
            onClearUploadBanner()
        }
    }

    LaunchedEffect(downloadStatus.active, downloadStatus.savedMessage, downloadStatus.error) {
        if (!downloadStatus.active && (downloadStatus.savedMessage != null || downloadStatus.error != null)) {
            delay(3_000L)
            onClearDownloadBanner()
        }
    }

    fun gateWriteWithOptionalPin(title: String, subtitle: String, forcePin: Boolean, action: () -> Unit) {
        if ((forcePin || appSettings.requirePinForSend) && settingsStore != null) {
            pendingPinGate = Triple(title, subtitle, action)
        } else {
            action()
        }
    }

    Scaffold(
        containerColor = ClawColors.Canvas,
        topBar = {
            Column {
                TopAppBar(
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = ClawColors.ChromeBar,
                        titleContentColor = ClawColors.TextPrimary,
                        navigationIconContentColor = ClawColors.TextPrimary,
                        actionIconContentColor = ClawColors.TextSecondary,
                    ),
                    navigationIcon = {
                        IconButton(onClick = onBack) {
                            Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回会话列表")
                        }
                    },
                    title = {
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                SourceBadge(detail.session.source)
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    text = detail.session.title,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    style = MaterialTheme.typography.titleSmall,
                                    color = ClawColors.TextPrimary
                                )
                            }
                            val effectiveHeaderStatus = if (detail.pendingQuestion != null) "waiting_input" else detail.session.status
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                SessionStatusDot(effectiveHeaderStatus)
                                Spacer(Modifier.width(5.dp))
                                if (effectiveHeaderStatus == "waiting_input") {
                                    Surface(
                                        color = ClawColors.WarningBg,
                                        shape = ClawDimens.BadgeShape,
                                        border = BorderStroke(1.dp, ClawColors.WarningBorder),
                                        modifier = Modifier.testTag("detail_header_waiting_input_badge")
                                    ) {
                                        Text(
                                            text = "等回答",
                                            style = MaterialTheme.typography.labelSmall.copy(
                                                fontSize = 10.sp,
                                                fontWeight = FontWeight.SemiBold
                                            ),
                                            color = ClawColors.Warning,
                                            maxLines = 1,
                                            softWrap = false,
                                            modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.dp)
                                        )
                                    }
                                    Spacer(Modifier.width(5.dp))
                                    Text(
                                        text = buildString {
                                            append(detail.session.project)
                                            if (detail.syncing && detail.messages.isNotEmpty()) {
                                                append(" · 同步中")
                                            }
                                        },
                                        style = MaterialTheme.typography.labelSmall,
                                        color = ClawColors.TextMuted,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                } else {
                                    Text(
                                        text = buildString {
                                            append(statusLabel(effectiveHeaderStatus))
                                            append(" · ")
                                            append(detail.session.project)
                                            if (detail.syncing && detail.messages.isNotEmpty()) {
                                                append(" · 同步中")
                                            }
                                        },
                                        style = MaterialTheme.typography.labelSmall,
                                        color = ClawColors.TextMuted,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }
                    },
                    actions = {
                        IconButton(
                            onClick = onToggleDarkMode,
                            modifier = Modifier.testTag("chat_quick_theme_toggle")
                        ) {
                            Icon(
                                imageVector = if (isDarkMode) Icons.Rounded.LightMode else Icons.Rounded.DarkMode,
                                contentDescription = if (isDarkMode) "切换至白天模式" else "切换至黑夜模式",
                                tint = if (isDarkMode) ClawColors.Warning else ClawColors.Primary
                            )
                        }
                        IconButton(onClick = onRefresh) {
                            if (detail.syncing && detail.messages.isNotEmpty()) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(16.dp),
                                    strokeWidth = 1.8.dp,
                                    color = ClawColors.TextSecondary
                                )
                            } else {
                                Icon(Icons.Rounded.Refresh, contentDescription = "刷新会话")
                            }
                        }
                    }
                )
                HorizontalDivider(color = ClawColors.Border, thickness = 1.dp)
            }
        },
        bottomBar = {
            ChatComposerBottomBar(
                desktopOnline = desktopOnline,
                sending = actionFeedback.sending || uploadStatus.active,
                draftFieldValue = draftFieldValue,
                inputFocusRequester = inputFocusRequester,
                activeSymbolTrigger = activeSymbolTrigger,
                symbolSuggestions = symbolSuggestions,
                symbolManifest = symbolManifest,
                stagedAttachment = stagedAttachment,
                onDraftFieldChange = { next ->
                    draftFieldValue = next
                    settingsStore?.saveSessionDraft(detail.session.id, next.text)
                },
                onSelectSymbolSuggestion = { suggestion ->
                    val trig = activeSymbolTrigger ?: return@ChatComposerBottomBar
                    val updated = applySymbolSuggestion(draftFieldValue, trig, suggestion)
                    dismissedTriggerSignature = null
                    draftFieldValue = updated
                    settingsStore?.saveSessionDraft(detail.session.id, updated.text)
                    runCatching { inputFocusRequester.requestFocus() }
                },
                onDismissSymbolPopup = {
                    dismissedTriggerSignature = activeSymbolTrigger?.signature
                },
                onPickImage = { pickImageLauncher.launch("image/*") },
                onPickFile = { pickFileLauncher.launch("*/*") },
                onRemoveAttachment = { stagedAttachment = null },
                onUploadFileOnly = {
                    val att = stagedAttachment ?: return@ChatComposerBottomBar
                    gateWriteWithOptionalPin(
                        title = "确认上传文件到电脑",
                        subtitle = "即将上传「${att.fileName}」到电脑当前项目目录",
                        forcePin = false
                    ) {
                        stagedAttachment = null
                        onUploadAttachment(att, false, "")
                    }
                },
                onQuickCommand = { key, label ->
                    gateWriteWithOptionalPin(
                        title = "确认发送快捷指令",
                        subtitle = "即将发送快捷指令：$label",
                        forcePin = false
                    ) {
                        subTab = 0
                        onSendQuickCommand(key, label)
                        scope.launch {
                            runCatching {
                                if (detail.messages.isNotEmpty()) {
                                    listState.scrollToBottomAnchor(detail.messages.size)
                                }
                            }
                        }
                    }
                },
                onSend = {
                    val att = stagedAttachment
                    val toSend = draftMessage.trim()
                    if (att != null) {
                        gateWriteWithOptionalPin(
                            title = if (att.isImage) "确认发送图片到电脑会话" else "确认上传文件并发送消息",
                            subtitle = "即将发送「${att.fileName}」到桌面会话",
                            forcePin = false
                        ) {
                            subTab = 0
                            stagedAttachment = null
                            dismissedTriggerSignature = null
                            draftFieldValue = TextFieldValue("")
                            settingsStore?.clearSessionDraft(detail.session.id)
                            onUploadAttachment(att, true, toSend)
                            scope.launch {
                                runCatching {
                                    if (detail.messages.isNotEmpty()) {
                                        listState.scrollToBottomAnchor(detail.messages.size)
                                    }
                                }
                            }
                        }
                    } else if (toSend.isNotEmpty()) {
                        gateWriteWithOptionalPin(
                            title = "确认发送消息",
                            subtitle = "请输入安全 PIN 后发送消息",
                            forcePin = false
                        ) {
                            subTab = 0
                            dismissedTriggerSignature = null
                            draftFieldValue = TextFieldValue("")
                            settingsStore?.clearSessionDraft(detail.session.id)
                            onSendChat(toSend)
                            scope.launch {
                                runCatching {
                                    if (detail.messages.isNotEmpty()) {
                                        listState.scrollToBottomAnchor(detail.messages.size)
                                    }
                                }
                            }
                        }
                    }
                }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .testTag("chat_content_area")
                .pointerInput(activeSymbolTrigger?.signature) {
                    val sig = activeSymbolTrigger?.signature ?: return@pointerInput
                    awaitEachGesture {
                        awaitFirstDown(pass = PointerEventPass.Initial)
                        dismissedTriggerSignature = sig
                    }
                }
        ) {
            if (actionFeedback.banner != null) {
                Surface(
                    color = if (actionFeedback.isError) ClawColors.ErrorBg else ClawColors.AccentSoft,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("chat_action_banner")
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = if (actionFeedback.isError) Icons.Rounded.WarningAmber else Icons.Rounded.CheckCircle,
                            contentDescription = null,
                            tint = if (actionFeedback.isError) ClawColors.Error else ClawColors.Accent,
                            modifier = Modifier.size(16.dp)
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = actionFeedback.banner,
                            style = MaterialTheme.typography.bodySmall,
                            color = if (actionFeedback.isError) ClawColors.Error else ClawColors.TextPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        IconButton(onClick = onClearActionFeedback, modifier = Modifier.size(28.dp)) {
                            Icon(
                                Icons.Rounded.Close,
                                contentDescription = "关闭提示",
                                tint = ClawColors.TextSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                    }
                }
                HorizontalDivider(color = if (actionFeedback.isError) ClawColors.ErrorBorder else ClawColors.AccentBorder)
            }

            if (uploadStatus.active || uploadStatus.message != null || uploadStatus.error != null) {
                UploadBanner(status = uploadStatus, onDismiss = onClearUploadBanner)
            }

            if (downloadStatus.active || downloadStatus.savedMessage != null || downloadStatus.error != null) {
                DownloadBanner(
                    status = downloadStatus,
                    onOpen = {
                        val u = downloadStatus.savedUriString
                        if (u != null) onOpenDownloadedUri(u, downloadStatus.mimeType)
                    },
                    onDismiss = onClearDownloadBanner
                )
            }

            if (sessionApprovals.isNotEmpty()) {
                Column(
                    modifier = Modifier.padding(horizontal = ClawDimens.ScreenPadding, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    sessionApprovals.forEach { appr ->
                        PendingApprovalCard(
                            item = appr,
                            desktopOnline = desktopOnline,
                            onApproveClick = {
                                if (appr.riskLevel == "high") {
                                    pendingPinGate = Triple(
                                        "高风险操作审批确认",
                                        "即将批准高风险命令：\n${appr.commandPreview.take(120)}",
                                    ) {
                                        onRespondApproval(appr, "approve", true)
                                    }
                                } else {
                                    onRespondApproval(appr, "approve", false)
                                }
                            },
                            onRejectClick = {
                                if (appSettings.hasPin) {
                                    pendingPinGate = Triple(
                                        "确认拒绝该操作",
                                        "请输入安全 PIN 确认拒绝执行",
                                    ) {
                                        onRespondApproval(appr, "reject", true)
                                    }
                                } else {
                                    onRespondApproval(appr, "reject", false)
                                }
                            }
                        )
                    }
                }
            }

            val activePendingQuestion = detail.pendingQuestion
            if (activePendingQuestion != null && (subTab != 0 || showJumpToBottom)) {
                PendingQuestionJumpStrip(
                    pendingQuestion = activePendingQuestion,
                    onJumpClick = { jumpToPendingQuestion() },
                    modifier = Modifier.padding(horizontal = ClawDimens.ScreenPadding, vertical = 4.dp)
                )
            }

            // Compact ChatGPT-style Model Switcher Strip
            Surface(
                color = ClawColors.Surface,
                shape = ClawDimens.NestedShape,
                border = ClawDimens.HairlineBorder,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClawDimens.ScreenPadding, vertical = 8.dp)
                    .clip(ClawDimens.NestedShape)
                    .clickable(enabled = desktopOnline) {
                        if (detail.availableModels.isEmpty()) onRefreshModels()
                        showModelPicker = true
                    }
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.weight(1f)
                    ) {
                        Icon(
                            Icons.Rounded.SmartToy,
                            contentDescription = null,
                            tint = ClawColors.Accent,
                            modifier = Modifier.size(16.dp)
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = detail.session.currentModelLabel.ifBlank { "默认模型" },
                            style = MaterialTheme.typography.labelMedium,
                            color = ClawColors.TextPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = if (desktopOnline) "切换模型" else "桌面离线",
                            style = MaterialTheme.typography.labelSmall,
                            color = if (desktopOnline) ClawColors.TextSecondary else ClawColors.TextMuted
                        )
                        Icon(
                            Icons.Rounded.ExpandMore,
                            contentDescription = "切换任务模型",
                            tint = ClawColors.TextSecondary,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                }
            }

            // Horizontally scrollable sub-tabs + right-pinned quick jump pill so 360dp screens never clip
            val subChipColors = FilterChipDefaults.filterChipColors(
                containerColor = ClawColors.Surface,
                labelColor = ClawColors.TextSecondary,
                selectedContainerColor = ClawColors.Primary,
                selectedLabelColor = ClawColors.OnPrimary,
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClawDimens.ScreenPadding, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(ClawDimens.SpaceSm),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    FilterChip(
                        selected = subTab == 0,
                        onClick = { subTab = 0 },
                        colors = subChipColors,
                        border = FilterChipDefaults.filterChipBorder(
                            enabled = true,
                            selected = subTab == 0,
                            borderColor = ClawColors.Border,
                            selectedBorderColor = ClawColors.Primary
                        ),
                        label = { Text("消息流 (${detail.messages.size})", style = MaterialTheme.typography.labelMedium) }
                    )
                    FilterChip(
                        selected = subTab == 1,
                        onClick = { subTab = 1 },
                        colors = subChipColors,
                        border = FilterChipDefaults.filterChipBorder(
                            enabled = true,
                            selected = subTab == 1,
                            borderColor = ClawColors.Border,
                            selectedBorderColor = ClawColors.Primary
                        ),
                        label = { Text("子代理 (${detail.subagents.size})", style = MaterialTheme.typography.labelMedium) }
                    )
                    FilterChip(
                        selected = subTab == 2,
                        onClick = { subTab = 2 },
                        colors = subChipColors,
                        border = FilterChipDefaults.filterChipBorder(
                            enabled = true,
                            selected = subTab == 2,
                            borderColor = ClawColors.Border,
                            selectedBorderColor = ClawColors.Primary
                        ),
                        label = { Text("产物与 Diff (${detail.artifacts.size})", style = MaterialTheme.typography.labelMedium) }
                    )
                }

                if (showJumpToBottom) {
                    Spacer(Modifier.width(6.dp))
                    Surface(
                        onClick = { jumpToCurrentConversation() },
                        shape = CircleShape,
                        color = ClawColors.PrimarySoft,
                        contentColor = ClawColors.Primary,
                        border = BorderStroke(1.dp, ClawColors.Primary),
                        modifier = Modifier
                            .heightIn(min = 32.dp)
                            .testTag("btn_subtab_jump_bottom")
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.KeyboardDoubleArrowDown,
                                contentDescription = null,
                                tint = ClawColors.Primary,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = "直达底部",
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontSize = 11.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                ),
                                color = ClawColors.Primary,
                                maxLines = 1,
                                softWrap = false
                            )
                        }
                    }
                }
            }

            if (detail.loading && detail.messages.isEmpty() && detail.pendingQuestion == null) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    contentAlignment = Alignment.Center
                ) {
                    CircularProgressIndicator(color = ClawColors.Primary, strokeWidth = 2.dp)
                }
            } else {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                ) {
                    when (subTab) {
                        0 -> MessageStreamList(
                            source = detail.session.source,
                            messages = detail.messages,
                            symbolManifest = symbolManifest,
                            pendingQuestion = detail.pendingQuestion,
                            sendingQuestionAnswer = actionFeedback.sending,
                            listState = listState,
                            desktopOnline = desktopOnline,
                            onCopyText = { txt, label -> copyTextWithToast(txt, label) },
                            onOpenFreeSelect = { txt -> freeCopyDialogText = txt },
                            onDirectFileDownload = onDirectFileDownload,
                            onSubmitQuestionAnswer = { qId, qIdx, optIndices, freeTxt, multiAnswers ->
                                gateWriteWithOptionalPin(
                                    title = "确认提交回答",
                                    subtitle = "请输入安全 PIN 后向桌面会话提交回答",
                                    forcePin = false
                                ) {
                                    onAnswerQuestion(qId, qIdx, optIndices, freeTxt, multiAnswers)
                                }
                            }
                        )
                        1 -> SubagentsList(detail.subagents)
                        2 -> ArtifactsList(
                            artifacts = detail.artifacts,
                            onPreview = onPreviewArtifact,
                            onDownload = { item -> onDownloadArtifact(item.artifactId, item.name) }
                        )
                    }

                    if (showJumpToBottom) {
                        Surface(
                            onClick = { jumpToCurrentConversation() },
                            shape = CircleShape,
                            color = ClawColors.Primary,
                            contentColor = ClawColors.OnPrimary,
                            shadowElevation = 6.dp,
                            border = BorderStroke(1.dp, ClawColors.PrimaryBorder),
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .padding(end = 14.dp, bottom = 14.dp)
                                .heightIn(min = 42.dp)
                                .testTag("btn_jump_current_chat")
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.KeyboardDoubleArrowDown,
                                    contentDescription = null,
                                    tint = ClawColors.OnPrimary,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = "一键回到当前对话",
                                    style = MaterialTheme.typography.labelMedium.copy(
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.SemiBold,
                                    ),
                                    color = ClawColors.OnPrimary,
                                    maxLines = 1,
                                    softWrap = false
                                )
                            }
                        }
                    }
                }
            }

            // Real-time Speed, Token Usage & Cost Estimation Bar (hidden cleanly if unavailable/disabled)
            val validMetrics = metrics?.takeIf {
                it.sessionId.isBlank() || it.sessionId == detail.session.id
            }
            if (validMetrics != null && validMetrics.hasDisplayableMetrics()) {
                var metricsExpanded by rememberSaveable(detail.session.id) {
                    mutableStateOf(initialMetricsExpanded)
                }
                SessionMetricsBar(
                    metrics = validMetrics,
                    expanded = metricsExpanded,
                    onToggleExpand = { metricsExpanded = !metricsExpanded }
                )
            }
        }
    }
}

@Composable
internal fun SessionMetricsBar(
    metrics: SessionMetricsState,
    expanded: Boolean,
    onToggleExpand: () -> Unit,
) {
    val isGenerating = metrics.state == "generating"
    val borderColor = if (isGenerating) ClawColors.AccentBorder else ClawColors.Border

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("session_metrics_bar")
            .background(ClawColors.Surface)
    ) {
        HorizontalDivider(color = borderColor, thickness = 1.dp)

        // Primary compact header row (always visible, tap to expand/collapse)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .testTag("session_metrics_toggle")
                .clickable(onClick = onToggleExpand)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            // Left: Live status dot + Hero Decode TPS
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.weight(1f)
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(if (isGenerating) ClawColors.Accent else ClawColors.TextMuted)
                )
                Spacer(Modifier.width(6.dp))
                val heroSpeedText = when {
                    metrics.decodeTps != null -> {
                        val prefix = if (metrics.decodeTpsEstimated) "≈" else ""
                        "$prefix${formatTpsValue(metrics.decodeTps)} t/s"
                    }
                    isGenerating -> "生成中..."
                    metrics.e2eTps != null -> {
                        val prefix = if (metrics.e2eTpsEstimated) "≈" else ""
                        "E2E $prefix${formatTpsValue(metrics.e2eTps)} t/s"
                    }
                    else -> "统计"
                }
                Text(
                    text = heroSpeedText,
                    style = MaterialTheme.typography.titleSmall.copy(
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 13.5.sp,
                    ),
                    color = if (isGenerating) ClawColors.Accent else ClawColors.TextPrimary,
                    maxLines = 1,
                    softWrap = false,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Spacer(Modifier.width(8.dp))

            // Right: Current reply output tokens + current reply estimated cost + chevron
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (metrics.outputTokens > 0L || isGenerating) {
                    val tokPrefix = if (metrics.outputTokensEstimated) "≈" else ""
                    Text(
                        text = "$tokPrefix${formatCompactTokens(metrics.outputTokens)} tok",
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            fontSize = 11.5.sp,
                        ),
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                        softWrap = false,
                    )
                }

                val replyCost = metrics.estCostReply
                if (replyCost != null && (replyCost > 0.0 || metrics.outputTokens > 0L)) {
                    val costPrefix = if (metrics.costEstimated) "≈" else ""
                    Text(
                        text = "预估 $costPrefix${formatUsdShort(replyCost)}",
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            fontSize = 11.5.sp,
                        ),
                        color = ClawColors.TextSecondary,
                        maxLines = 1,
                        softWrap = false,
                    )
                }

                Icon(
                    imageVector = if (expanded) Icons.Rounded.ExpandMore else Icons.Rounded.ExpandLess,
                    contentDescription = if (expanded) "收起指标详情" else "展开指标详情",
                    tint = ClawColors.TextSecondary,
                    modifier = Modifier.size(18.dp)
                )
            }
        }

        // Expandable secondary metrics drawer
        AnimatedVisibility(
            visible = expanded,
            enter = expandVertically() + fadeIn(),
            exit = shrinkVertically() + fadeOut(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("session_metrics_drawer")
                    .background(ClawColors.Canvas)
                    .padding(horizontal = 12.dp, vertical = 9.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                // Row 1: TTFT | E2E TPS | Cache Hit % (only when present)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    val ttftText = metrics.ttftMs?.let { ms ->
                        val prefix = if (metrics.ttftEstimated) "≈" else ""
                        "$prefix${formatLatencyMs(ms)}"
                    } ?: "--"
                    MetricsMiniCell(
                        label = "首字延迟 TTFT",
                        value = ttftText,
                        modifier = Modifier.weight(1f)
                    )

                    val e2eText = metrics.e2eTps?.let { tps ->
                        val prefix = if (metrics.e2eTpsEstimated) "≈" else ""
                        "$prefix${formatTpsValue(tps)} t/s"
                    } ?: "--"
                    MetricsMiniCell(
                        label = "端到端 TPS",
                        value = e2eText,
                        modifier = Modifier.weight(1f)
                    )

                    if (metrics.cacheHitPct != null) {
                        MetricsMiniCell(
                            label = "缓存命中",
                            value = String.format(Locale.US, "%.1f%%", metrics.cacheHitPct),
                            valueColor = ClawColors.Accent,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }

                // Row 2: Context usage progress bar (only when contextPct is present)
                val ctxPct = metrics.contextPct
                if (ctxPct != null) {
                    val clampedPct = ctxPct.coerceIn(0.0, 100.0)
                    val barColor = when {
                        clampedPct >= 85.0 -> ClawColors.Error
                        clampedPct >= 60.0 -> ClawColors.Warning
                        else -> ClawColors.Accent
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "上下文用量",
                                style = MaterialTheme.typography.labelSmall,
                                color = ClawColors.TextSecondary,
                            )
                            val ctxDetail = if (metrics.contextUsed != null && metrics.contextMax != null && metrics.contextMax > 0L) {
                                "${formatCompactTokens(metrics.contextUsed)} / ${formatCompactTokens(metrics.contextMax)} · ${String.format(Locale.US, "%.1f%%", clampedPct)}"
                            } else {
                                String.format(Locale.US, "%.1f%%", clampedPct)
                            }
                            Text(
                                text = ctxDetail,
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = ClawColors.TextPrimary,
                                maxLines = 1,
                                softWrap = false,
                            )
                        }
                        LinearProgressIndicator(
                            progress = { (clampedPct / 100.0).toFloat() },
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(4.dp)
                                .clip(RoundedCornerShape(2.dp)),
                            color = barColor,
                            trackColor = ClawColors.SurfaceElevated,
                        )
                    }
                }

                // Row 3: Session cumulative estimated cost + public API pricing disclaimer
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    val sessCostText = metrics.estCostSession?.let { formatUsdShort(it) } ?: "--"
                    Text(
                        text = "本会话累计预估 $sessCostText",
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                        ),
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = if (metrics.priceDefaulted) "按公开 API 单价估算(默认)" else "按公开 API 单价估算",
                        style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                        color = ClawColors.TextMuted,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }
        }
    }
}

@Composable
private fun MetricsMiniCell(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
    valueColor: Color = ClawColors.TextPrimary,
) {
    Surface(
        color = ClawColors.Surface,
        shape = RoundedCornerShape(8.dp),
        border = ClawDimens.HairlineBorder,
        modifier = modifier
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                color = ClawColors.TextMuted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = value,
                style = MaterialTheme.typography.labelMedium.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 12.sp,
                ),
                color = valueColor,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

internal fun formatTpsValue(tps: Double): String {
    return if (tps >= 100.0) String.format(Locale.US, "%.0f", tps)
    else String.format(Locale.US, "%.1f", tps)
}

internal fun formatCompactTokens(tokens: Long): String {
    val v = tokens.coerceAtLeast(0L)
    return when {
        v >= 1_000_000L -> String.format(Locale.US, "%.2fM", v / 1_000_000.0)
        v >= 1_000L -> String.format(Locale.US, "%.1fk", v / 1_000.0)
        else -> v.toString()
    }
}

internal fun formatLatencyMs(ms: Long): String {
    val v = ms.coerceAtLeast(0L)
    return when {
        v >= 10_000L -> String.format(Locale.US, "%.1fs", v / 1000.0)
        v >= 1_000L -> String.format(Locale.US, "%.2fs", v / 1000.0)
        else -> "${v}ms"
    }
}

internal fun formatUsdShort(usd: Double): String {
    val v = usd.coerceAtLeast(0.0)
    return when {
        v >= 1.0 -> String.format(Locale.US, "$%.2f", v)
        v >= 0.01 -> String.format(Locale.US, "$%.3f", v)
        v > 0.0 -> String.format(Locale.US, "$%.4f", v)
        else -> "$0.00"
    }
}

@Composable
private fun ChatComposerBottomBar(
    desktopOnline: Boolean,
    sending: Boolean,
    draftFieldValue: TextFieldValue,
    inputFocusRequester: FocusRequester,
    activeSymbolTrigger: ActiveSymbolTrigger?,
    symbolSuggestions: List<SymbolSuggestionUi>,
    symbolManifest: SymbolManifestState,
    stagedAttachment: StagedAttachmentUi?,
    onDraftFieldChange: (TextFieldValue) -> Unit,
    onSelectSymbolSuggestion: (SymbolSuggestionUi) -> Unit,
    onDismissSymbolPopup: () -> Unit,
    onPickImage: () -> Unit,
    onPickFile: () -> Unit,
    onRemoveAttachment: () -> Unit,
    onUploadFileOnly: () -> Unit,
    onQuickCommand: (String, String) -> Unit,
    onSend: () -> Unit,
) {
    val draft = draftFieldValue.text
    val parsedDraft = remember(draft, symbolManifest) {
        parseStructuredMessageTokens(text = draft, manifest = symbolManifest)
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(ClawColors.ChromeBar)
            .navigationBarsPadding()
            .imePadding()
    ) {
        if (activeSymbolTrigger != null) {
            SymbolAutocompletePopupBar(
                trigger = activeSymbolTrigger,
                suggestions = symbolSuggestions,
                fromCache = symbolManifest.fromCache,
                isDefaultFallback = symbolManifest.isDefaultFallback,
                desktopOnline = desktopOnline,
                onSelectSuggestion = onSelectSymbolSuggestion,
                onDismiss = onDismissSymbolPopup,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
            )
        }
        HorizontalDivider(color = ClawColors.Border, thickness = 1.dp)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (!desktopOnline) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Icon(
                        Icons.Rounded.WarningAmber,
                        contentDescription = null,
                        tint = ClawColors.Warning,
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = "桌面桥当前离线，发送、传文件与快捷指令已暂停（草稿自动保存）",
                        style = MaterialTheme.typography.labelSmall,
                        color = ClawColors.Warning
                    )
                }
            }

            if (stagedAttachment != null) {
                Surface(
                    color = ClawColors.SurfaceElevated,
                    shape = ClawDimens.NestedShape,
                    border = ClawDimens.HairlineBorder,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(
                                imageVector = if (stagedAttachment.isImage) Icons.Rounded.Image else Icons.Rounded.AttachFile,
                                contentDescription = null,
                                tint = ClawColors.Accent,
                                modifier = Modifier.size(18.dp)
                            )
                            Spacer(Modifier.width(8.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = stagedAttachment.fileName,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = ClawColors.TextPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = buildString {
                                        append(if (stagedAttachment.isImage) "图片直传会话" else "文件实时上传")
                                        if (stagedAttachment.sizeBytes > 0) {
                                            append(" · ${formatFileSize(stagedAttachment.sizeBytes)}")
                                        }
                                    },
                                    style = MaterialTheme.typography.labelSmall,
                                    color = ClawColors.TextMuted
                                )
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            TextButton(
                                onClick = onUploadFileOnly,
                                enabled = desktopOnline && !sending,
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp)
                            ) {
                                Text("仅存电脑", style = MaterialTheme.typography.labelSmall, color = ClawColors.Accent)
                            }
                            IconButton(
                                onClick = onRemoveAttachment,
                                modifier = Modifier.size(28.dp)
                            ) {
                                Icon(
                                    Icons.Rounded.Close,
                                    contentDescription = "移除附件",
                                    tint = ClawColors.TextSecondary,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                        }
                    }
                }
            }

            // Unified vector-icon chips for Image/File upload & Quick Commands (zero emojis)
            val assistChipColors = AssistChipDefaults.assistChipColors(
                containerColor = ClawColors.SurfaceElevated,
                labelColor = ClawColors.TextPrimary,
                leadingIconContentColor = ClawColors.TextSecondary,
            )
            val assistChipBorder = AssistChipDefaults.assistChipBorder(
                enabled = desktopOnline && !sending,
                borderColor = ClawColors.Border
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                AssistChip(
                    onClick = onPickImage,
                    enabled = desktopOnline && !sending,
                    colors = assistChipColors,
                    border = assistChipBorder,
                    leadingIcon = { Icon(Icons.Rounded.Image, contentDescription = null, modifier = Modifier.size(15.dp)) },
                    label = { Text("发图片", style = MaterialTheme.typography.labelMedium) }
                )
                AssistChip(
                    onClick = onPickFile,
                    enabled = desktopOnline && !sending,
                    colors = assistChipColors,
                    border = assistChipBorder,
                    leadingIcon = { Icon(Icons.Rounded.Upload, contentDescription = null, modifier = Modifier.size(15.dp)) },
                    label = { Text("传文件", style = MaterialTheme.typography.labelMedium) }
                )
                AssistChip(
                    onClick = { onQuickCommand("continue", "继续") },
                    enabled = desktopOnline && !sending,
                    colors = assistChipColors,
                    border = assistChipBorder,
                    leadingIcon = { Icon(Icons.Rounded.PlayArrow, contentDescription = null, modifier = Modifier.size(15.dp)) },
                    label = { Text("继续", style = MaterialTheme.typography.labelMedium) }
                )
                AssistChip(
                    onClick = { onQuickCommand("start_plan", "按计划开工") },
                    enabled = desktopOnline && !sending,
                    colors = assistChipColors,
                    border = assistChipBorder,
                    leadingIcon = { Icon(Icons.Rounded.RocketLaunch, contentDescription = null, modifier = Modifier.size(14.dp)) },
                    label = { Text("按计划开工", style = MaterialTheme.typography.labelMedium) }
                )
                AssistChip(
                    onClick = { onQuickCommand("report_progress", "先汇报进度") },
                    enabled = desktopOnline && !sending,
                    colors = assistChipColors,
                    border = assistChipBorder,
                    leadingIcon = { Icon(Icons.Rounded.Summarize, contentDescription = null, modifier = Modifier.size(14.dp)) },
                    label = { Text("先汇报进度", style = MaterialTheme.typography.labelMedium) }
                )
            }

            if (parsedDraft.tokens.isNotEmpty()) {
                ComposerStructuredTokensRow(
                    tokens = parsedDraft.tokens,
                    onRemoveToken = { tok ->
                        onDraftFieldChange(removeStructuredTokenFromDraft(draftFieldValue, tok))
                    },
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                OutlinedTextField(
                    value = draftFieldValue,
                    onValueChange = onDraftFieldChange,
                    enabled = !sending,
                    shape = ClawDimens.PillShape,
                    colors = clawTextFieldColors(),
                    placeholder = {
                        Text(
                            text = when {
                                !desktopOnline -> "桌面离线，可先编辑草稿（输 / $ @ 唤起缓存候选）..."
                                stagedAttachment != null -> "可补充说明后发送（或点上方仅存电脑）..."
                                else -> "发送消息（输入 / 命令 · $ 技能 · @ 文件）..."
                            },
                            style = MaterialTheme.typography.bodyMedium,
                            color = ClawColors.TextMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    maxLines = 4,
                    modifier = Modifier
                        .weight(1f)
                        .focusRequester(inputFocusRequester)
                        .testTag("chat_composer_input")
                )
                Button(
                    onClick = onSend,
                    enabled = desktopOnline && !sending && (draft.isNotBlank() || stagedAttachment != null),
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = ClawColors.Primary,
                        contentColor = ClawColors.OnPrimary,
                        disabledContainerColor = ClawColors.SurfaceElevated,
                        disabledContentColor = ClawColors.TextMuted,
                    ),
                    contentPadding = PaddingValues(0.dp),
                    modifier = Modifier
                        .size(48.dp)
                        .testTag("chat_composer_send_btn")
                ) {
                    if (sending) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = ClawColors.OnPrimary
                        )
                    } else {
                        Icon(
                            Icons.AutoMirrored.Rounded.Send,
                            contentDescription = "发送",
                            modifier = Modifier.size(20.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun UploadBanner(
    status: UploadStatusState,
    onDismiss: () -> Unit,
) {
    Surface(
        color = if (status.error != null) ClawColors.ErrorBg else ClawColors.AccentSoft,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("chat_upload_banner")
    ) {
        Column(modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = when {
                        status.active -> "正在上传 ${status.fileName} (${(status.progress * 100).toInt()}%)..."
                        status.error != null -> status.error
                        else -> status.message ?: "上传完成"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = if (status.error != null) ClawColors.Error else ClawColors.TextPrimary,
                    modifier = Modifier.weight(1f)
                )
                if (!status.active) {
                    IconButton(onClick = onDismiss, modifier = Modifier.size(28.dp)) {
                        Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = ClawColors.TextSecondary, modifier = Modifier.size(15.dp))
                    }
                }
            }
            if (status.active) {
                Spacer(Modifier.height(6.dp))
                LinearProgressIndicator(
                    progress = { status.progress },
                    color = ClawColors.Accent,
                    trackColor = ClawColors.SurfaceElevated,
                    modifier = Modifier.fillMaxWidth().height(4.dp).clip(CircleShape)
                )
            }
        }
    }
    HorizontalDivider(color = if (status.error != null) ClawColors.ErrorBorder else ClawColors.AccentBorder)
}

@Composable
private fun DownloadBanner(
    status: DownloadStatusState,
    onOpen: () -> Unit,
    onDismiss: () -> Unit
) {
    val isApk = status.fileName.endsWith(".apk", ignoreCase = true)
    Surface(
        color = if (status.error != null) ClawColors.ErrorBg else ClawColors.SurfaceElevated,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("chat_download_banner")
    ) {
        Column(modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = when {
                        status.active -> "正在下载 ${status.fileName} (${(status.progress * 100).toInt()}%)..."
                        status.error != null -> status.error
                        else -> status.savedMessage ?: "下载完成"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = if (status.error != null) ClawColors.Error else ClawColors.TextPrimary,
                    modifier = Modifier.weight(1f)
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (!status.active && status.savedUriString != null) {
                        Button(
                            onClick = onOpen,
                            shape = ClawDimens.BadgeShape,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = ClawColors.Primary,
                                contentColor = ClawColors.OnPrimary
                            ),
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                            modifier = Modifier.height(30.dp)
                        ) {
                            Text(if (isApk) "安装 / 打开" else "打开文件", style = MaterialTheme.typography.labelSmall)
                        }
                        Spacer(Modifier.width(4.dp))
                    }
                    if (!status.active) {
                        IconButton(onClick = onDismiss, modifier = Modifier.size(28.dp)) {
                            Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = ClawColors.TextSecondary, modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
            if (status.active) {
                Spacer(Modifier.height(6.dp))
                LinearProgressIndicator(
                    progress = { status.progress },
                    color = ClawColors.Accent,
                    trackColor = ClawColors.Surface,
                    modifier = Modifier.fillMaxWidth().height(4.dp).clip(CircleShape)
                )
            }
        }
    }
    HorizontalDivider(color = if (status.error != null) ClawColors.ErrorBorder else ClawColors.Border)
}

private data class DetectedDesktopFileLink(
    val label: String,
    val rawPath: String,
    val priority: Int,
)

private val MARKDOWN_FILE_LINK_REGEX = Regex("""\[([^\]]+)\]\((file:///[^)\s]+)\)""", RegexOption.IGNORE_CASE)
private val STANDALONE_WIN_FILE_REGEX = Regex(
    """(?<![A-Za-z0-9_/\\])([A-Za-z]:[/\\][^\s"'<>|`*?\r\n()]+?\.(?:apk|zip|7z|rar|pdf|png|jpg|jpeg|webp|gif|mp4|mp3|md|txt|json|csv|docx|xlsx|pptx|html|log|exe|msi))(?![A-Za-z0-9])""",
    RegexOption.IGNORE_CASE
)

private fun classifyFileLinkPriority(pathStr: String): Int {
    val ext = pathStr.substringAfterLast('.', "").lowercase()
    return when (ext) {
        "apk", "exe", "msi", "zip", "7z", "rar", "pdf",
        "png", "jpg", "jpeg", "webp", "gif", "mp4", "mp3",
        "docx", "xlsx", "pptx", "csv" -> 0
        "md", "txt", "html", "log" -> 1
        else -> 2
    }
}

private fun extractDesktopFileLinks(rawText: String): List<DetectedDesktopFileLink> {
    if (rawText.isBlank()) return emptyList()
    val found = LinkedHashMap<String, DetectedDesktopFileLink>()

    for (m in MARKDOWN_FILE_LINK_REGEX.findAll(rawText)) {
        val label = m.groupValues[1].trim()
        val url = m.groupValues[2].trim().replace(Regex("#L\\d+(?:-L?\\d+)?$", RegexOption.IGNORE_CASE), "")
        val cleanPath = runCatching { java.net.URLDecoder.decode(url.removePrefix("file:///"), "UTF-8") }
            .getOrDefault(url.removePrefix("file:///"))
        val fileName = cleanPath.substringAfterLast('/').substringAfterLast('\\')
        if (fileName.contains('.')) {
            val key = cleanPath.lowercase().replace('\\', '/')
            found.putIfAbsent(
                key,
                DetectedDesktopFileLink(
                    label = label.ifBlank { fileName },
                    rawPath = cleanPath,
                    priority = classifyFileLinkPriority(cleanPath)
                )
            )
        }
    }

    val strippedMd = MARKDOWN_FILE_LINK_REGEX.replace(rawText, " ")
    for (m in STANDALONE_WIN_FILE_REGEX.findAll(strippedMd)) {
        val winPath = m.groupValues[1].trim()
        val fileName = winPath.substringAfterLast('/').substringAfterLast('\\')
        val key = winPath.lowercase().replace('\\', '/')
        found.putIfAbsent(
            key,
            DetectedDesktopFileLink(
                label = fileName,
                rawPath = winPath,
                priority = classifyFileLinkPriority(winPath)
            )
        )
    }

    return found.values.sortedBy { it.priority }
}

private fun cleanDisplayProse(rawText: String): String {
    return MARKDOWN_FILE_LINK_REGEX.replace(rawText) { m ->
        val label = m.groupValues[1].trim()
        val url = m.groupValues[2].trim().removePrefix("file:///")
        val decoded = runCatching { java.net.URLDecoder.decode(url, "UTF-8") }.getOrDefault(url)
        if (label.equals(decoded, ignoreCase = true) || decoded.endsWith("/$label", ignoreCase = true)) {
            "$label ($decoded)"
        } else {
            "$label ($decoded)"
        }
    }
}

internal const val CHAT_STREAM_BOTTOM_ANCHOR_KEY = "chat_stream_bottom_anchor"

private suspend fun LazyListState.scrollToBottomAnchor(messageCount: Int) {
    if (messageCount <= 0) return
    val anchorIdx = messageCount
    scrollToItem(anchorIdx, 0)
    if (canScrollForward) {
        scrollToItem(anchorIdx, 100_000)
    }
}

@Composable
private fun MessageStreamList(
    source: String = "antigravity",
    messages: List<ChatMessageUi>,
    symbolManifest: SymbolManifestState? = null,
    pendingQuestion: PendingQuestionUi? = null,
    sendingQuestionAnswer: Boolean = false,
    listState: LazyListState,
    desktopOnline: Boolean,
    onCopyText: (String, String) -> Unit,
    onOpenFreeSelect: (String) -> Unit,
    onDirectFileDownload: (String, String) -> Unit,
    onSubmitQuestionAnswer: (String, Int, List<Int>, String, List<QuestionAnswerItemUi>) -> Unit = { _, _, _, _, _ -> },
) {
    if (messages.isEmpty() && pendingQuestion == null) {
        val emptyNorm = normalizeClientSource(source)
        val emptyTint = when {
            emptyNorm == "antigravity" -> Color.Unspecified
            emptyNorm == "codex" -> ClawColors.BadgeCodexText
            ClawColors.isDark -> Color(0xFF6C8EFF)
            else -> Color(0xFF4D6BFE)
        }
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.padding(horizontal = 32.dp)
            ) {
                Icon(
                    imageVector = clientBrandImageVector(emptyNorm),
                    contentDescription = null,
                    tint = emptyTint,
                    modifier = Modifier
                        .size(30.dp)
                        .testTag("chat_empty_brand_icon_$emptyNorm")
                )
                Text(
                    text = "项目工作区已就绪",
                    style = MaterialTheme.typography.titleSmall,
                    color = ClawColors.TextPrimary
                )
                Text(
                    text = "在下方发送第一条开发指令，即可在电脑对应项目目录开始执行",
                    style = MaterialTheme.typography.bodySmall,
                    color = ClawColors.TextMuted,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center
                )
            }
        }
        return
    }

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(
            start = ClawDimens.ScreenPadding,
            end = ClawDimens.ScreenPadding,
            top = 14.dp,
            bottom = 4.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = Modifier
            .fillMaxSize()
            .testTag("chat_message_list")
    ) {
        itemsIndexed(messages, key = { idx, msg -> "msg-$idx-${msg.id}" }) { _, msg ->
            if (msg.role == "user") {
                UserMessageBubble(
                    msg = msg,
                    symbolManifest = symbolManifest,
                    desktopOnline = desktopOnline,
                    onCopyText = onCopyText,
                    onOpenFreeSelect = onOpenFreeSelect,
                    onDirectFileDownload = onDirectFileDownload
                )
            } else {
                AgentMessageCard(
                    msg = msg,
                    desktopOnline = desktopOnline,
                    onCopyText = onCopyText,
                    onOpenFreeSelect = onOpenFreeSelect,
                    onDirectFileDownload = onDirectFileDownload
                )
            }
        }
        if (pendingQuestion != null) {
            item(
                key = "pending_question_${pendingQuestion.questionId}",
                contentType = "pending_question"
            ) {
                PendingQuestionCard(
                    pendingQuestion = pendingQuestion,
                    desktopOnline = desktopOnline,
                    sending = sendingQuestionAnswer,
                    onSubmitAnswer = onSubmitQuestionAnswer,
                )
            }
        }
        item(key = CHAT_STREAM_BOTTOM_ANCHOR_KEY, contentType = "bottom_anchor") {
            Spacer(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(1.dp)
                    .testTag(CHAT_STREAM_BOTTOM_ANCHOR_KEY)
            )
        }
    }
}

@Composable
internal fun PendingQuestionJumpStrip(
    pendingQuestion: PendingQuestionUi,
    onJumpClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val firstPrompt = pendingQuestion.questions.firstOrNull()?.question?.trim().orEmpty()
        .ifBlank { "Agent 正在等待您的回答" }
    Surface(
        onClick = onJumpClick,
        color = ClawColors.WarningBg,
        shape = ClawDimens.NestedShape,
        border = BorderStroke(1.dp, ClawColors.WarningBorder),
        modifier = modifier
            .fillMaxWidth()
            .testTag("pending_question_jump_strip")
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            PulsingStatusDot(color = ClawColors.Warning, sizeDp = 7)
            Text(
                text = "待回答：$firstPrompt",
                style = MaterialTheme.typography.labelMedium,
                color = ClawColors.TextPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Surface(
                color = ClawColors.Primary,
                contentColor = ClawColors.OnPrimary,
                shape = ClawDimens.BadgeShape,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = "去回答",
                        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                        color = ClawColors.OnPrimary,
                        maxLines = 1,
                        softWrap = false
                    )
                    Icon(
                        imageVector = Icons.Rounded.KeyboardDoubleArrowDown,
                        contentDescription = null,
                        tint = ClawColors.OnPrimary,
                        modifier = Modifier.size(13.dp)
                    )
                }
            }
        }
    }
}

@Composable
fun PendingQuestionCard(
    pendingQuestion: PendingQuestionUi,
    desktopOnline: Boolean = true,
    sending: Boolean = false,
    onSubmitAnswer: (
        questionId: String,
        questionIndex: Int,
        optionIndices: List<Int>,
        freeText: String,
        answers: List<QuestionAnswerItemUi>,
    ) -> Unit,
    modifier: Modifier = Modifier,
) {
    var selectedOptionsByQuestion by remember(pendingQuestion.questionId) {
        mutableStateOf<Map<Int, Set<Int>>>(emptyMap())
    }
    var freeTextByQuestion by remember(pendingQuestion.questionId) {
        mutableStateOf<Map<Int, String>>(emptyMap())
    }

    val questions = pendingQuestion.questions
    val isMultiQuestionCard = questions.size > 1
    val answeredCount = questions.count { q ->
        val sel = selectedOptionsByQuestion[q.index].orEmpty()
        val txt = freeTextByQuestion[q.index]?.trim().orEmpty()
        sel.isNotEmpty() || txt.isNotEmpty()
    }
    val canSubmit = desktopOnline && !sending && answeredCount > 0

    Card(
        shape = ClawDimens.CardShape,
        colors = CardDefaults.cardColors(containerColor = ClawColors.Surface),
        border = BorderStroke(1.2.dp, ClawColors.WarningBorder),
        modifier = modifier
            .fillMaxWidth()
            .testTag("pending_question_card")
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(ClawDimens.CardPadding),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // Card Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.LiveHelp,
                        contentDescription = null,
                        tint = ClawColors.Warning,
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = "等待您的回答",
                        style = MaterialTheme.typography.titleSmall,
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                val modeBadgeText = when {
                    isMultiQuestionCard -> "共 ${questions.size} 题"
                    questions.firstOrNull()?.isMultiSelect == true -> "可多选"
                    else -> "单选"
                }
                Surface(
                    color = ClawColors.WarningBg,
                    shape = ClawDimens.BadgeShape,
                    border = BorderStroke(1.dp, ClawColors.WarningBorder)
                ) {
                    Text(
                        text = modeBadgeText,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontSize = 10.5.sp,
                            fontWeight = FontWeight.SemiBold
                        ),
                        color = ClawColors.Warning,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                    )
                }
            }

            questions.forEachIndexed { visualIdx, q ->
                if (visualIdx > 0) {
                    HorizontalDivider(color = ClawColors.Border, thickness = 1.dp)
                }
                QuestionItemSection(
                    questionItem = q,
                    visualNumber = if (isMultiQuestionCard) visualIdx + 1 else null,
                    selectedOptionIndices = selectedOptionsByQuestion[q.index].orEmpty(),
                    freeText = freeTextByQuestion[q.index].orEmpty(),
                    allowFreeText = q.allowFreeText && pendingQuestion.allowFreeText,
                    enabled = desktopOnline && !sending,
                    onToggleOption = { optNum ->
                        val curSet = selectedOptionsByQuestion[q.index].orEmpty()
                        if (q.isMultiSelect) {
                            val nextSet = if (optNum in curSet) curSet - optNum else curSet + optNum
                            selectedOptionsByQuestion = selectedOptionsByQuestion + (q.index to nextSet)
                        } else {
                            selectedOptionsByQuestion = selectedOptionsByQuestion + (q.index to setOf(optNum))
                            if (!freeTextByQuestion[q.index].isNullOrEmpty()) {
                                freeTextByQuestion = freeTextByQuestion + (q.index to "")
                            }
                        }
                    },
                    onFreeTextChange = { nextText ->
                        freeTextByQuestion = freeTextByQuestion + (q.index to nextText)
                        if (nextText.isNotBlank() && !q.isMultiSelect) {
                            selectedOptionsByQuestion = selectedOptionsByQuestion + (q.index to emptySet())
                        }
                    }
                )
            }

            // Submit Row
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = when {
                        !desktopOnline -> "桌面离线，恢复连接后可提交"
                        isMultiQuestionCard -> "已填写 $answeredCount / ${questions.size} 题"
                        else -> "选择选项或输入自定义内容"
                    },
                    style = MaterialTheme.typography.labelSmall,
                    color = if (!desktopOnline) ClawColors.Warning else ClawColors.TextMuted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                Button(
                    onClick = {
                        if (!isMultiQuestionCard) {
                            val q = questions.first()
                            val opts = selectedOptionsByQuestion[q.index].orEmpty().sorted()
                            val txt = freeTextByQuestion[q.index]?.trim().orEmpty()
                            if (!q.isMultiSelect && txt.isNotEmpty() && opts.isEmpty()) {
                                onSubmitAnswer(pendingQuestion.questionId, q.index, emptyList(), txt, emptyList())
                            } else if (opts.isNotEmpty() && txt.isEmpty()) {
                                onSubmitAnswer(pendingQuestion.questionId, q.index, opts, "", emptyList())
                            } else {
                                onSubmitAnswer(pendingQuestion.questionId, q.index, opts, txt, emptyList())
                            }
                        } else {
                            val builtAnswers = questions.map { q ->
                                val opts = selectedOptionsByQuestion[q.index].orEmpty().sorted()
                                val txt = freeTextByQuestion[q.index]?.trim().orEmpty()
                                if (opts.isEmpty() && txt.isEmpty()) {
                                    QuestionAnswerItemUi(
                                        questionIndex = q.index,
                                        skipped = true,
                                    )
                                } else {
                                    QuestionAnswerItemUi(
                                        questionIndex = q.index,
                                        optionIndices = opts,
                                        freeText = txt,
                                        skipped = false,
                                    )
                                }
                            }
                            onSubmitAnswer(pendingQuestion.questionId, 0, emptyList(), "", builtAnswers)
                        }
                    },
                    enabled = canSubmit,
                    shape = ClawDimens.NestedShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = ClawColors.Primary,
                        contentColor = ClawColors.OnPrimary,
                        disabledContainerColor = ClawColors.SurfaceElevated,
                        disabledContentColor = ClawColors.TextMuted,
                    ),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 9.dp),
                    modifier = Modifier.testTag("question_submit_btn")
                ) {
                    if (sending) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(15.dp),
                            strokeWidth = 2.dp,
                            color = ClawColors.OnPrimary
                        )
                        Spacer(Modifier.width(6.dp))
                        Text("提交中...", style = MaterialTheme.typography.labelMedium)
                    } else {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.Send,
                            contentDescription = null,
                            modifier = Modifier.size(15.dp)
                        )
                        Spacer(Modifier.width(6.dp))
                        Text("提交回答", style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }
    }
}

@Composable
private fun QuestionItemSection(
    questionItem: QuestionItemUi,
    visualNumber: Int?,
    selectedOptionIndices: Set<Int>,
    freeText: String,
    allowFreeText: Boolean,
    enabled: Boolean,
    onToggleOption: (Int) -> Unit,
    onFreeTextChange: (String) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("question_section_${questionItem.index}"),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        // Question Prompt Row
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.Top
        ) {
            Text(
                text = if (visualNumber != null) "Q$visualNumber. ${questionItem.question}" else questionItem.question,
                style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold),
                color = ClawColors.TextPrimary,
                modifier = Modifier.weight(1f)
            )
            if (visualNumber != null && questionItem.isMultiSelect) {
                Surface(
                    color = ClawColors.PrimarySoft,
                    shape = ClawDimens.BadgeShape,
                    border = BorderStroke(1.dp, ClawColors.PrimaryBorder)
                ) {
                    Text(
                        text = "可多选",
                        style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                        color = ClawColors.Primary,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                    )
                }
            }
        }

        // Numbered Option Rows (1..N)
        questionItem.options.forEachIndexed { idxZero, opt ->
            val optNumber = if (opt.index > 0) opt.index else (idxZero + 1)
            val isRecommended = opt.isRecommended || questionItem.recommendedOption == optNumber
            val isSelected = optNumber in selectedOptionIndices

            val bgColor = when {
                isSelected -> ClawColors.PrimarySoft
                isRecommended -> ClawColors.AccentSoft.copy(alpha = 0.5f)
                else -> ClawColors.SurfaceElevated
            }
            val borderStroke = when {
                isSelected -> BorderStroke(1.5.dp, ClawColors.Primary)
                isRecommended -> BorderStroke(1.dp, ClawColors.AccentBorder)
                else -> ClawDimens.HairlineBorder
            }

            Surface(
                color = bgColor,
                shape = ClawDimens.NestedShape,
                border = borderStroke,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(ClawDimens.NestedShape)
                    .clickable(
                        enabled = enabled,
                        role = if (questionItem.isMultiSelect) Role.Checkbox else Role.RadioButton,
                        onClick = { onToggleOption(optNumber) }
                    )
                    .semantics { selected = isSelected }
                    .testTag("question_option_${questionItem.index}_$optNumber")
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    // Radio or Checkbox Indicator
                    if (questionItem.isMultiSelect) {
                        Box(
                            modifier = Modifier
                                .size(18.dp)
                                .clip(RoundedCornerShape(5.dp))
                                .background(if (isSelected) ClawColors.Primary else Color.Transparent)
                                .let { mod ->
                                    if (isSelected) mod
                                    else mod.background(ClawColors.Canvas.copy(alpha = 0.4f))
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            if (isSelected) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = null,
                                    tint = ClawColors.OnPrimary,
                                    modifier = Modifier.size(13.dp)
                                )
                            } else {
                                Surface(
                                    color = Color.Transparent,
                                    shape = RoundedCornerShape(5.dp),
                                    border = BorderStroke(1.2.dp, ClawColors.TextMuted),
                                    modifier = Modifier.fillMaxSize()
                                ) {}
                            }
                        }
                    } else {
                        Surface(
                            color = Color.Transparent,
                            shape = CircleShape,
                            border = BorderStroke(
                                width = if (isSelected) 1.6.dp else 1.2.dp,
                                color = if (isSelected) ClawColors.Primary else ClawColors.TextMuted
                            ),
                            modifier = Modifier.size(18.dp)
                        ) {
                            if (isSelected) {
                                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize()) {
                                    Box(
                                        modifier = Modifier
                                            .size(9.dp)
                                            .clip(CircleShape)
                                            .background(ClawColors.Primary)
                                    )
                                }
                            }
                        }
                    }

                    // 1..N Option Number Pill
                    Surface(
                        color = if (isSelected) ClawColors.Primary else ClawColors.Surface,
                        shape = RoundedCornerShape(5.dp),
                        border = if (isSelected) null else ClawDimens.HairlineBorder,
                    ) {
                        Text(
                            text = optNumber.toString(),
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Bold,
                                fontSize = 11.sp
                            ),
                            color = if (isSelected) ClawColors.OnPrimary else ClawColors.TextSecondary,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.5.dp)
                        )
                    }

                    // Option Label + Optional Description
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = opt.label,
                            style = MaterialTheme.typography.bodyMedium.copy(
                                fontWeight = if (isSelected || isRecommended) FontWeight.SemiBold else FontWeight.Normal
                            ),
                            color = ClawColors.TextPrimary
                        )
                        if (opt.description.isNotBlank()) {
                            Text(
                                text = opt.description,
                                style = MaterialTheme.typography.bodySmall,
                                color = ClawColors.TextSecondary
                            )
                        }
                    }

                    // Recommended Highlight Badge
                    if (isRecommended) {
                        Surface(
                            color = ClawColors.AccentSoft,
                            shape = ClawDimens.BadgeShape,
                            border = BorderStroke(1.dp, ClawColors.AccentBorder),
                            modifier = Modifier.testTag("question_option_recommended_${questionItem.index}_$optNumber")
                        ) {
                            Text(
                                text = "推荐",
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontSize = 10.5.sp,
                                    fontWeight = FontWeight.SemiBold
                                ),
                                color = ClawColors.Accent,
                                maxLines = 1,
                                softWrap = false,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                    }
                }
            }
        }

        // Custom Free-Text Input
        if (allowFreeText) {
            OutlinedTextField(
                value = freeText,
                onValueChange = onFreeTextChange,
                enabled = enabled,
                shape = ClawDimens.NestedShape,
                colors = clawTextFieldColors(),
                placeholder = {
                    Text(
                        text = "其他 / 输入自由文本回答...",
                        style = MaterialTheme.typography.bodySmall,
                        color = ClawColors.TextMuted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                maxLines = 3,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("question_free_text_${questionItem.index}")
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
private fun UserMessageBubble(
    msg: ChatMessageUi,
    symbolManifest: SymbolManifestState? = null,
    desktopOnline: Boolean,
    onCopyText: (String, String) -> Unit,
    onOpenFreeSelect: (String) -> Unit,
    onDirectFileDownload: (String, String) -> Unit,
) {
    val displayClean = remember(msg.text) { cleanDisplayProse(msg.text) }
    val detectedFiles = remember(msg.text) { extractDesktopFileLinks(msg.text) }
    val parsedStructured = remember(displayClean, msg.commands, symbolManifest) {
        parseStructuredMessageTokens(
            text = displayClean,
            serverCommands = msg.commands,
            manifest = symbolManifest,
        )
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.End
    ) {
        // Youthful cobalt-tinted rounded user bubble
        Surface(
            color = ClawColors.UserBubbleBg,
            contentColor = ClawColors.UserBubbleText,
            shape = RoundedCornerShape(18.dp, 6.dp, 18.dp, 18.dp),
            border = BorderStroke(1.dp, ClawColors.UserBubbleBorder),
            modifier = Modifier
                .widthIn(max = 310.dp)
                .clip(RoundedCornerShape(18.dp, 6.dp, 18.dp, 18.dp))
                .pointerInput(displayClean) {
                    detectTapGestures(onLongPress = { onOpenFreeSelect(displayClean) })
                }
                .semantics {
                    onLongClick(label = "自由选词") {
                        onOpenFreeSelect(displayClean)
                        true
                    }
                }
        ) {
            if (parsedStructured.bubbleCommandBadges.isNotEmpty()) {
                val bubbleIsDark = ClawColors.UserBubbleBg.luminance() < 0.48f
                Column(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp)
                ) {
                    FlowRow(
                        modifier = Modifier.testTag("user_bubble_command_badges"),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        parsedStructured.bubbleCommandBadges.forEach { badge ->
                            val cmdLower = badge.displayToken.removePrefix("/").removePrefix("$").lowercase()
                            val badgeIcon = when {
                                badge.kind == StructuredTokenKind.SKILL -> Icons.Rounded.AutoAwesome
                                cmdLower == "swarm" -> Icons.Rounded.Bolt
                                cmdLower == "goal" -> Icons.Rounded.Flag
                                else -> Icons.Rounded.Terminal
                            }
                            val badgeBg = if (bubbleIsDark) {
                                Color.Black.copy(alpha = 0.28f)
                            } else {
                                Color.White.copy(alpha = 0.78f)
                            }
                            val badgeBorder = when {
                                badge.kind == StructuredTokenKind.SKILL ->
                                    if (bubbleIsDark) ClawColors.BadgeCodexBorder else ClawColors.Primary.copy(alpha = 0.45f)
                                cmdLower == "swarm" ->
                                    if (bubbleIsDark) Color(0xFF93C5FD).copy(alpha = 0.55f) else ClawColors.Primary.copy(alpha = 0.45f)
                                else ->
                                    if (bubbleIsDark) ClawColors.Accent.copy(alpha = 0.65f) else ClawColors.Accent.copy(alpha = 0.50f)
                            }
                            val badgeIconTint = when {
                                badge.kind == StructuredTokenKind.SKILL ->
                                    if (bubbleIsDark) ClawColors.BadgeCodexText else ClawColors.Primary
                                cmdLower == "swarm" ->
                                    if (bubbleIsDark) Color(0xFF93C5FD) else ClawColors.Primary
                                else ->
                                    ClawColors.Accent
                            }

                            Surface(
                                color = badgeBg,
                                contentColor = ClawColors.UserBubbleText,
                                shape = RoundedCornerShape(6.dp),
                                border = BorderStroke(1.dp, badgeBorder),
                                modifier = Modifier.testTag("user_bubble_badge_${badge.displayToken}")
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Icon(
                                        imageVector = badgeIcon,
                                        contentDescription = null,
                                        tint = badgeIconTint,
                                        modifier = Modifier.size(12.dp)
                                    )
                                    Text(
                                        text = badge.displayToken,
                                        style = MaterialTheme.typography.labelMedium.copy(
                                            fontFamily = FontFamily.Monospace,
                                            fontWeight = FontWeight.SemiBold,
                                            fontSize = 12.sp,
                                        ),
                                        color = ClawColors.UserBubbleText,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }
                        }
                    }

                    if (parsedStructured.remainingBody.isNotBlank()) {
                        Text(
                            text = parsedStructured.remainingBody,
                            style = MaterialTheme.typography.bodyLarge,
                            color = ClawColors.UserBubbleText,
                        )
                    }
                }
            } else {
                Text(
                    text = displayClean,
                    style = MaterialTheme.typography.bodyLarge,
                    color = ClawColors.UserBubbleText,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                )
            }
        }

        if (detectedFiles.isNotEmpty()) {
            Spacer(Modifier.height(6.dp))
            detectedFiles.forEach { link ->
                InlineFileDownloadCard(
                    link = link,
                    desktopOnline = desktopOnline,
                    onDownload = { onDirectFileDownload(link.rawPath, link.label) }
                )
                Spacer(Modifier.height(4.dp))
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(top = 4.dp, end = 2.dp)
        ) {
            Text(
                text = "复制",
                style = MaterialTheme.typography.labelSmall,
                color = ClawColors.TextSecondary,
                modifier = Modifier.clickable { onCopyText(displayClean, "已复制消息文字") }
            )
            Text(
                text = "选词",
                style = MaterialTheme.typography.labelSmall,
                color = ClawColors.TextSecondary,
                modifier = Modifier.clickable { onOpenFreeSelect(displayClean) }
            )
            Text(
                text = formatShortTime(msg.ts),
                style = MaterialTheme.typography.labelSmall,
                color = ClawColors.TextMuted
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun AgentMessageCard(
    msg: ChatMessageUi,
    desktopOnline: Boolean,
    onCopyText: (String, String) -> Unit,
    onOpenFreeSelect: (String) -> Unit,
    onDirectFileDownload: (String, String) -> Unit,
) {
    var expandedTools by rememberSaveable(msg.id) { mutableStateOf(false) }
    val displayClean = remember(msg.text) { cleanDisplayProse(msg.text) }
    val detectedFiles = remember(msg.text) { extractDesktopFileLinks(msg.text) }

    Card(
        shape = ClawDimens.CardShape,
        colors = CardDefaults.cardColors(containerColor = ClawColors.Surface),
        border = ClawDimens.HairlineBorder,
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(
                onClick = {},
                onLongClick = { if (displayClean.isNotBlank()) onOpenFreeSelect(displayClean) }
            )
    ) {
        Column(
            modifier = Modifier.padding(ClawDimens.CardPadding),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (msg.toolSteps.isNotEmpty() || msg.thinkingSummary.isNotBlank()) {
                Surface(
                    color = ClawColors.SurfaceElevated,
                    shape = ClawDimens.NestedShape,
                    border = ClawDimens.HairlineBorder,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(ClawDimens.NestedShape)
                        .clickable { expandedTools = !expandedTools }
                ) {
                    Column(modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = if (msg.toolSteps.isNotEmpty()) "已执行 ${msg.toolSteps.size} 个步骤" else "思考过程摘要",
                                style = MaterialTheme.typography.labelMedium,
                                color = ClawColors.TextSecondary
                            )
                            Icon(
                                imageVector = if (expandedTools) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                                contentDescription = null,
                                tint = ClawColors.TextMuted,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                        if (expandedTools) {
                            Spacer(Modifier.height(6.dp))
                            if (msg.thinkingSummary.isNotBlank()) {
                                Text(
                                    text = msg.thinkingSummary,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = ClawColors.TextMuted
                                )
                                Spacer(Modifier.height(4.dp))
                            }
                            msg.toolSteps.forEach { step ->
                                Text(
                                    text = "· $step",
                                    fontSize = 11.sp,
                                    fontFamily = FontFamily.Monospace,
                                    color = ClawColors.TextSecondary
                                )
                            }
                        }
                    }
                }
            }

            if (msg.text.isNotBlank()) {
                FormattedMarkdownBlocks(
                    rawText = displayClean,
                    onCopyCode = { code -> onCopyText(code, "已复制代码片段") }
                )
            }

            if (detectedFiles.isNotEmpty()) {
                val primaryFiles = remember(detectedFiles) { detectedFiles.filter { it.priority <= 1 } }
                val codeFiles = remember(detectedFiles) { detectedFiles.filter { it.priority > 1 } }
                var expandCodeLinks by rememberSaveable(msg.id) { mutableStateOf(false) }

                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    primaryFiles.forEach { link ->
                        InlineFileDownloadCard(
                            link = link,
                            desktopOnline = desktopOnline,
                            onDownload = { onDirectFileDownload(link.rawPath, link.label) }
                        )
                    }
                    if (codeFiles.isNotEmpty()) {
                        Surface(
                            color = ClawColors.SurfaceElevated,
                            shape = ClawDimens.NestedShape,
                            border = ClawDimens.HairlineBorder,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(ClawDimens.NestedShape)
                                .clickable { expandCodeLinks = !expandCodeLinks }
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "引用的源码文件 (${codeFiles.size}) · 点击${if (expandCodeLinks) "收起" else "展开"}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = ClawColors.TextSecondary
                                )
                                Icon(
                                    imageVector = if (expandCodeLinks) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                                    contentDescription = null,
                                    tint = ClawColors.TextMuted,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                        }
                        if (expandCodeLinks) {
                            codeFiles.forEach { link ->
                                InlineFileDownloadCard(
                                    link = link,
                                    desktopOnline = desktopOnline,
                                    onDownload = { onDirectFileDownload(link.rawPath, link.label) }
                                )
                            }
                        }
                    }
                }
            }

            if (msg.status == "streaming") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(12.dp),
                        strokeWidth = 2.dp,
                        color = ClawColors.Accent
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "实时输出同步中...",
                        style = MaterialTheme.typography.labelSmall,
                        color = ClawColors.Accent
                    )
                }
            } else if (msg.status == "error") {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(Icons.Rounded.WarningAmber, contentDescription = null, tint = ClawColors.Error, modifier = Modifier.size(14.dp))
                    Text(
                        text = "该步骤执行报错",
                        style = MaterialTheme.typography.labelSmall,
                        color = ClawColors.Error
                    )
                }
            }

            HorizontalDivider(color = ClawColors.Border.copy(alpha = 0.6f), thickness = 1.dp)

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = formatShortTime(msg.ts),
                    style = MaterialTheme.typography.labelSmall,
                    color = ClawColors.TextMuted
                )
                if (displayClean.isNotBlank()) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "自由选词",
                            style = MaterialTheme.typography.labelSmall,
                            color = ClawColors.TextSecondary,
                            modifier = Modifier
                                .clip(ClawDimens.BadgeShape)
                                .clickable { onOpenFreeSelect(displayClean) }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        )
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .clip(ClawDimens.BadgeShape)
                                .clickable { onCopyText(displayClean, "已复制整条回复") }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        ) {
                            Icon(
                                Icons.Rounded.ContentCopy,
                                contentDescription = "复制全文",
                                tint = ClawColors.TextSecondary,
                                modifier = Modifier.size(13.dp)
                            )
                            Spacer(Modifier.width(4.dp))
                            Text(
                                text = "复制全文",
                                style = MaterialTheme.typography.labelSmall,
                                color = ClawColors.TextPrimary
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun InlineFileDownloadCard(
    link: DetectedDesktopFileLink,
    desktopOnline: Boolean,
    onDownload: () -> Unit,
) {
    val isApk = link.rawPath.endsWith(".apk", ignoreCase = true)
    Surface(
        color = ClawColors.SurfaceElevated,
        shape = ClawDimens.NestedShape,
        border = ClawDimens.HairlineBorder,
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = if (isApk) Icons.Rounded.Inventory2 else Icons.Rounded.Description,
                contentDescription = null,
                tint = ClawColors.Accent,
                modifier = Modifier.size(18.dp)
            )
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = link.label,
                    style = MaterialTheme.typography.labelMedium,
                    color = ClawColors.TextPrimary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = link.rawPath,
                    style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace,
                    color = ClawColors.TextMuted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            FilledTonalButton(
                onClick = onDownload,
                enabled = desktopOnline,
                shape = ClawDimens.BadgeShape,
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = ClawColors.Primary,
                    contentColor = ClawColors.OnPrimary,
                    disabledContainerColor = ClawColors.Surface,
                    disabledContentColor = ClawColors.TextMuted
                ),
                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                modifier = Modifier.height(32.dp)
            ) {
                Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(4.dp))
                Text(if (isApk) "下载安装包" else "下载", style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

@Composable
private fun FreeTextCopyDialog(
    text: String,
    onCopyAll: () -> Unit,
    onDismiss: () -> Unit,
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            shape = ClawDimens.CardShape,
            color = ClawColors.Surface,
            border = ClawDimens.HairlineBorder,
            modifier = Modifier
                .fillMaxWidth(0.94f)
                .height(500.dp)
        ) {
            Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("选择复制聊天文字", style = MaterialTheme.typography.titleMedium, color = ClawColors.TextPrimary)
                        Text(
                            text = "长按下方文字即可自由拖选复制，或点击一键复制全部",
                            style = MaterialTheme.typography.bodySmall,
                            color = ClawColors.TextSecondary
                        )
                    }
                    IconButton(onClick = onDismiss) {
                        Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = ClawColors.TextSecondary)
                    }
                }
                HorizontalDivider(color = ClawColors.Border, modifier = Modifier.padding(vertical = 10.dp))
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                ) {
                    SelectionContainer {
                        Text(
                            text = text,
                            style = MaterialTheme.typography.bodyLarge,
                            color = ClawColors.TextPrimary,
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End
                ) {
                    TextButton(onClick = onDismiss) {
                        Text("关闭", color = ClawColors.TextSecondary)
                    }
                    Spacer(Modifier.width(8.dp))
                    Button(
                        onClick = onCopyAll,
                        shape = ClawDimens.NestedShape,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = ClawColors.Primary,
                            contentColor = ClawColors.OnPrimary
                        )
                    ) {
                        Icon(Icons.Rounded.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("一键复制全部", style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }
    }
}

@Composable
private fun FormattedMarkdownBlocks(
    rawText: String,
    onCopyCode: (String) -> Unit,
) {
    val segments = remember(rawText) { splitCodeBlocks(rawText) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((isCode, content) in segments) {
            if (isCode) {
                Surface(
                    color = ClawColors.SurfaceCode,
                    shape = ClawDimens.NestedShape,
                    border = ClawDimens.HairlineBorder,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(ClawColors.SurfaceCodeHeader)
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "代码片段",
                                style = MaterialTheme.typography.labelSmall,
                                color = ClawColors.TextMuted
                            )
                            Text(
                                text = "复制代码",
                                style = MaterialTheme.typography.labelSmall,
                                color = ClawColors.Accent,
                                modifier = Modifier.clickable { onCopyCode(content) }
                            )
                        }
                        Text(
                            text = content,
                            color = ClawColors.TextPrimary,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 12.sp,
                            lineHeight = 18.sp,
                            modifier = Modifier
                                .horizontalScroll(rememberScrollState())
                                .padding(12.dp)
                        )
                    }
                }
            } else {
                Text(
                    text = content,
                    style = MaterialTheme.typography.bodyLarge,
                    color = ClawColors.TextPrimary
                )
            }
        }
    }
}

private fun splitCodeBlocks(text: String): List<Pair<Boolean, String>> {
    val result = mutableListOf<Pair<Boolean, String>>()
    val regex = Regex("```[a-zA-Z0-9_-]*\\n?([\\s\\S]*?)```")
    var lastIdx = 0
    for (m in regex.findAll(text)) {
        if (m.range.first > lastIdx) {
            val prose = text.substring(lastIdx, m.range.first).trim()
            if (prose.isNotEmpty()) result.add(false to prose)
        }
        val code = (m.groups[1]?.value ?: "").trimEnd()
        if (code.isNotEmpty()) result.add(true to code)
        lastIdx = m.range.last + 1
    }
    if (lastIdx < text.length) {
        val tail = text.substring(lastIdx).trim()
        if (tail.isNotEmpty()) result.add(false to tail)
    }
    return result
}

@Composable
private fun SubagentsList(subagents: List<SubagentUi>) {
    if (subagents.isEmpty()) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("当前会话未调用子代理", style = MaterialTheme.typography.bodyMedium, color = ClawColors.TextMuted)
        }
        return
    }

    LazyColumn(
        contentPadding = PaddingValues(ClawDimens.ScreenPadding),
        verticalArrangement = Arrangement.spacedBy(ClawDimens.ItemGap),
        modifier = Modifier.fillMaxSize()
    ) {
        itemsIndexed(subagents, key = { idx, sub -> "sub-$idx-${sub.id}" }) { _, sub ->
            Card(
                shape = ClawDimens.CardShape,
                colors = CardDefaults.cardColors(containerColor = ClawColors.Surface),
                border = ClawDimens.HairlineBorder,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(ClawDimens.CardPadding), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Rounded.SmartToy, contentDescription = null, tint = ClawColors.Accent, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = sub.role,
                                style = MaterialTheme.typography.titleSmall,
                                color = ClawColors.TextPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            SessionStatusDot(sub.status)
                            Spacer(Modifier.width(5.dp))
                            Text(statusLabel(sub.status), style = MaterialTheme.typography.labelSmall, color = ClawColors.TextSecondary)
                        }
                    }
                    Text(
                        text = "类型: ${sub.agentName} · 共 ${sub.stepCount} 步 · ${formatShortTime(sub.updatedAt)}",
                        style = MaterialTheme.typography.bodySmall,
                        color = ClawColors.TextMuted
                    )
                    if (sub.preview.isNotBlank()) {
                        Text(
                            text = sub.preview,
                            style = MaterialTheme.typography.bodySmall,
                            color = ClawColors.TextSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ArtifactsList(
    artifacts: List<ArtifactItemUi>,
    onPreview: (ArtifactItemUi) -> Unit,
    onDownload: (ArtifactItemUi) -> Unit,
) {
    if (artifacts.isEmpty()) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("当前会话暂无产物或文件变更", style = MaterialTheme.typography.bodyMedium, color = ClawColors.TextMuted)
        }
        return
    }

    LazyColumn(
        contentPadding = PaddingValues(ClawDimens.ScreenPadding),
        verticalArrangement = Arrangement.spacedBy(ClawDimens.ItemGap),
        modifier = Modifier.fillMaxSize()
    ) {
        itemsIndexed(artifacts, key = { idx, item -> "art-$idx-${item.artifactId}" }) { _, item ->
            Card(
                shape = ClawDimens.CardShape,
                colors = CardDefaults.cardColors(containerColor = ClawColors.Surface),
                border = ClawDimens.HairlineBorder,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(ClawDimens.CardPadding), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        val icon = when (item.kind) {
                            "image" -> Icons.Rounded.Image
                            "diff" -> Icons.Rounded.Code
                            else -> if (item.name.endsWith(".apk", ignoreCase = true)) Icons.Rounded.Inventory2 else Icons.Rounded.Description
                        }
                        Icon(icon, contentDescription = null, tint = ClawColors.Accent, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(10.dp))
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = item.name,
                                style = MaterialTheme.typography.titleSmall,
                                color = ClawColors.TextPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            if (item.kind == "diff") {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text("代码变更摘要", style = MaterialTheme.typography.labelSmall, color = ClawColors.TextMuted)
                                    Text("+${item.addLines}", style = MaterialTheme.typography.labelSmall, color = ClawColors.Success)
                                    Text("-${item.delLines}", style = MaterialTheme.typography.labelSmall, color = ClawColors.Error)
                                }
                            } else {
                                Text(
                                    text = "${formatFileSize(item.sizeBytes)} · ${formatShortTime(item.updatedAt)}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = ClawColors.TextMuted
                                )
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.End,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        OutlinedButton(
                            onClick = { onPreview(item) },
                            shape = ClawDimens.NestedShape,
                            border = ClawDimens.HairlineBorder,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Icon(Icons.Rounded.Visibility, contentDescription = null, tint = ClawColors.TextSecondary, modifier = Modifier.size(15.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(if (item.kind == "diff") "查看 Diff" else "预览", style = MaterialTheme.typography.labelMedium, color = ClawColors.TextPrimary)
                        }
                        Spacer(Modifier.width(8.dp))
                        FilledTonalButton(
                            onClick = { onDownload(item) },
                            shape = ClawDimens.NestedShape,
                            colors = ButtonDefaults.filledTonalButtonColors(
                                containerColor = ClawColors.Primary,
                                contentColor = ClawColors.OnPrimary
                            ),
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(15.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("下载到手机", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ArtifactPreviewDialog(
    preview: ArtifactPreviewState,
    onDismiss: () -> Unit,
    onDownload: () -> Unit,
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            color = ClawColors.Canvas,
            shape = ClawDimens.CardShape,
            border = ClawDimens.HairlineBorder,
            modifier = Modifier
                .fillMaxSize()
                .padding(12.dp)
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = preview.name,
                        style = MaterialTheme.typography.titleMedium,
                        color = ClawColors.TextPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (preview.canDownload && !preview.loading) {
                            Button(
                                onClick = onDownload,
                                shape = ClawDimens.NestedShape,
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = ClawColors.Primary,
                                    contentColor = ClawColors.OnPrimary
                                )
                            ) {
                                Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(4.dp))
                                Text("保存文件", style = MaterialTheme.typography.labelMedium)
                            }
                            Spacer(Modifier.width(6.dp))
                        }
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.Rounded.Close, contentDescription = "关闭预览", tint = ClawColors.TextSecondary)
                        }
                    }
                }
                HorizontalDivider(color = ClawColors.Border)

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(12.dp),
                    contentAlignment = Alignment.Center
                ) {
                    when {
                        preview.loading -> CircularProgressIndicator(color = ClawColors.Primary)
                        preview.error != null -> Text(preview.error, color = ClawColors.Error)
                        preview.kind == "image" && preview.imageBytes != null -> ZoomableImageView(preview.imageBytes)
                        preview.kind == "diff" && preview.textContent != null -> DiffCodeView(preview.textContent)
                        preview.textContent != null -> {
                            SelectionContainer {
                                Text(
                                    text = preview.textContent,
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 12.sp,
                                    lineHeight = 18.sp,
                                    color = ClawColors.TextPrimary,
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .verticalScroll(rememberScrollState())
                                )
                            }
                        }
                        else -> Text("该文件类型暂不支持直接渲染，请点击右上角保存到手机打开。", color = ClawColors.TextSecondary)
                    }
                }
            }
        }
    }
}

@Composable
private fun ZoomableImageView(bytes: ByteArray) {
    val bitmap by produceState<android.graphics.Bitmap?>(initialValue = null, bytes) {
        value = withContext(Dispatchers.Default) {
            runCatching {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                val maxDim = maxOf(bounds.outWidth, bounds.outHeight)
                while (maxDim / sample > 2560) {
                    sample *= 2
                }
                val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            }.getOrNull()
        }
    }

    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    val state = rememberTransformableState { zoomChange, offsetChange, _ ->
        scale = (scale * zoomChange).coerceIn(1f, 5f)
        offset = if (scale > 1f) offset + offsetChange else Offset.Zero
    }

    val bmp = bitmap
    if (bmp == null) {
        CircularProgressIndicator(color = ClawColors.Primary)
    } else {
        Image(
            bitmap = bmp.asImageBitmap(),
            contentDescription = "产物图片预览",
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer(
                    scaleX = scale,
                    scaleY = scale,
                    translationX = offset.x,
                    translationY = offset.y
                )
                .transformable(state = state)
        )
    }
}

@Composable
private fun DiffCodeView(diffText: String) {
    val palette = LocalClawPalette.current
    val annotated = remember(diffText, palette) {
        buildAnnotatedString {
            val lines = diffText.split("\n")
            lines.forEachIndexed { i, line ->
                val lineColor = when {
                    line.startsWith("+++") || line.startsWith("---") -> ClawColors.TextMuted
                    line.startsWith("@@") -> ClawColors.Info
                    line.startsWith("+") -> ClawColors.Success
                    line.startsWith("-") -> ClawColors.Error
                    else -> ClawColors.TextPrimary
                }
                withStyle(SpanStyle(color = lineColor)) {
                    append(line)
                }
                if (i < lines.lastIndex) append("\n")
            }
        }
    }
    Surface(
        color = ClawColors.SurfaceCode,
        shape = ClawDimens.NestedShape,
        border = ClawDimens.HairlineBorder,
        modifier = Modifier.fillMaxSize()
    ) {
        SelectionContainer {
            Text(
                text = annotated,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
                lineHeight = 18.sp,
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .horizontalScroll(rememberScrollState())
                    .padding(12.dp)
            )
        }
    }
}

@Composable
fun SourceBadge(source: String) {
    val norm = normalizeClientSource(source)
    val bg = when (norm) {
        "codex" -> ClawColors.BadgeCodexBg
        "dsh" -> ClawColors.BadgeDshBg
        else -> ClawColors.BadgeAgyBg
    }
    val border = when (norm) {
        "codex" -> ClawColors.BadgeCodexBorder
        "dsh" -> ClawColors.BadgeDshBorder
        else -> ClawColors.BadgeAgyBorder
    }
    val fg = when (norm) {
        "codex" -> ClawColors.BadgeCodexText
        "dsh" -> ClawColors.BadgeDshText
        else -> ClawColors.BadgeAgyText
    }
    val label = when (norm) {
        "codex" -> "Codex"
        "dsh" -> "DSH"
        else -> "AGY"
    }
    Surface(
        color = bg,
        contentColor = fg,
        shape = ClawDimens.BadgeShape,
        border = BorderStroke(1.dp, border),
        modifier = Modifier.testTag("source_badge_$norm")
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.5.dp)
        ) {
            ClientBrandIcon(
                source = norm,
                modifier = Modifier.size(12.dp)
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall.copy(
                    fontSize = 10.sp,
                    lineHeight = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                ),
                color = fg,
                maxLines = 1,
                softWrap = false
            )
        }
    }
}

@Composable
fun SessionStatusDot(status: String) {
    val color = when (status) {
        "running" -> ClawColors.Success
        "waiting_approval", "waiting_input" -> ClawColors.Warning
        "error" -> ClawColors.Error
        else -> ClawColors.TextMuted
    }
    Box(
        modifier = Modifier
            .size(8.dp)
            .clip(CircleShape)
            .background(color)
    )
}

fun statusLabel(status: String): String = when (status) {
    "running" -> "运行中"
    "waiting_approval" -> "等确认"
    "waiting_input" -> "等回答"
    "error" -> "报错"
    else -> "已完成"
}

fun formatShortTime(ts: Long): String {
    if (ts <= 0L) return ""
    val now = System.currentTimeMillis()
    val diff = now - ts
    return if (diff < 24 * 3600 * 1000L && diff >= -60_000L) {
        SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date(ts))
    } else {
        SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date(ts))
    }
}

fun formatFileSize(bytes: Long): String {
    if (bytes < 1024) return "${bytes} B"
    if (bytes < 1024 * 1024) return String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    return String.format(Locale.US, "%.2f MB", bytes / (1024.0 * 1024.0))
}

@Composable
private fun ModelPickerDialog(
    source: String,
    currentModelId: String,
    currentModelLabel: String,
    availableModels: List<ModelOptionUi>,
    desktopOnline: Boolean,
    onRefreshModels: () -> Unit,
    onSelect: (ModelOptionUi) -> Unit,
    onDismiss: () -> Unit,
) {
    var familyFilter by remember { mutableStateOf("ALL") }

    LaunchedEffect(availableModels.isEmpty(), desktopOnline) {
        if (availableModels.isEmpty() && desktopOnline) {
            onRefreshModels()
        }
    }

    val categories = remember(source) {
        when (source.lowercase()) {
            "codex" -> listOf(
                "ALL" to "全部",
                "SOL" to "GPT-6 Sol",
                "ASTRA" to "GPT-6 Astra",
                "GPT5" to "GPT-5 系列"
            )
            "dsh" -> listOf(
                "ALL" to "全部",
                "DS_PRO" to "V4-Pro",
                "DS_FLASH" to "V4.1-Flash"
            )
            else -> listOf(
                "ALL" to "全部",
                "CARBON" to "4 Carbon",
                "NEON" to "4 Neon",
                "ARGON" to "4 Argon",
                "HYDROGEN" to "4 Hydrogen",
                "FLASH" to "3.x / Flash",
                "CLAUDE" to "Claude / GPT"
            )
        }
    }

    val filtered = remember(availableModels, familyFilter) {
        when (familyFilter) {
            "DS_PRO" -> availableModels.filter { it.label.contains("Pro", ignoreCase = true) || it.modelId.contains("pro", ignoreCase = true) }
            "DS_FLASH" -> availableModels.filter { it.label.contains("Flash", ignoreCase = true) || it.modelId.contains("flash", ignoreCase = true) }
            "SOL" -> availableModels.filter { it.label.contains("Sol", ignoreCase = true) || it.modelId.contains("sol", ignoreCase = true) }
            "ASTRA" -> availableModels.filter { it.label.contains("Astra", ignoreCase = true) || it.modelId.contains("astra", ignoreCase = true) }
            "GPT5" -> availableModels.filter { it.label.contains("GPT-5", ignoreCase = true) || it.modelId.contains("gpt-5", ignoreCase = true) }
            "CARBON" -> availableModels.filter { it.label.contains("Carbon", ignoreCase = true) }
            "ARGON" -> availableModels.filter { it.label.contains("Argon", ignoreCase = true) }
            "NEON" -> availableModels.filter { it.label.contains("Neon", ignoreCase = true) }
            "HYDROGEN" -> availableModels.filter { it.label.contains("Hydrogen", ignoreCase = true) }
            "FLASH" -> availableModels.filter {
                it.label.contains("Flash", ignoreCase = true) ||
                    it.label.contains("Gemini 3", ignoreCase = true) ||
                    it.label.contains("Gemini 2", ignoreCase = true)
            }
            "CLAUDE" -> availableModels.filter {
                it.label.contains("Claude", ignoreCase = true) ||
                    it.label.contains("GPT", ignoreCase = true)
            }
            else -> availableModels
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            shape = ClawDimens.CardShape,
            color = ClawColors.Surface,
            border = ClawDimens.HairlineBorder,
            modifier = Modifier
                .fillMaxWidth(0.94f)
                .height(540.dp)
        ) {
            Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("切换任务模型", style = MaterialTheme.typography.titleMedium, color = ClawColors.TextPrimary)
                        Text(
                            text = "当前：${currentModelLabel.ifBlank { "默认模型" }}",
                            style = MaterialTheme.typography.bodySmall,
                            color = ClawColors.TextSecondary
                        )
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = onRefreshModels) {
                            Icon(Icons.Rounded.Refresh, contentDescription = "刷新模型列表", tint = ClawColors.TextSecondary)
                        }
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = ClawColors.TextSecondary)
                        }
                    }
                }

                if (categories.size > 1) {
                    val chipColors = FilterChipDefaults.filterChipColors(
                        containerColor = ClawColors.SurfaceElevated,
                        labelColor = ClawColors.TextSecondary,
                        selectedContainerColor = ClawColors.Primary,
                        selectedLabelColor = ClawColors.OnPrimary,
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(vertical = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        categories.forEach { (key, label) ->
                            FilterChip(
                                selected = familyFilter == key,
                                onClick = { familyFilter = key },
                                colors = chipColors,
                                border = FilterChipDefaults.filterChipBorder(
                                    enabled = true,
                                    selected = familyFilter == key,
                                    borderColor = ClawColors.Border,
                                    selectedBorderColor = ClawColors.Primary
                                ),
                                label = { Text(label, style = MaterialTheme.typography.labelMedium) }
                            )
                        }
                    }
                }

                HorizontalDivider(color = ClawColors.Border, modifier = Modifier.padding(vertical = 4.dp))

                if (filtered.isEmpty()) {
                    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(
                                text = if (availableModels.isEmpty()) "正在从桌面读取实时模型列表..." else "该分类下暂无模型",
                                style = MaterialTheme.typography.bodySmall,
                                color = ClawColors.TextMuted
                            )
                            Spacer(Modifier.height(10.dp))
                            OutlinedButton(
                                onClick = onRefreshModels,
                                shape = ClawDimens.NestedShape,
                                border = ClawDimens.HairlineBorder
                            ) {
                                Text("重新拉取", color = ClawColors.TextPrimary)
                            }
                        }
                    }
                } else {
                    LazyColumn(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        contentPadding = PaddingValues(vertical = 6.dp)
                    ) {
                        itemsIndexed(filtered, key = { idx, item -> "${item.modelId}-$idx" }) { _, item ->
                            val isSelected = item.modelId == currentModelId ||
                                item.label.equals(currentModelLabel, ignoreCase = true) ||
                                (currentModelId.isNotBlank() && !currentModelId.contains('#') && item.modelId == "$currentModelId#high")

                            Card(
                                shape = ClawDimens.NestedShape,
                                colors = CardDefaults.cardColors(
                                    containerColor = if (isSelected) ClawColors.AccentSoft else ClawColors.SurfaceElevated
                                ),
                                border = if (isSelected) BorderStroke(1.dp, ClawColors.AccentBorder) else ClawDimens.HairlineBorder,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(ClawDimens.NestedShape)
                                    .clickable(enabled = desktopOnline) { onSelect(item) }
                            ) {
                                Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text(
                                            text = item.label,
                                            style = MaterialTheme.typography.titleSmall,
                                            color = ClawColors.TextPrimary,
                                            modifier = Modifier.weight(1f)
                                        )
                                        if (item.remainingPercent != null) {
                                            Surface(
                                                color = ClawColors.Surface,
                                                shape = ClawDimens.BadgeShape,
                                                border = ClawDimens.HairlineBorder
                                            ) {
                                                Text(
                                                    text = "余 ${item.remainingPercent}%",
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = ClawColors.TextSecondary,
                                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                                                )
                                            }
                                        }
                                        if (isSelected) {
                                            Text(
                                                text = "当前使用",
                                                style = MaterialTheme.typography.labelSmall,
                                                color = ClawColors.Accent
                                            )
                                        } else if (item.tag.isNotBlank()) {
                                            Text(
                                                text = item.tag,
                                                style = MaterialTheme.typography.labelSmall,
                                                color = ClawColors.TextMuted
                                            )
                                        }
                                    }
                                    if (item.description.isNotBlank()) {
                                        Spacer(Modifier.height(3.dp))
                                        Text(
                                            text = item.description,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = ClawColors.TextSecondary,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
