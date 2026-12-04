import Foundation
import UniformTypeIdentifiers
import ClawBridgeProtocol
import ClawBridgePlatform

#if canImport(UIKit) && canImport(SwiftUI) && os(iOS)
import UIKit
import SwiftUI

/// System Share Extension (`ClawBridgeShareExtension` — Alignment Spec Section 5.2 P4).
///
/// Allows users to share photos, documents, web URLs, and text snippets from Photos, Safari, Notes,
/// or the Files app directly into a target ClawBridge desktop session (or save-only to PC).
///
/// Memory Safety:
///   - Streams file attachments into `<AppGroup>/ShareInbox/<batchId>/` in 256 KB chunks via
///     `SharedStagingQueue.stageFileFromURL`, strictly enforcing the 64 MB limit and staying well
///     below iOS ShareExtension's 120 MB memory ceiling.
public final class ShareViewController: UIViewController {
    private let sharedContainer = AppGroupSharedContainer.shared

    public override func viewDidLoad() {
        super.viewDidLoad()
        let recentSessions = sharedContainer.loadRecentSessionsSnapshot()
        let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []

        let rootView = ClawBridgeShareSheetView(
            recentSessions: recentSessions,
            itemCountEstimate: Self.countAttachments(in: extensionItems),
            onCancel: { [weak self] in
                let cancelErr = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
                self?.extensionContext?.cancelRequest(withError: cancelErr)
            },
            onSubmit: { [weak self] selectedSession, deliverToChat, promptText in
                guard let self else { return }
                try await self.stageAndDispatch(
                    extensionItems: extensionItems,
                    selectedSession: selectedSession,
                    deliverToChat: deliverToChat,
                    promptText: promptText
                )
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)
    }

    private static func countAttachments(in items: [NSExtensionItem]) -> Int {
        items.reduce(0) { partial, item in
            partial + (item.attachments?.count ?? 0)
        }
    }

    private func stageAndDispatch(
        extensionItems: [NSExtensionItem],
        selectedSession: SessionSummary?,
        deliverToChat: Bool,
        promptText: String
    ) async throws {
        let batchId = UUID().uuidString.lowercased()
        var stagedAttachments: [StagedShareAttachment] = []
        var extractedURLOrTextLines: [String] = []

        for item in extensionItems {
            guard let providers = item.attachments else { continue }
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let staged = try await stageProviderFile(
                        provider: provider,
                        typeIdentifier: UTType.image.identifier,
                        batchId: batchId
                    )
                    stagedAttachments.append(staged)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.data.identifier)
                {
                    let targetType = provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
                    let staged = try await stageProviderFile(
                        provider: provider,
                        typeIdentifier: targetType,
                        batchId: batchId
                    )
                    stagedAttachments.append(staged)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let sharedURL = try await loadSharedURL(from: provider) {
                        if sharedURL.isFileURL {
                            let staged = try await sharedContainer.stagingQueue.stageFileFromURL(
                                batchId: batchId,
                                preferredFileName: sharedURL.lastPathComponent,
                                explicitMimeType: nil,
                                sourceURL: sharedURL
                            )
                            stagedAttachments.append(staged)
                        } else {
                            extractedURLOrTextLines.append(sharedURL.absoluteString)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = try await loadSharedText(from: provider), !text.isEmpty {
                        extractedURLOrTextLines.append(text)
                    }
                }
            }
        }

        // If user shared only web URLs / text without binary files, stage as a clean UTF-8 `.txt` note
        if stagedAttachments.isEmpty, !extractedURLOrTextLines.isEmpty {
            let combinedText = extractedURLOrTextLines.joined(separator: "\n")
            if let textData = combinedText.data(using: .utf8) {
                let textAttachment = try await sharedContainer.stagingQueue.stageInMemoryData(
                    batchId: batchId,
                    fileName: "shared_snippet_\(Int(Date().timeIntervalSince1970)).txt",
                    mimeType: "text/plain",
                    data: textData
                )
                stagedAttachments.append(textAttachment)
            }
        }

        guard !stagedAttachments.isEmpty else {
            throw ShareStagingError.emptyFile(fileName: "分享内容")
        }

        var finalPrompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extractedURLOrTextLines.isEmpty && stagedAttachments.count > 0 {
            let urlContext = extractedURLOrTextLines.joined(separator: "\n")
            if !finalPrompt.contains(urlContext) {
                finalPrompt = finalPrompt.isEmpty ? urlContext : "\(finalPrompt)\n\(urlContext)"
            }
        }

        let targetSessionId = selectedSession?.id ?? ""
        let targetSource = selectedSession?.source ?? EngineSource.antigravity.rawValue

        let batch = StagedShareBatch(
            batchId: batchId,
            targetSessionId: targetSessionId,
            targetSource: targetSource,
            deliverToChat: deliverToChat,
            promptText: finalPrompt,
            attachments: stagedAttachments
        )
        try await sharedContainer.stagingQueue.enqueueBatch(batch)

        let deepLink = DeepLinkRoute.consumeShareQueue(
            batchId: batchId,
            targetSessionId: targetSessionId.isEmpty ? nil : targetSessionId,
            targetSource: targetSource
        )
        if let url = deepLink.toURL() {
            await openMainApp(with: url)
        }

        await MainActor.run {
            self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    private func stageProviderFile(
        provider: NSItemProvider,
        typeIdentifier: String,
        batchId: String
    ) async throws -> StagedShareAttachment {
        let suggestedName = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [sharedContainer] tempURL, error in
                if let error {
                    continuation.resume(
                        throwing: ShareStagingError.fileReadFailed(
                            fileName: suggestedName ?? "附件",
                            reason: error.localizedDescription
                        )
                    )
                    return
                }
                guard let tempURL else {
                    continuation.resume(throwing: ShareStagingError.emptyFile(fileName: suggestedName ?? "附件"))
                    return
                }

                // `tempURL` is only valid synchronously inside this callback; copy immediately to a scratch file
                // then stream-validate into App Group ShareInbox.
                let scratchURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("cb_ext_\(UUID().uuidString.lowercased())_\(tempURL.lastPathComponent)")
                do {
                    try FileManager.default.copyItem(at: tempURL, to: scratchURL)
                } catch {
                    continuation.resume(
                        throwing: ShareStagingError.fileReadFailed(
                            fileName: tempURL.lastPathComponent,
                            reason: error.localizedDescription
                        )
                    )
                    return
                }

                let preferredName: String? = {
                    guard let suggestedName, !suggestedName.isEmpty else { return tempURL.lastPathComponent }
                    let ext = tempURL.pathExtension
                    if !ext.isEmpty && !suggestedName.lowercased().hasSuffix(".\(ext.lowercased())") {
                        return "\(suggestedName).\(ext)"
                    }
                    return suggestedName
                }()

                Task {
                    defer { try? FileManager.default.removeItem(at: scratchURL) }
                    do {
                        let staged = try await sharedContainer.stagingQueue.stageFileFromURL(
                            batchId: batchId,
                            preferredFileName: preferredName,
                            explicitMimeType: UTType(typeIdentifier)?.preferredMIMEType,
                            sourceURL: scratchURL
                        )
                        continuation.resume(returning: staged)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func loadSharedURL(from provider: NSItemProvider) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadSharedText(from provider: NSItemProvider) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    @MainActor
    private func openMainApp(with url: URL) async {
        // Attempt standard extensionContext open first; even if host app restricts URL launch,
        // `BGTaskCoordinator.handleSceneDidBecomeActive` automatically drains `ShareInbox` on foreground entry.
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            guard let ctx = self.extensionContext else {
                continuation.resume(returning: false)
                return
            }
            ctx.open(url) { success in
                continuation.resume(returning: success)
            }
        }
    }
}

// MARK: - SwiftUI Share Sheet UI (Zero Emoji, Pure SF Symbols)

private struct ClawBridgeShareSheetView: View {
    let recentSessions: [SessionSummary]
    let itemCountEstimate: Int
    let onCancel: () -> Void
    let onSubmit: (SessionSummary?, Bool, String) async throws -> Void

    @State private var selectedSessionId: String = ""
    @State private var deliverToChat: Bool = true
    @State private var promptText: String = ""
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("目标桌面会话") {
                    if recentSessions.isEmpty {
                        Label("将投递至最近活跃的桌面会话", systemImage: "desktopcomputer")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("选择会话", selection: $selectedSessionId) {
                            ForEach(recentSessions) { session in
                                Text("[\(NotificationContentFormatter.engineBadge(for: session.source))] \(session.title)")
                                    .tag(session.id)
                            }
                        }
                    }
                }

                Section("投递方式") {
                    Picker("模式", selection: $deliverToChat) {
                        Text("发送给会话").tag(true)
                        Text("仅存电脑").tag(false)
                    }
                    .pickerStyle(.segmented)

                    if deliverToChat {
                        TextField("附言指令（可选，随附件一同发送）", text: $promptText, axis: .vertical)
                            .lineLimit(2...4)
                    }
                }

                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "paperclip")
                            .foregroundStyle(.blue)
                        Text("待投递项目：\(max(1, itemCountEstimate)) 个（单文件上限 64 MB，256 KB 分片传输）")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("发送到 ClawBridge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "处理中..." : "发送") {
                        submitShare()
                    }
                    .disabled(isSubmitting)
                }
            }
            .onAppear {
                if selectedSessionId.isEmpty, let first = recentSessions.first {
                    selectedSessionId = first.id
                }
            }
        }
    }

    private func submitShare() {
        isSubmitting = true
        errorMessage = nil
        let targetSession = recentSessions.first { $0.id == selectedSessionId } ?? recentSessions.first
        Task {
            do {
                try await onSubmit(targetSession, deliverToChat, promptText)
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
#endif
