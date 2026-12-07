import Foundation
import ClawBridgeProtocol

#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

#if canImport(SwiftUI) && canImport(UIKit) && canImport(QuickLook) && os(iOS)
import SwiftUI
import UIKit
import QuickLook
#endif

// MARK: - P4 Security-Scoped File Inspection & 256 KB Chunk Streaming Reader

public struct SecurityScopedAttachmentMetadata: Codable, Sendable, Equatable {
    public let fileURL: URL
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let isImage: Bool
    public let totalChunks: Int

    public init(
        fileURL: URL,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        isImage: Bool,
        totalChunks: Int
    ) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.isImage = isImage
        self.totalChunks = totalChunks
    }
}

public enum SecurityScopedFileReader {
    public static let maxUploadBytes: Int64 = Int64(ProtocolConstants.maxUploadBytes) // 64 MB
    public static let rawChunkBytes: Int = ProtocolConstants.chunkRawBytes            // 256 KB

    public static func inspect(fileURL: URL, explicitMimeType: String? = nil) throws -> SecurityScopedAttachmentMetadata {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let safeName = SharedStagingQueue.sanitizeFileName(fileURL.lastPathComponent)
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch {
            throw ShareStagingError.fileReadFailed(fileName: safeName, reason: error.localizedDescription)
        }

        let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if sizeBytes <= 0 {
            throw ShareStagingError.emptyFile(fileName: safeName)
        }
        if sizeBytes > maxUploadBytes {
            throw ShareStagingError.fileExceedsMaxLimit(
                fileName: safeName,
                sizeBytes: sizeBytes,
                maxBytes: maxUploadBytes
            )
        }

        let mime = (explicitMimeType?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? inferMimeType(for: fileURL, fileName: safeName)
        let isImage = SharedStagingQueue.isImageAttachment(fileName: safeName, mimeType: mime)
        let chunkSize = Int64(rawChunkBytes)
        let totalChunks = max(1, Int((sizeBytes + chunkSize - 1) / chunkSize))

        return SecurityScopedAttachmentMetadata(
            fileURL: fileURL,
            fileName: safeName,
            mimeType: mime,
            sizeBytes: sizeBytes,
            isImage: isImage,
            totalChunks: totalChunks
        )
    }

    /// Streams raw 256 KB chunks as Base64 `UploadChunkPayload` frames without loading 64 MB into RAM at once.
    public static func streamUploadChunks(
        fileURL: URL,
        uploadId: String = UUID().uuidString.lowercased(),
        sessionId: String,
        source: String,
        explicitMimeType: String? = nil,
        onChunk: (UploadChunkPayload) async throws -> Void
    ) async throws -> SecurityScopedAttachmentMetadata {
        let metadata = try inspect(fileURL: fileURL, explicitMimeType: explicitMimeType)

        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw ShareStagingError.fileReadFailed(fileName: metadata.fileName, reason: error.localizedDescription)
        }
        defer { try? handle.close() }

        var chunkIndex = 0
        while chunkIndex < metadata.totalChunks {
            try Task.checkCancellation()
            let slice: Data
            do {
                slice = try handle.read(upToCount: rawChunkBytes) ?? Data()
            } catch {
                throw ShareStagingError.fileReadFailed(fileName: metadata.fileName, reason: error.localizedDescription)
            }
            if slice.isEmpty {
                break
            }

            let payload = UploadChunkPayload(
                uploadId: uploadId,
                sessionId: sessionId,
                source: source,
                fileName: metadata.fileName,
                mimeType: metadata.mimeType,
                chunkIndex: chunkIndex,
                totalChunks: metadata.totalChunks,
                base64Chunk: slice.base64EncodedString()
            )
            try await onChunk(payload)
            chunkIndex += 1
        }

        return metadata
    }

    private static func inferMimeType(for url: URL, fileName: String) -> String {
        #if canImport(UniformTypeIdentifiers)
        if !url.pathExtension.isEmpty,
           let utType = UTType(filenameExtension: url.pathExtension),
           let preferredMime = utType.preferredMIMEType
        {
            return preferredMime
        }
        #endif
        return SharedStagingQueue.inferMimeType(fileName: fileName)
    }
}

// MARK: - P5 Artifact Preview, System Export & Explicit `.apk` / Executable Install Block

public enum ArtifactOpenDisposition: Sendable, Equatable {
    /// Standard previewable document/image/code/archive via iOS native `QLPreviewController`.
    case quickLookPreview(fileURL: URL)
    /// Non-QuickLook binary blob: present `UIActivityViewController` ("存储到「文件」" / AirDrop).
    case systemShareSheet(fileURL: URL)
    /// Explicit iOS platform restriction: executable/installer package (`.apk`, `.ipa`, `.exe`, `.msi`, `.dmg`)
    /// CANNOT be installed directly on iOS. Never fail silently — display `userMessage` and offer export/AirDrop!
    case blockedExecutableInstall(fileURL: URL, packageExtension: String, userMessage: String)
}

public struct SavedArtifactFile: Codable, Sendable, Equatable {
    public let fileURL: URL
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let savedMessage: String

    public init(
        fileURL: URL,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        savedMessage: String
    ) {
        self.fileURL = fileURL
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.savedMessage = savedMessage
    }
}

public struct ArtifactSystemExporter: Sendable {
    public static let blockedExecutableExtensions: Set<String> = [
        "apk", "ipa", "exe", "msi", "dmg", "pkg", "deb", "rpm",
    ]

    public static let quickLookSupportedExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "webp", "gif", "heic", "svg", "bmp", "tiff",
        "txt", "md", "markdown", "json", "xml", "yaml", "yml", "csv", "log",
        "swift", "kt", "java", "py", "js", "mjs", "ts", "tsx", "jsx", "html", "css",
        "c", "cpp", "h", "hpp", "go", "rs", "rb", "sh", "sql", "diff", "patch",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf", "pages", "numbers", "key",
        "zip", "mp3", "m4a", "wav", "mp4", "mov",
    ]

    private let baseDownloadsDirectoryURL: URL

    public init(customDownloadsDirectoryURL: URL? = nil) {
        if let customDownloadsDirectoryURL {
            self.baseDownloadsDirectoryURL = customDownloadsDirectoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDownloadsDirectoryURL = docs
                .appendingPathComponent("Downloads", isDirectory: true)
                .appendingPathComponent("ClawBridge", isDirectory: true)
        }
    }

    public var downloadsDirectoryURL: URL {
        baseDownloadsDirectoryURL
    }

    /// Saves downloaded artifact bytes to `<Documents>/Downloads/ClawBridge/<fileName>`
    /// (visible in iOS system "文件 / Files" App via `UIFileSharingEnabled = YES`).
    public func saveDownloadedArtifact(
        fileName: String,
        mimeType: String,
        data: Data
    ) throws -> SavedArtifactFile {
        try FileManager.default.createDirectory(at: baseDownloadsDirectoryURL, withIntermediateDirectories: true)
        let safeName = SharedStagingQueue.sanitizeFileName(fileName)
        let destinationURL = baseDownloadsDirectoryURL.appendingPathComponent(safeName, isDirectory: false)
        try data.write(to: destinationURL, options: [.atomic])

        let resolvedMime = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? SharedStagingQueue.inferMimeType(fileName: safeName)
            : mimeType
        return SavedArtifactFile(
            fileURL: destinationURL,
            fileName: safeName,
            mimeType: resolvedMime,
            sizeBytes: Int64(data.count),
            savedMessage: "已保存至「文件 → 我的 iPhone → ClawBridge → Downloads/ClawBridge/\(safeName)」"
        )
    }

    /// Evaluates how iOS should open a downloaded file, explicitly flagging `.apk` / `.ipa` / executable packages
    /// instead of silently failing (Alignment Spec Section 5.2 P5).
    public static func evaluateOpenDisposition(
        fileURL: URL,
        mimeType: String? = nil
    ) -> ArtifactOpenDisposition {
        let ext = fileURL.pathExtension.lowercased()
        let lowerMime = (mimeType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if lowerMime == "application/vnd.android.package-archive" || ext == "apk" {
            return .blockedExecutableInstall(
                fileURL: fileURL,
                packageExtension: ".apk",
                userMessage: "iOS 系统安全策略禁止直接安装 Android 应用安装包（.apk）。该文件已完整保存在本地，您可通过「存储到文件」或 AirDrop 导出至安卓设备或电脑。"
            )
        }

        if lowerMime == "application/x-itunes-ipa" || ext == "ipa" {
            return .blockedExecutableInstall(
                fileURL: fileURL,
                packageExtension: ".ipa",
                userMessage: "iOS 系统安全策略禁止第三方应用在沙盒内直接安装 .ipa 应用包。该文件已完整保存在本地，您可通过「存储到文件」或 AirDrop 导出至电脑。"
            )
        }

        if !ext.isEmpty && blockedExecutableExtensions.contains(ext) {
            return .blockedExecutableInstall(
                fileURL: fileURL,
                packageExtension: ".\(ext)",
                userMessage: "iOS 平台不支持直接运行桌面端可执行安装包（.\(ext)）。文件已保存在本地，可通过系统分享面板或 AirDrop 传至电脑。"
            )
        }

        if !ext.isEmpty && quickLookSupportedExtensions.contains(ext) {
            return .quickLookPreview(fileURL: fileURL)
        }

        if lowerMime.hasPrefix("image/") || lowerMime.hasPrefix("text/") || lowerMime == "application/pdf" {
            return .quickLookPreview(fileURL: fileURL)
        }

        return .systemShareSheet(fileURL: fileURL)
    }

    public func evaluateOpenDisposition(for saved: SavedArtifactFile) -> ArtifactOpenDisposition {
        Self.evaluateOpenDisposition(fileURL: saved.fileURL, mimeType: saved.mimeType)
    }
}

public typealias QuickLookAndShareExporter = ArtifactSystemExporter

// MARK: - SwiftUI Bridges for QuickLook & UIActivityViewController (iOS)

#if canImport(SwiftUI) && canImport(UIKit) && canImport(QuickLook) && os(iOS)
public struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(fileURL: fileURL)
    }

    public func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return UINavigationController(rootViewController: controller)
    }

    public func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        context.coordinator.fileURL = fileURL
        if let ql = uiViewController.viewControllers.first as? QLPreviewController {
            ql.reloadData()
        }
    }

    public final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var fileURL: URL

        init(fileURL: URL) {
            self.fileURL = fileURL
        }

        public func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        public func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            fileURL as NSURL
        }
    }
}

public struct ActivityShareSheet: UIViewControllerRepresentable {
    public let activityItems: [Any]
    public let excludedActivityTypes: [UIActivity.ActivityType]?

    public init(activityItems: [Any], excludedActivityTypes: [UIActivity.ActivityType]? = nil) {
        self.activityItems = activityItems
        self.excludedActivityTypes = excludedActivityTypes
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        vc.excludedActivityTypes = excludedActivityTypes
        return vc
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
