import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
import QuickLook
#elseif canImport(AppKit)
import AppKit
#endif

/// Full-Screen / Sheet Artifact Previewer (`ArtifactPreviewSheet`) & Free Text Selection Modal (`FreeTextCopySheet`).
/// Supports pinch-zoomable images (1x–5x), colorized `+`/`-` DiffCodeView, Markdown/Code preview,
/// and explicit P5 iOS executable package (`.apk` / `.ipa`) non-install notice with QuickLook/Share export.
public struct ArtifactPreviewSheet: View {
    @Environment(\.clawPalette) private var palette
    public let preview: UIArtifactPreviewSnapshot
    public let onDownloadAndExport: () -> Void
    public let onDismiss: () -> Void

    public init(
        preview: UIArtifactPreviewSnapshot,
        onDownloadAndExport: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.preview = preview
        self.onDownloadAndExport = onDownloadAndExport
        self.onDismiss = onDismiss
    }

    private var isExecutablePackage: Bool {
        let lower = preview.name.lowercased()
        let mime = preview.mimeType.lowercased()
        return lower.hasSuffix(".apk") || lower.hasSuffix(".ipa") || mime == "application/vnd.android.package-archive"
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Text(preview.name.isEmpty ? "产物预览" : preview.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                Spacer()

                if preview.canDownload && !preview.loading {
                    Button(action: onDownloadAndExport) {
                        HStack(spacing: 5) {
                            Image(systemName: isExecutablePackage ? "square.and.arrow.up" : "arrow.down.to.line")
                                .font(.system(size: 13, weight: .semibold))
                            Text(isExecutablePackage ? "导出文件" : "保存文件")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.onPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.chromeBar)

            Divider().overlay(palette.border)

            // P5 Explicit iOS Platform Notice for .apk / .ipa Executable Packages
            if isExecutablePackage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.warning)
                    Text("iOS 系统安全模型禁止直接安装 .apk / .ipa 可执行安装包。您可点击右上角「导出文件」存储到系统「文件」App 或通过 AirDrop 发送至安卓/电脑设备。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.warningBg)
                Divider().overlay(palette.warningBorder)
            }

            // Content Body
            ZStack {
                palette.canvas.ignoresSafeArea()

                if preview.loading {
                    ProgressView()
                        .tint(palette.primary)
                } else if let error = preview.error, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.error)
                        .padding(24)
                } else if preview.kind == "image", let imgData = preview.imageData {
                    ZoomableArtifactImageView(imageData: imgData)
                        .padding(12)
                } else if preview.kind == "diff", let diffText = preview.textContent {
                    DiffCodePreviewView(diffText: diffText)
                        .padding(12)
                } else if let text = preview.textContent {
                    ScrollView {
                        Text(text)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(14)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: isExecutablePackage ? "shippingbox.fill" : "doc.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(palette.accent)
                        Text(
                            isExecutablePackage
                                ? "iOS 不支持应用内安装该软件包，请点击右上角导出或分享文件。"
                                : "该文件类型暂不支持内联文本渲染，请点击右上角保存后使用 QuickLook / 系统文件打开。"
                        )
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    }
                }
            }
        }
        .accessibilityIdentifier("artifact_preview_sheet")
    }
}

/// Pinch-to-Zoom (1.0x–5.0x) + Pan + Double-Tap Reset Image Viewer.
public struct ZoomableArtifactImageView: View {
    @Environment(\.clawPalette) private var palette
    public let imageData: Data

    @State private var currentScale: CGFloat = 1.0
    @State private var gestureScale: CGFloat = 1.0
    @State private var currentOffset: CGSize = .zero
    @State private var gestureOffset: CGSize = .zero

    public init(imageData: Data) {
        self.imageData = imageData
    }

    public var body: some View {
        let effectiveScale = min(max(currentScale * gestureScale, 1.0), 5.0)
        let effectiveOffset = CGSize(
            width: currentOffset.width + gestureOffset.width,
            height: currentOffset.height + gestureOffset.height
        )

        Group {
            #if canImport(UIKit)
            if let uiImage = UIImage(data: imageData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(effectiveScale)
                    .offset(effectiveScale > 1.0 ? effectiveOffset : .zero)
            } else {
                Text("图片数据无法解码")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.error)
            }
            #elseif canImport(AppKit)
            if let nsImage = NSImage(data: imageData) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(effectiveScale)
                    .offset(effectiveScale > 1.0 ? effectiveOffset : .zero)
            } else {
                Text("图片数据无法解码")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.error)
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                currentScale = currentScale > 1.0 ? 1.0 : 2.5
                currentOffset = .zero
            }
        }
        .gesture(
            SimultaneousGesture(
                MagnificationGesture()
                    .onChanged { val in gestureScale = val }
                    .onEnded { val in
                        currentScale = min(max(currentScale * val, 1.0), 5.0)
                        gestureScale = 1.0
                        if currentScale <= 1.0 { currentOffset = .zero }
                    },
                DragGesture()
                    .onChanged { drag in
                        if currentScale > 1.0 {
                            gestureOffset = drag.translation
                        }
                    }
                    .onEnded { drag in
                        if currentScale > 1.0 {
                            currentOffset.width += drag.translation.width
                            currentOffset.height += drag.translation.height
                        }
                        gestureOffset = .zero
                    }
            )
        )
    }
}

/// Syntax-Highlighted `+` / `-` / `@@` Diff Viewer with 2D Horizontal + Vertical Scrolling.
public struct DiffCodePreviewView: View {
    @Environment(\.clawPalette) private var palette
    public let diffText: String

    public init(diffText: String) {
        self.diffText = diffText
    }

    public var body: some View {
        let lines = diffText.components(separatedBy: "\n")

        ScrollView([.vertical, .horizontal], showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(colorForDiffLine(line))
                        .textSelection(.enabled)
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceCode))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    private func colorForDiffLine(_ line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") { return palette.textMuted }
        if line.hasPrefix("@@") { return palette.info }
        if line.hasPrefix("+") { return palette.success }
        if line.hasPrefix("-") { return palette.error }
        return palette.textPrimary
    }
}

/// Free Word / Paragraph Selection Sheet (`FreeTextCopySheet`).
public struct FreeTextCopySheet: View {
    @Environment(\.clawPalette) private var palette
    public let text: String
    public let onCopyAll: () -> Void
    public let onDismiss: () -> Void

    public init(text: String, onCopyAll: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.text = text
        self.onCopyAll = onCopyAll
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("选择复制聊天文字")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("长按下方文字即可自由拖选复制，或点击一键复制全部")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(palette.border)

            ScrollView {
                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            }

            HStack(spacing: 10) {
                Spacer()
                Button("关闭", action: onDismiss)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .buttonStyle(.plain)

                Button(action: onCopyAll) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13, weight: .semibold))
                        Text("一键复制全部")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(palette.onPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(palette.surface.ignoresSafeArea())
    }
}

#if canImport(UIKit)
import ClawBridgePlatform
#endif
