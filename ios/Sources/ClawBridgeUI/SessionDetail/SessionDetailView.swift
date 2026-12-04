import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ClawBridgeProtocol
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Full-Screen Session Detail Screen (`SessionDetailView`), 1:1 aligned with Android `SessionDetailScreen.kt`:
/// - Top bar (Back sends `session.close` + saves draft & scroll anchor, title, status, Day/Night toggle, Refresh)
/// - 3.0s Auto-Dismiss Transient Banners (`actionFeedback`, `uploadStatus`, `downloadStatus`)
/// - Session-scoped `PendingApprovalCard` stack
/// - `ModelSwitcherStrip` + `ModelPickerSheet`
/// - 3 Sub-Tabs (`消息流 (N)` | `子代理 (N)` | `产物与 Diff (N)`)
/// - Collapsible `SessionMetricsBar` (TTFT, Decode TPS, E2E TPS, Cache Hit %, Context Bar, USD Estimated Cost)
/// - `ChatComposerBar` (`PhotosPicker` + `.fileImporter` + `仅存电脑` + Quick Command Capsules + 0ms Persistent Draft)
public struct SessionDetailView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject public var viewModel: ClawBridgeUIViewModel
    public let detail: UISessionDetailSnapshot

    @State private var subTab: Int = 0
    @State private var draftMessage: String = ""
    @State private var stagedAttachment: UIStagedAttachment? = nil
    @State private var showModelPicker: Bool = false
    @State private var freeCopyText: String? = nil
    @State private var metricsExpanded: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var copyToastBanner: String? = nil
    @State private var initialScrollRestored: Bool = false
    @State private var lastVisibleMessageId: String = ""

    #if canImport(PhotosUI)
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    #endif

    public init(viewModel: ClawBridgeUIViewModel, detail: UISessionDetailSnapshot) {
        self.viewModel = viewModel
        self.detail = detail
    }

    private var sessionApprovals: [UIPendingApprovalItem] {
        viewModel.pendingApprovals.filter { $0.sessionId == detail.session.id || $0.sessionId.isEmpty }
    }

    private var validMetrics: UISessionMetricsSnapshot? {
        guard let m = viewModel.activeMetrics,
              (m.sessionId.isEmpty || m.sessionId == detail.session.id),
              m.hasDisplayableMetrics else {
            return nil
        }
        return m
    }

    public var body: some View {
        let canBio = viewModel.appSettings.hasPin
            && viewModel.appSettings.biometricUnlockEnabled
            && viewModel.appSettings.isHardwareBiometryAvailable

        VStack(spacing: 0) {
            // Top Chrome Bar
            detailTopBar
            Divider().overlay(palette.border)

            // 3.0s Auto-Dismiss Action / Copy Feedback Banner
            if let banner = viewModel.actionFeedback.banner ?? copyToastBanner {
                let isErr = viewModel.actionFeedback.banner != nil ? viewModel.actionFeedback.isError : false
                HStack(spacing: 8) {
                    Image(systemName: isErr ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isErr ? palette.error : palette.accent)
                    Text(banner)
                        .font(.system(size: 12))
                        .foregroundStyle(isErr ? palette.error : palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        copyToastBanner = nil
                        viewModel.onClearActionFeedbackHandler()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(isErr ? palette.errorBg : palette.accentSoft)
                .accessibilityIdentifier("chat_action_banner")
                Divider().overlay(isErr ? palette.errorBorder : palette.accentBorder)
            }

            // Upload Progress / Completion Banner
            if viewModel.uploadStatus.active || viewModel.uploadStatus.message != nil || viewModel.uploadStatus.error != nil {
                uploadBannerView
            }

            // Download Progress / Completion Banner
            if viewModel.downloadStatus.active || viewModel.downloadStatus.savedMessage != nil || viewModel.downloadStatus.error != nil {
                downloadBannerView
            }

            // Session-scoped Pending Approvals
            if !sessionApprovals.isEmpty {
                VStack(spacing: 8) {
                    ForEach(sessionApprovals) { appr in
                        PendingApprovalCard(
                            item: appr,
                            desktopOnline: viewModel.desktopOnline,
                            canUseBiometricShortcut: canBio,
                            onApproveClick: { viewModel.onRequestApproveItemHandler(appr) },
                            onRejectClick: { viewModel.onRequestRejectItemHandler(appr) }
                        )
                    }
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 8)
            }

            // Compact Model Switcher Strip
            modelSwitcherStrip

            // 3 Sub-Tabs Strip (`消息流` | `子代理` | `产物与 Diff`)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ClawCompactFilterPill(
                        label: "消息流 (\(detail.messages.count))",
                        selected: subTab == 0,
                        identifier: "subtab_messages"
                    ) { subTab = 0 }
                    ClawCompactFilterPill(
                        label: "子代理 (\(detail.subagents.count))",
                        selected: subTab == 1,
                        identifier: "subtab_subagents"
                    ) { subTab = 1 }
                    ClawCompactFilterPill(
                        label: "产物与 Diff (\(detail.artifacts.count))",
                        selected: subTab == 2,
                        identifier: "subtab_artifacts"
                    ) { subTab = 2 }
                }
                .padding(.horizontal, ClawDimens.screenPadding)
                .padding(.vertical, 4)
            }

            // Main Sub-Tab Body
            if detail.loading && detail.messages.isEmpty {
                Spacer()
                ProgressView().tint(palette.primary)
                Spacer()
            } else {
                Group {
                    switch subTab {
                    case 0:
                        messageStreamBody
                    case 1:
                        subagentsListBody
                    default:
                        artifactsListBody
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Collapsible Real-Time TPS / Context / USD Cost Bar
            if let validMetrics {
                SessionMetricsBarView(
                    metrics: validMetrics,
                    expanded: metricsExpanded,
                    onToggleExpand: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            metricsExpanded.toggle()
                        }
                    }
                )
            }

            // Bottom Chat Composer Bar
            chatComposerBottomBar
        }
        .background(palette.canvas)
        .onAppear {
            draftMessage = viewModel.sessionDrafts[detail.session.id] ?? ""
        }
        .onDisappear {
            viewModel.onSaveSessionDraftHandler(detail.session.id, draftMessage)
            if !lastVisibleMessageId.isEmpty,
               let idx = detail.messages.firstIndex(where: { $0.id == lastVisibleMessageId }) {
                viewModel.onSaveScrollPositionHandler(detail.session.id, lastVisibleMessageId, idx, 0)
            }
        }
        // 3.0s Auto-Dismiss Timers for Transient Banners
        .task(id: "\(viewModel.actionFeedback.seq):\(viewModel.actionFeedback.banner ?? "")") {
            guard viewModel.actionFeedback.banner != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            viewModel.onClearActionFeedbackHandler()
        }
        .task(id: "\(viewModel.uploadStatus.active):\(viewModel.uploadStatus.message ?? ""):\(viewModel.uploadStatus.error ?? "")") {
            guard !viewModel.uploadStatus.active,
                  (viewModel.uploadStatus.message != nil || viewModel.uploadStatus.error != nil) else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            viewModel.onClearUploadBannerHandler()
        }
        .task(id: "\(viewModel.downloadStatus.active):\(viewModel.downloadStatus.savedMessage ?? ""):\(viewModel.downloadStatus.error ?? "")") {
            guard !viewModel.downloadStatus.active,
                  (viewModel.downloadStatus.savedMessage != nil || viewModel.downloadStatus.error != nil) else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            viewModel.onClearDownloadBannerHandler()
        }
        .sheet(isPresented: $showModelPicker) {
            ModelPickerSheet(
                source: detail.session.source,
                currentModelId: detail.session.currentModelId,
                currentModelLabel: detail.session.currentModelLabel,
                availableModels: detail.availableModels,
                desktopOnline: viewModel.desktopOnline,
                onRefreshModels: { viewModel.onRefreshModelsHandler(true) },
                onSelect: { chosen in
                    showModelPicker = false
                    viewModel.onSelectSessionModelHandler(chosen)
                },
                onDismiss: { showModelPicker = false }
            )
            .environment(\.clawPalette, palette)
        }
        .sheet(item: $viewModel.previewState) { prev in
            ArtifactPreviewSheet(
                preview: prev,
                onDownloadAndExport: {
                    viewModel.onDownloadArtifactHandler(prev.artifactId, prev.name)
                },
                onDismiss: { viewModel.onDismissArtifactPreviewHandler() }
            )
            .environment(\.clawPalette, palette)
        }
        .sheet(isPresented: Binding(
            get: { freeCopyText != nil },
            set: { if !$0 { freeCopyText = nil } }
        )) {
            if let text = freeCopyText {
                FreeTextCopySheet(
                    text: text,
                    onCopyAll: {
                        copyToPasteboard(text, toast: "已复制整条消息")
                        freeCopyText = nil
                    },
                    onDismiss: { freeCopyText = nil }
                )
                .environment(\.clawPalette, palette)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let pickedURL = urls.first {
                if let att = viewModel.onInspectPickedFileHandler(pickedURL, false) {
                    stagedAttachment = att
                }
            }
        }
        #if canImport(PhotosUI)
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self), !data.isEmpty {
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("photo_\(Int(Date().timeIntervalSince1970)).jpg")
                    try? data.write(to: tempURL, options: [.atomic])
                    if let att = viewModel.onInspectPickedFileHandler(tempURL, true) {
                        stagedAttachment = att
                    } else {
                        stagedAttachment = UIStagedAttachment(
                            fileURL: tempURL,
                            fileName: tempURL.lastPathComponent,
                            mimeType: "image/jpeg",
                            sizeBytes: Int64(data.count),
                            isImage: true
                        )
                    }
                }
                selectedPhotoItem = nil
            }
        }
        #endif
    }

    // MARK: - Top Bar & Model Strip

    private var detailTopBar: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.onSaveSessionDraftHandler(detail.session.id, draftMessage)
                viewModel.onCloseActiveSessionHandler()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_detail_back")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ClawSourceBadge(source: detail.session.source)
                    Text(detail.session.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    ClawSessionStatusDot(status: detail.session.status)
                    Text(
                        "\(ClawDisplayHelpers.statusLabel(detail.session.status)) · \(detail.session.project)"
                            + ((detail.syncing && !detail.messages.isEmpty) ? " · 同步中" : "")
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                }
            }

            Spacer()

            Button {
                viewModel.onToggleDarkModeHandler()
            } label: {
                Image(systemName: viewModel.appSettings.themeConfig.isDarkMode ? "sun.max.fill" : "moon.stars.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(viewModel.appSettings.themeConfig.isDarkMode ? palette.warning : palette.primary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat_quick_theme_toggle")

            Button {
                viewModel.onRefreshActiveSessionHandler()
            } label: {
                if detail.syncing && !detail.messages.isEmpty {
                    ProgressView().scaleEffect(0.75).frame(width: 34, height: 34)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 34, height: 34)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.chromeBar)
    }

    private var modelSwitcherStrip: some View {
        Button {
            if detail.availableModels.isEmpty {
                viewModel.onRefreshModelsHandler(true)
            }
            showModelPicker = true
        } label: {
            HStack {
                Image(systemName: "cpu")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(detail.session.currentModelLabel.isEmpty ? "默认模型" : detail.session.currentModelLabel)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(viewModel.desktopOnline ? "切换模型" : "桌面离线")
                    .font(.system(size: 11))
                    .foregroundStyle(viewModel.desktopOnline ? palette.textSecondary : palette.textMuted)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.desktopOnline)
        .padding(.horizontal, ClawDimens.screenPadding)
        .padding(.vertical, 6)
    }

    // MARK: - Upload & Download Banners

    private var uploadBannerView: some View {
        let st = viewModel.uploadStatus
        let isErr = st.error != nil
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(
                        st.active
                            ? "正在上传 \(st.fileName) (\(Int(st.progress * 100))%)..."
                            : (st.error ?? st.message ?? "上传完成")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(isErr ? palette.error : palette.textPrimary)
                    Spacer()
                    if !st.active {
                        Button {
                            viewModel.onClearUploadBannerHandler()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if st.active {
                    ProgressView(value: min(max(st.progress, 0), 1))
                        .tint(palette.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(isErr ? palette.errorBg : palette.accentSoft)
            Divider().overlay(isErr ? palette.errorBorder : palette.accentBorder)
        }
        .accessibilityIdentifier("chat_upload_banner")
    }

    private var downloadBannerView: some View {
        let st = viewModel.downloadStatus
        let isErr = st.error != nil
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(
                        st.active
                            ? "正在下载 \(st.fileName) (\(Int(st.progress * 100))%)..."
                            : (st.error ?? st.savedMessage ?? "下载完成")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(isErr ? palette.error : palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !st.active, let savedURL = st.savedFileURL {
                        Button {
                            viewModel.onOpenDownloadedFileHandler(savedURL, st.mimeType)
                        } label: {
                            Text(st.isExecutablePackageBlockedOnIOS ? "导出分享 (iOS禁装APK)" : "预览 / 导出")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.onPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.primary))
                        }
                        .buttonStyle(.plain)
                    }

                    if !st.active {
                        Button {
                            viewModel.onClearDownloadBannerHandler()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if st.active {
                    ProgressView(value: min(max(st.progress, 0), 1))
                        .tint(palette.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(isErr ? palette.errorBg : palette.surfaceElevated)
            Divider().overlay(isErr ? palette.errorBorder : palette.border)
        }
        .accessibilityIdentifier("chat_download_banner")
    }

    // MARK: - Sub-Tab 0: Message Stream

    @ViewBuilder
    private var messageStreamBody: some View {
        if detail.messages.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("项目工作区已就绪")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("在下方发送第一条开发指令，即可在电脑对应项目目录开始执行")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(detail.messages) { msg in
                                Group {
                                    if msg.role == "user" {
                                        UserMessageBubbleView(
                                            msg: msg,
                                            desktopOnline: viewModel.desktopOnline,
                                            onCopy: { txt in copyToPasteboard(txt, toast: "已复制消息文字") },
                                            onFreeSelect: { txt in freeCopyText = txt },
                                            onDirectDownload: { path, name in
                                                viewModel.onDirectFileDownloadHandler(path, name)
                                            }
                                        )
                                    } else {
                                        AgentMessageCardView(
                                            msg: msg,
                                            desktopOnline: viewModel.desktopOnline,
                                            onCopy: { txt, label in copyToPasteboard(txt, toast: label) },
                                            onFreeSelect: { txt in freeCopyText = txt },
                                            onDirectDownload: { path, name in
                                                viewModel.onDirectFileDownloadHandler(path, name)
                                            }
                                        )
                                    }
                                }
                                .id(msg.id)
                                .onAppear {
                                    lastVisibleMessageId = msg.id
                                }
                            }
                        }
                        .padding(.horizontal, ClawDimens.screenPadding)
                        .padding(.vertical, 14)
                    }
                    .onAppear {
                        guard !initialScrollRestored else { return }
                        initialScrollRestored = true
                        if let saved = viewModel.onLoadScrollPositionHandler(detail.session.id),
                           detail.messages.contains(where: { $0.id == saved.anchorMessageId }) {
                            proxy.scrollTo(saved.anchorMessageId, anchor: .top)
                        } else if let last = detail.messages.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .onChange(of: detail.messages.last?.text) { _ in
                        if let last = detail.messages.last, lastVisibleMessageId == last.id || detail.messages.count <= 2 {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }

                    if detail.messages.count > 3, let last = detail.messages.last, lastVisibleMessageId != last.id {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 12, weight: .bold))
                                Text("最新消息")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(palette.surfaceElevated))
                            .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(14)
                    }
                }
            }
        }
    }

    // MARK: - Sub-Tab 1 & 2: Subagents & Artifacts

    @ViewBuilder
    private var subagentsListBody: some View {
        if detail.subagents.isEmpty {
            Text("当前会话未调用子代理")
                .font(.system(size: 13.5))
                .foregroundStyle(palette.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: ClawDimens.itemGap) {
                    ForEach(detail.subagents) { sub in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "cpu")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                Text(sub.role)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                ClawSessionStatusDot(status: sub.status)
                                Text(ClawDisplayHelpers.statusLabel(sub.status))
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            Text("类型: \(sub.agentName) · 共 \(sub.stepCount) 步 · \(ClawDisplayHelpers.formatShortTime(sub.updatedAt))")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                            if !sub.preview.isEmpty {
                                Text(sub.preview)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(ClawDimens.cardPadding)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                }
                .padding(ClawDimens.screenPadding)
            }
        }
    }

    @ViewBuilder
    private var artifactsListBody: some View {
        if detail.artifacts.isEmpty {
            Text("当前会话暂无产物或文件变更")
                .font(.system(size: 13.5))
                .foregroundStyle(palette.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: ClawDimens.itemGap) {
                    ForEach(detail.artifacts) { item in
                        let sfIcon: String = {
                            if item.kind == "image" { return "photo" }
                            if item.kind == "diff" { return "chevron.left.forwardslash.chevron.right" }
                            if item.name.lowercased().hasSuffix(".apk") { return "shippingbox.fill" }
                            return "doc.text.fill"
                        }()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: sfIcon)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    if item.kind == "diff" {
                                        HStack(spacing: 8) {
                                            Text("代码变更摘要")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.textMuted)
                                            Text("+\(item.addLines)")
                                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(palette.success)
                                            Text("-\(item.delLines)")
                                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(palette.error)
                                        }
                                    } else {
                                        Text("\(ClawDisplayHelpers.formatFileSize(item.sizeBytes)) · \(ClawDisplayHelpers.formatShortTime(item.updatedAt))")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textMuted)
                                    }
                                }
                                Spacer()
                            }

                            HStack(spacing: 8) {
                                Spacer()
                                Button {
                                    viewModel.onRequestArtifactPreviewHandler(item)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "eye")
                                            .font(.system(size: 12))
                                        Text(item.kind == "diff" ? "查看 Diff" : "预览")
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    viewModel.onDownloadArtifactHandler(item.artifactId, item.name)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.down.to.line")
                                            .font(.system(size: 12, weight: .semibold))
                                        Text("下载到手机")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    .foregroundStyle(palette.onPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(ClawDimens.cardPadding)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                }
                .padding(ClawDimens.screenPadding)
            }
        }
    }

    // MARK: - Bottom Chat Composer Bar

    private var chatComposerBottomBar: some View {
        let sending = viewModel.actionFeedback.sending || viewModel.uploadStatus.active
        let canSend = viewModel.desktopOnline
            && !sending
            && (!draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stagedAttachment != nil)

        return VStack(spacing: 0) {
            Divider().overlay(palette.border)

            VStack(alignment: .leading, spacing: 8) {
                if !viewModel.desktopOnline {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.warning)
                        Text("桌面桥当前离线，回复、传文件与快捷指令已禁用")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.warning)
                    }
                }

                // Staged Photo / File Preview Strip ("仅存电脑" vs send with prompt)
                if let att = stagedAttachment {
                    HStack(spacing: 8) {
                        Image(systemName: att.isImage ? "photo" : "paperclip")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(att.fileName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Text("\(att.isImage ? "图片直传会话" : "文件实时上传") · \(ClawDisplayHelpers.formatFileSize(att.sizeBytes))")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textMuted)
                        }
                        Spacer()
                        Button {
                            viewModel.onGateWriteActionHandler(
                                "确认上传文件到电脑",
                                "即将上传「\(att.fileName)」到电脑当前项目目录"
                            ) {
                                stagedAttachment = nil
                                viewModel.onUploadAttachmentHandler(att, false, "")
                            }
                        } label: {
                            Text("仅存电脑")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.desktopOnline || sending)

                        Button {
                            stagedAttachment = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }

                // Zero-Emoji SF Symbol Capsules: 发图片 | 传文件 | 继续 | 按计划开工 | 先汇报进度
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        #if canImport(PhotosUI)
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            composerActionChipLabel(title: "发图片", sfSymbol: "photo")
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.desktopOnline || sending)
                        #endif

                        Button {
                            showFileImporter = true
                        } label: {
                            composerActionChipLabel(title: "传文件", sfSymbol: "arrow.up.doc")
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.desktopOnline || sending)

                        ForEach([
                            (QuickCommandKey.continue, "继续", "play.fill"),
                            (QuickCommandKey.startPlan, "按计划开工", "bolt.fill"),
                            (QuickCommandKey.reportProgress, "先汇报进度", "chart.bar.doc.horizontal"),
                        ], id: \.0) { key, title, symbol in
                            Button {
                                viewModel.onGateWriteActionHandler(
                                    "确认发送快捷指令",
                                    "即将发送快捷指令：\(title)"
                                ) {
                                    viewModel.onSendQuickCommandHandler(key)
                                }
                            } label: {
                                composerActionChipLabel(title: title, sfSymbol: symbol)
                            }
                            .buttonStyle(.plain)
                            .disabled(!viewModel.desktopOnline || sending)
                        }
                    }
                }

                // Multi-line Persistent Draft Input + Circular 48pt Send Button
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(
                        !viewModel.desktopOnline
                            ? "桌面离线，禁止发送"
                            : (stagedAttachment != nil ? "可补充说明后发送（或点上方仅存电脑）..." : "发送消息给当前会话..."),
                        text: Binding(
                            get: { draftMessage },
                            set: { next in
                                draftMessage = next
                                viewModel.onSaveSessionDraftHandler(detail.session.id, next)
                            }
                        ),
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.pillRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.pillRadius).strokeBorder(palette.border, lineWidth: 1))
                    .disabled(!viewModel.desktopOnline || sending)
                    .accessibilityIdentifier("chat_composer_input")

                    Button {
                        let trimmed = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let att = stagedAttachment {
                            viewModel.onGateWriteActionHandler(
                                att.isImage ? "确认发送图片到电脑会话" : "确认上传文件并发送消息",
                                "即将发送「\(att.fileName)」到桌面会话"
                            ) {
                                stagedAttachment = nil
                                draftMessage = ""
                                viewModel.onClearSessionDraftHandler(detail.session.id)
                                viewModel.onUploadAttachmentHandler(att, true, trimmed)
                            }
                        } else if !trimmed.isEmpty {
                            viewModel.onGateWriteActionHandler(
                                "确认发送消息",
                                "请输入安全 PIN 后发送消息"
                            ) {
                                draftMessage = ""
                                viewModel.onClearSessionDraftHandler(detail.session.id)
                                viewModel.onSendChatHandler(trimmed)
                            }
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(canSend ? palette.primary : palette.surfaceElevated)
                                .frame(width: 48, height: 48)
                            if sending {
                                ProgressView().tint(palette.onPrimary)
                            } else {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(canSend ? palette.onPrimary : palette.textMuted)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityIdentifier("chat_composer_send_btn")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.chromeBar)
        }
    }

    @ViewBuilder
    private func composerActionChipLabel(title: String, sfSymbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: sfSymbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
    }

    private func copyToPasteboard(_ text: String, toast: String) {
        guard !text.isEmpty else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copyToastBanner = toast
    }
}

// MARK: - Message Bubbles, Markdown Code Blocks, File Links, Metrics Bar & Model Picker

private struct DetectedFileLinkItem: Identifiable, Equatable {
    var id: String { rawPath.lowercased() }
    let label: String
    let rawPath: String
    let priority: Int
}

private enum MessageFormattingHelper {
    static func extractFileLinks(_ rawText: String) -> [DetectedFileLinkItem] {
        guard !rawText.isEmpty else { return [] }
        var found: [DetectedFileLinkItem] = []
        var seen: Set<String> = []

        if let mdRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((file:///[^)\s]+)\)"#, options: [.caseInsensitive]) {
            let ns = rawText as NSString
            for match in mdRegex.matches(in: rawText, range: NSRange(location: 0, length: ns.length)) {
                let label = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawURL = ns.substring(with: match.range(at: 2))
                    .replacingOccurrences(of: #"#L\d+(?:-L?\d+)?$"#, with: "", options: [.regularExpression, .caseInsensitive])
                let stripped = String(rawURL.dropFirst("file:///".count))
                let decoded = stripped.removingPercentEncoding ?? stripped
                let fileName = decoded.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? decoded
                if fileName.contains(".") {
                    let key = decoded.lowercased().replacingOccurrences(of: "\\", with: "/")
                    if seen.insert(key).inserted {
                        found.append(DetectedFileLinkItem(
                            label: label.isEmpty ? fileName : label,
                            rawPath: decoded,
                            priority: classifyPriority(decoded)
                        ))
                    }
                }
            }
        }

        let winPattern = #"(?<![A-Za-z0-9_/\\])([A-Za-z]:[/\\][^\s"'<>|`*?\r\n()]+?\.(?:apk|zip|7z|rar|pdf|png|jpg|jpeg|webp|gif|mp4|mp3|md|txt|json|csv|docx|xlsx|pptx|html|log|exe|msi))(?![A-Za-z0-9])"#
        if let winRegex = try? NSRegularExpression(pattern: winPattern, options: [.caseInsensitive]) {
            let strippedText = rawText.replacingOccurrences(of: #"\[([^\]]+)\]\((file:///[^)\s]+)\)"#, with: " ", options: .regularExpression)
            let ns = strippedText as NSString
            for match in winRegex.matches(in: strippedText, range: NSRange(location: 0, length: ns.length)) {
                let winPath = ns.substring(with: match.range(at: 1))
                let fileName = winPath.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? winPath
                let key = winPath.lowercased().replacingOccurrences(of: "\\", with: "/")
                if seen.insert(key).inserted {
                    found.append(DetectedFileLinkItem(label: fileName, rawPath: winPath, priority: classifyPriority(winPath)))
                }
            }
        }
        return found.sorted { $0.priority < $1.priority }
    }

    private static func classifyPriority(_ path: String) -> Int {
        let ext = path.components(separatedBy: ".").last?.lowercased() ?? ""
        switch ext {
        case "apk", "exe", "msi", "zip", "7z", "rar", "pdf", "png", "jpg", "jpeg", "webp", "gif", "mp4", "mp3", "docx", "xlsx", "pptx", "csv":
            return 0
        case "md", "txt", "html", "log":
            return 1
        default:
            return 2
        }
    }

    static func splitFencedCodeBlocks(_ text: String) -> [(isCode: Bool, content: String)] {
        guard let regex = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9_-]*\n?([\s\S]*?)```"#) else {
            return text.isEmpty ? [] : [(false, text)]
        }
        let ns = text as NSString
        var out: [(Bool, String)] = []
        var lastIdx = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > lastIdx {
                let prose = ns.substring(with: NSRange(location: lastIdx, length: match.range.location - lastIdx))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !prose.isEmpty { out.append((false, prose)) }
            }
            let code = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: CharacterSet.newlines)
            if !code.isEmpty { out.append((true, code)) }
            lastIdx = match.range.location + match.range.length
        }
        if lastIdx < ns.length {
            let tail = ns.substring(from: lastIdx).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { out.append((false, tail)) }
        }
        return out
    }
}

private struct UserMessageBubbleView: View {
    @Environment(\.clawPalette) private var palette
    let msg: UIChatMessage
    let desktopOnline: Bool
    let onCopy: (String) -> Void
    let onFreeSelect: (String) -> Void
    let onDirectDownload: (String, String) -> Void

    var body: some View {
        let files = MessageFormattingHelper.extractFileLinks(msg.text)
        VStack(alignment: .trailing, spacing: 6) {
            Text(msg.text)
                .font(.system(size: 15))
                .foregroundStyle(palette.userBubbleText)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: ClawDimens.bubbleRadius, style: .continuous)
                        .fill(palette.userBubbleBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClawDimens.bubbleRadius, style: .continuous)
                        .strokeBorder(palette.userBubbleBorder, lineWidth: 1)
                )
                .frame(maxWidth: 310, alignment: .trailing)
                .onLongPressGesture { onFreeSelect(msg.text) }

            ForEach(files) { link in
                InlineFileDownloadCardView(link: link, desktopOnline: desktopOnline) {
                    onDirectDownload(link.rawPath, link.label)
                }
            }

            HStack(spacing: 12) {
                Button("复制") { onCopy(msg.text) }
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .buttonStyle(.plain)
                Button("选词") { onFreeSelect(msg.text) }
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .buttonStyle(.plain)
                Text(ClawDisplayHelpers.formatShortTime(msg.ts))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AgentMessageCardView: View {
    @Environment(\.clawPalette) private var palette
    let msg: UIChatMessage
    let desktopOnline: Bool
    let onCopy: (String, String) -> Void
    let onFreeSelect: (String) -> Void
    let onDirectDownload: (String, String) -> Void

    @State private var expandedTools: Bool = false
    @State private var expandCodeLinks: Bool = false

    var body: some View {
        let files = MessageFormattingHelper.extractFileLinks(msg.text)
        let primaryFiles = files.filter { $0.priority <= 1 }
        let codeFiles = files.filter { $0.priority > 1 }
        let blocks = MessageFormattingHelper.splitFencedCodeBlocks(msg.text)

        VStack(alignment: .leading, spacing: 10) {
            // Collapsible Thinking Summary & Tool Execution Steps
            if !msg.toolSteps.isEmpty || !msg.thinkingSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        expandedTools.toggle()
                    } label: {
                        HStack {
                            Text(!msg.toolSteps.isEmpty ? "已执行 \(msg.toolSteps.count) 个步骤" : "思考过程摘要")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Image(systemName: expandedTools ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                    .buttonStyle(.plain)

                    if expandedTools {
                        if !msg.thinkingSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(msg.thinkingSummary)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                        }
                        ForEach(Array(msg.toolSteps.enumerated()), id: \.offset) { _, step in
                            Text("· \(step)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }

            // Markdown Prose & Fenced Code Blocks
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, seg in
                if seg.isCode {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("代码片段")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.textMuted)
                            Spacer()
                            Button("复制代码") {
                                onCopy(seg.content, "已复制代码片段")
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.surfaceCodeHeader)

                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(seg.content)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                                .padding(12)
                                .textSelection(.enabled)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceCode))
                    .clipShape(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                } else {
                    Text(seg.content)
                        .font(.system(size: 15))
                        .foregroundStyle(palette.textPrimary)
                        .textSelection(.enabled)
                }
            }

            // Detected Desktop File Download Cards (`file://` & Windows paths)
            ForEach(primaryFiles) { link in
                InlineFileDownloadCardView(link: link, desktopOnline: desktopOnline) {
                    onDirectDownload(link.rawPath, link.label)
                }
            }

            if !codeFiles.isEmpty {
                Button {
                    expandCodeLinks.toggle()
                } label: {
                    HStack {
                        Text("引用的源码文件 (\(codeFiles.count)) · 点击\(expandCodeLinks ? "收起" : "展开")")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Image(systemName: expandCodeLinks ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                if expandCodeLinks {
                    ForEach(codeFiles) { link in
                        InlineFileDownloadCardView(link: link, desktopOnline: desktopOnline) {
                            onDirectDownload(link.rawPath, link.label)
                        }
                    }
                }
            }

            if msg.status == "streaming" {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.75).tint(palette.accent)
                    Text("实时输出同步中...")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.accent)
                }
            } else if msg.status == "error" {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.error)
                    Text("该步骤执行报错")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.error)
                }
            }

            Divider().overlay(palette.border.opacity(0.6))

            HStack {
                Text(ClawDisplayHelpers.formatShortTime(msg.ts))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
                Spacer()
                if !msg.text.isEmpty {
                    HStack(spacing: 12) {
                        Button("自由选词") { onFreeSelect(msg.text) }
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .buttonStyle(.plain)
                        Button {
                            onCopy(msg.text, "已复制整条回复")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11))
                                Text("复制全文")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(palette.textPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }
}

private struct InlineFileDownloadCardView: View {
    @Environment(\.clawPalette) private var palette
    let link: DetectedFileLinkItem
    let desktopOnline: Bool
    let onDownload: () -> Void

    var body: some View {
        let isApk = link.rawPath.lowercased().hasSuffix(".apk")
        HStack(spacing: 10) {
            Image(systemName: isApk ? "shippingbox.fill" : "doc.text.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(link.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)
                Text(link.rawPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onDownload) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isApk ? "下载包" : "下载")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(desktopOnline ? palette.onPrimary : palette.textMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(desktopOnline ? palette.primary : palette.surface))
            }
            .buttonStyle(.plain)
            .disabled(!desktopOnline)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
    }
}

// MARK: - Collapsible Real-Time Session Metrics Bar (TTFT / Decode TPS / E2E TPS / Context / USD Cost)

public struct SessionMetricsBarView: View {
    @Environment(\.clawPalette) private var palette
    public let metrics: UISessionMetricsSnapshot
    public let expanded: Bool
    public let onToggleExpand: () -> Void

    public init(metrics: UISessionMetricsSnapshot, expanded: Bool, onToggleExpand: @escaping () -> Void) {
        self.metrics = metrics
        self.expanded = expanded
        self.onToggleExpand = onToggleExpand
    }

    private var isGenerating: Bool { metrics.state == "generating" }

    private var heroSpeedText: String {
        if let tps = metrics.decodeTps {
            return "\(metrics.decodeTpsEstimated ? "≈" : "")\(Self.formatTps(tps)) t/s"
        }
        if isGenerating { return "生成中..." }
        if let e2e = metrics.e2eTps {
            return "E2E \(metrics.e2eTpsEstimated ? "≈" : "")\(Self.formatTps(e2e)) t/s"
        }
        return "统计"
    }

    public var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(isGenerating ? palette.accentBorder : palette.border)

            Button(action: onToggleExpand) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(isGenerating ? palette.accent : palette.textMuted)
                        .frame(width: 7, height: 7)
                    Text(heroSpeedText)
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isGenerating ? palette.accent : palette.textPrimary)
                        .lineLimit(1)

                    Spacer()

                    if metrics.outputTokens > 0 || isGenerating {
                        Text("\(metrics.outputTokensEstimated ? "≈" : "")\(Self.formatTokens(metrics.outputTokens)) tok")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                    }

                    if let replyCost = metrics.estCostReply, (replyCost > 0 || metrics.outputTokens > 0) {
                        Text("预估 \(metrics.costEstimated ? "≈" : "")\(Self.formatUsd(replyCost))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                    }

                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.surface)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("session_metrics_toggle")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        let ttftText = metrics.ttftMs.map { "\(metrics.ttftEstimated ? "≈" : "")\(Self.formatLatency($0))" } ?? "--"
                        miniMetricCell(label: "首字延迟 TTFT", value: ttftText, valueColor: palette.textPrimary)

                        let e2eText = metrics.e2eTps.map { "\(metrics.e2eTpsEstimated ? "≈" : "")\(Self.formatTps($0)) t/s" } ?? "--"
                        miniMetricCell(label: "端到端 TPS", value: e2eText, valueColor: palette.textPrimary)

                        if let hit = metrics.cacheHitPct {
                            miniMetricCell(label: "缓存命中", value: String(format: "%.1f%%", hit), valueColor: palette.accent)
                        }
                    }

                    if let ctxPct = metrics.contextPct {
                        let clamped = min(max(ctxPct, 0), 100)
                        let barColor: Color = clamped >= 85 ? palette.error : (clamped >= 60 ? palette.warning : palette.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("上下文用量")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textSecondary)
                                Spacer()
                                let detail: String = {
                                    if let used = metrics.contextUsed, let maxCtx = metrics.contextMax, maxCtx > 0 {
                                        return "\(Self.formatTokens(used)) / \(Self.formatTokens(maxCtx)) · \(String(format: "%.1f%%", clamped))"
                                    }
                                    return String(format: "%.1f%%", clamped)
                                }()
                                Text(detail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 2).fill(palette.surfaceElevated)
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(barColor)
                                        .frame(width: geo.size.width * CGFloat(clamped / 100.0))
                                }
                            }
                            .frame(height: 4)
                        }
                    }

                    HStack {
                        let sessCost = metrics.estCostSession.map(Self.formatUsd) ?? "--"
                        Text("本会话累计预估 \(sessCost)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text(metrics.priceDefaulted ? "按公开 API 单价估算(默认)" : "按公开 API 单价估算")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.textMuted)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.canvas)
                .accessibilityIdentifier("session_metrics_drawer")
            }
        }
        .accessibilityIdentifier("session_metrics_bar")
    }

    @ViewBuilder
    private func miniMetricCell(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(palette.textMuted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.border, lineWidth: 1))
    }

    private static func formatTps(_ tps: Double) -> String {
        tps >= 100 ? String(format: "%.0f", tps) : String(format: "%.1f", tps)
    }

    private static func formatTokens(_ tokens: Int64) -> String {
        let v = max(0, tokens)
        if v >= 1_000_000 { return String(format: "%.2fM", Double(v) / 1_000_000.0) }
        if v >= 1_000 { return String(format: "%.1fk", Double(v) / 1_000.0) }
        return "\(v)"
    }

    private static func formatLatency(_ ms: Int64) -> String {
        let v = max(0, ms)
        if v >= 10_000 { return String(format: "%.1fs", Double(v) / 1000.0) }
        if v >= 1_000 { return String(format: "%.2fs", Double(v) / 1000.0) }
        return "\(v)ms"
    }

    private static func formatUsd(_ usd: Double) -> String {
        let v = max(0, usd)
        if v >= 1.0 { return String(format: "$%.2f", v) }
        if v >= 0.01 { return String(format: "$%.3f", v) }
        if v > 0.0 { return String(format: "$%.4f", v) }
        return "$0.00"
    }
}

// MARK: - Model Picker Sheet

public struct ModelPickerSheet: View {
    @Environment(\.clawPalette) private var palette
    public let source: String
    public let currentModelId: String
    public let currentModelLabel: String
    public let availableModels: [UIModelOption]
    public let desktopOnline: Bool
    public let onRefreshModels: () -> Void
    public let onSelect: (UIModelOption) -> Void
    public let onDismiss: () -> Void

    @State private var familyFilter: String = "ALL"

    private var categories: [(String, String)] {
        switch source.lowercased() {
        case "codex":
            return [("ALL", "全部"), ("SOL", "GPT-6 Sol"), ("ASTRA", "GPT-6 Astra"), ("GPT5", "GPT-5 系列")]
        case "dsh":
            return [("ALL", "全部"), ("DS_PRO", "V4-Pro"), ("DS_FLASH", "V4.1-Flash")]
        default:
            return [
                ("ALL", "全部"),
                ("CARBON", "4 Carbon"),
                ("NEON", "4 Neon"),
                ("ARGON", "4 Argon"),
                ("HYDROGEN", "4 Hydrogen"),
                ("FLASH", "3.x / Flash"),
                ("CLAUDE", "Claude / GPT"),
            ]
        }
    }

    private var filteredModels: [UIModelOption] {
        switch familyFilter {
        case "DS_PRO": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Pro") || $0.modelId.localizedCaseInsensitiveContains("pro") }
        case "DS_FLASH": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Flash") || $0.modelId.localizedCaseInsensitiveContains("flash") }
        case "SOL": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Sol") || $0.modelId.localizedCaseInsensitiveContains("sol") }
        case "ASTRA": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Astra") || $0.modelId.localizedCaseInsensitiveContains("astra") }
        case "GPT5": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("GPT-5") || $0.modelId.localizedCaseInsensitiveContains("gpt-5") }
        case "CARBON": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Carbon") }
        case "ARGON": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Argon") }
        case "NEON": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Neon") }
        case "HYDROGEN": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Hydrogen") }
        case "FLASH": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Flash") || $0.label.localizedCaseInsensitiveContains("Gemini 3") }
        case "CLAUDE": return availableModels.filter { $0.label.localizedCaseInsensitiveContains("Claude") || $0.label.localizedCaseInsensitiveContains("GPT") }
        default: return availableModels
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("切换任务模型")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("当前：\(currentModelLabel.isEmpty ? "默认模型" : currentModelLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button(action: onRefreshModels) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.0) { key, label in
                        ClawCompactFilterPill(label: label, selected: familyFilter == key) {
                            familyFilter = key
                        }
                    }
                }
            }

            Divider().overlay(palette.border)

            if filteredModels.isEmpty {
                VStack(spacing: 10) {
                    Text(availableModels.isEmpty ? "正在从桌面读取实时模型列表..." : "该分类下暂无模型")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textMuted)
                    Button("重新拉取", action: onRefreshModels)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredModels) { item in
                            let isSelected = item.modelId == currentModelId
                                || item.label.caseInsensitiveCompare(currentModelLabel) == .orderedSame
                                || (!currentModelId.isEmpty && !currentModelId.contains("#") && item.modelId == "\(currentModelId)#high")

                            Button {
                                onSelect(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(item.label)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                        if let rem = item.remainingPercent {
                                            Text("余 \(rem)%")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(palette.textSecondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.surface))
                                                .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(palette.border, lineWidth: 1))
                                        }
                                        if isSelected {
                                            Text("当前使用")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(palette.accent)
                                        } else if !item.tag.isEmpty {
                                            Text(item.tag)
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.textMuted)
                                        }
                                    }
                                    if !item.description.isEmpty {
                                        Text(item.description)
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                        .fill(isSelected ? palette.accentSoft : palette.surfaceElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                        .strokeBorder(isSelected ? palette.accentBorder : palette.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(!desktopOnline)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .background(palette.surface.ignoresSafeArea())
    }
}
