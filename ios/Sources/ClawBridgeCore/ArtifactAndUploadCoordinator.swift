import Foundation
import ClawBridgeProtocol

// MARK: - Detected Desktop File Link (`file://` & Windows Paths in Chat Prose)

public struct DetectedDesktopFileLink: Sendable, Equatable, Identifiable {
    public var id: String { rawPath.lowercased().replacingOccurrences(of: #"\"#, with: "/") }
    public let label: String
    public let rawPath: String
    public let priority: Int

    public init(label: String, rawPath: String, priority: Int) {
        self.label = label
        self.rawPath = rawPath
        self.priority = priority
    }
}

/// Extracts clickable desktop file links (`[label](file:///...)` and standalone Windows file paths)
/// from chat messages for 1-tap `file.download` (`SessionDetailScreen.kt:1493-1568`).
public enum DesktopFileLinkExtractor {
    private static let markdownFileLinkRegex = try! NSRegularExpression(
        pattern: #"\[([^\]]+)]\((file:///[^)\s]+)\)"#,
        options: [.caseInsensitive]
    )
    private static let lineAnchorSuffixRegex = try! NSRegularExpression(
        pattern: #"#L\d+(?:-L?\d+)?$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneWindowsFileRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_/\\])([A-Za-z]:[/\\][^\s"'<>|`*?\r\n()]+?\.(?:apk|zip|7z|rar|pdf|png|jpg|jpeg|webp|gif|mp4|mp3|md|txt|json|csv|docx|xlsx|pptx|html|log|exe|msi))(?![A-Za-z0-9])"#,
        options: [.caseInsensitive]
    )

    private static let priority0Exts: Set<String> = [
        "apk", "exe", "msi", "zip", "7z", "rar", "pdf",
        "png", "jpg", "jpeg", "webp", "gif", "mp4", "mp3",
        "docx", "xlsx", "pptx", "csv",
    ]
    private static let priority1Exts: Set<String> = ["md", "txt", "html", "log"]

    private static func classifyPriority(_ pathStr: String) -> Int {
        let ext = (pathStr as NSString).pathExtension.lowercased()
        if priority0Exts.contains(ext) { return 0 }
        if priority1Exts.contains(ext) { return 1 }
        return 2
    }

    private static func stripFileSchemePrefix(_ urlStr: String) -> String {
        if urlStr.lowercased().hasPrefix("file:///") {
            return String(urlStr.dropFirst(8))
        }
        return urlStr
    }

    private static func extractFileName(_ pathStr: String) -> String {
        pathStr
            .components(separatedBy: CharacterSet(charactersIn: #"\/"#))
            .last ?? ""
    }

    public static func extractDesktopFileLinks(from rawText: String) -> [DetectedDesktopFileLink] {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        var orderedKeys: [String] = []
        var found: [String: DetectedDesktopFileLink] = [:]

        let fullRange = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
        for match in markdownFileLinkRegex.matches(in: rawText, options: [], range: fullRange) {
            guard match.numberOfRanges >= 3,
                  let labelRange = Range(match.range(at: 1), in: rawText),
                  let urlRange = Range(match.range(at: 2), in: rawText) else {
                continue
            }
            let rawLabel = String(rawText[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            var rawUrl = String(rawText[urlRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            rawUrl = lineAnchorSuffixRegex.stringByReplacingMatches(
                in: rawUrl,
                options: [],
                range: NSRange(rawUrl.startIndex..<rawUrl.endIndex, in: rawUrl),
                withTemplate: ""
            )
            let stripped = stripFileSchemePrefix(rawUrl)
            let cleanPath = stripped.removingPercentEncoding ?? stripped
            let fileName = extractFileName(cleanPath)
            guard fileName.contains(".") else { continue }

            let key = cleanPath.lowercased().replacingOccurrences(of: #"\"#, with: "/")
            if found[key] == nil {
                orderedKeys.append(key)
                found[key] = DetectedDesktopFileLink(
                    label: rawLabel.isEmpty ? fileName : rawLabel,
                    rawPath: cleanPath,
                    priority: classifyPriority(cleanPath)
                )
            }
        }

        let strippedMd = markdownFileLinkRegex.stringByReplacingMatches(
            in: rawText,
            options: [],
            range: fullRange,
            withTemplate: " "
        )
        let strippedRange = NSRange(strippedMd.startIndex..<strippedMd.endIndex, in: strippedMd)
        for match in standaloneWindowsFileRegex.matches(in: strippedMd, options: [], range: strippedRange) {
            guard match.numberOfRanges >= 2,
                  let pathRange = Range(match.range(at: 1), in: strippedMd) else {
                continue
            }
            let winPath = String(strippedMd[pathRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = extractFileName(winPath)
            let key = winPath.lowercased().replacingOccurrences(of: #"\"#, with: "/")
            if found[key] == nil {
                orderedKeys.append(key)
                found[key] = DetectedDesktopFileLink(
                    label: fileName,
                    rawPath: winPath,
                    priority: classifyPriority(winPath)
                )
            }
        }

        return orderedKeys
            .compactMap { found[$0] }
            .enumerated()
            .sorted { a, b in
                if a.element.priority != b.element.priority {
                    return a.element.priority < b.element.priority
                }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    public static func cleanDisplayProse(_ rawText: String) -> String {
        guard !rawText.isEmpty else { return "" }
        let nsText = rawText as NSString
        let matches = markdownFileLinkRegex.matches(
            in: rawText,
            options: [],
            range: NSRange(location: 0, length: nsText.length)
        )
        guard !matches.isEmpty else { return rawText }

        var result = rawText
        for match in matches.reversed() {
            guard match.numberOfRanges >= 3,
                  let fullRange = Range(match.range, in: result),
                  let labelRange = Range(match.range(at: 1), in: result),
                  let urlRange = Range(match.range(at: 2), in: result) else {
                continue
            }
            let label = String(result[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = stripFileSchemePrefix(String(result[urlRange]).trimmingCharacters(in: .whitespacesAndNewlines))
            let decoded = stripped.removingPercentEncoding ?? stripped
            result.replaceSubrange(fullRange, with: "\(label) (\(decoded))")
        }
        return result
    }
}

// MARK: - 256 KB Chunked Transfer & Attachment Coordinator (<= 64 MB)

public enum AttachmentTransferError: Error, LocalizedError, Sendable, Equatable {
    case unreadableFile
    case emptyFile
    case exceedsMaxUploadBytes(actualBytes: Int64, maxBytes: Int64)
    case invalidBase64Chunk(chunkIndex: Int)
    case transportDisconnected

    public var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "无法读取所选文件内容"
        case .emptyFile:
            return "所选文件为空"
        case .exceedsMaxUploadBytes(_, let maxBytes):
            return "文件超过 \(maxBytes / (1024 * 1024)) MB 上传上限"
        case .invalidBase64Chunk(let idx):
            return "第 \(idx + 1) 个下载分片解码失败"
        case .transportDisconnected:
            return "桌面未连接，上传已中断"
        }
    }
}

public enum ChunkIngestionOutcome: Sendable, Equatable {
    case inProgress(fileName: String, progress: Double)
    case completed(
        fileName: String,
        mimeType: String,
        savedFileURL: URL,
        isProhibitedExecutablePackage: Bool,
        savedMessage: String
    )
    case failed(fileName: String, error: String)
}

/// Manages incoming `artifact.chunk` reassembly into `Documents/Downloads/ClawBridge/`
/// and slices outgoing photos/documents into `256 KB` raw chunks (`Base64` without line wraps, `<= 64 MB`).
public final class ArtifactAndUploadCoordinator: @unchecked Sendable {
    private final class TransferAccumulator {
        let fileName: String
        let mimeType: String
        let totalChunks: Int
        var chunks: [Data?]
        var accumulatedBytes: Int64 = 0

        init(fileName: String, mimeType: String, totalChunks: Int) {
            self.fileName = fileName
            self.mimeType = mimeType
            self.totalChunks = max(1, totalChunks)
            self.chunks = Array(repeating: nil, count: max(1, totalChunks))
        }
    }

    public let downloadsDirectoryURL: URL
    private let lock = NSLock()
    private var activeDownloads: [String: TransferAccumulator] = [:]

    public init(downloadsDirectoryURL: URL? = nil) {
        if let downloadsDirectoryURL {
            self.downloadsDirectoryURL = downloadsDirectoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.downloadsDirectoryURL = docs
                .appendingPathComponent("Downloads", isDirectory: true)
                .appendingPathComponent("ClawBridge", isDirectory: true)
        }
    }

    // MARK: - Executable Package Detection (Alignment Spec §5.2 P5)

    /// Explicit iOS P5 check: identifies `.apk` / `.ipa` packages so UI displays explicit iOS restriction guidance
    /// and offers QuickLook / Files / AirDrop export instead of silent failure.
    public static func isProhibitedExecutablePackage(fileName: String, mimeType: String?) -> Bool {
        let lowerName = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerMime = (mimeType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowerName.hasSuffix(".apk")
            || lowerName.hasSuffix(".ipa")
            || lowerMime == "application/vnd.android.package-archive"
    }

    public static func guessMimeType(for fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "image/jpeg" }
        if lower.hasSuffix(".webp") { return "image/webp" }
        if lower.hasSuffix(".gif") { return "image/gif" }
        if lower.hasSuffix(".heic") { return "image/heic" }
        if lower.hasSuffix(".pdf") { return "application/pdf" }
        if lower.hasSuffix(".apk") { return "application/vnd.android.package-archive" }
        if lower.hasSuffix(".zip") { return "application/zip" }
        if lower.hasSuffix(".json") { return "application/json" }
        if lower.hasSuffix(".md") { return "text/markdown" }
        if lower.hasSuffix(".txt") || lower.hasSuffix(".log") { return "text/plain" }
        return "application/octet-stream"
    }

    public static func isImageFile(fileName: String, mimeType: String) -> Bool {
        if mimeType.lowercased().hasPrefix("image/") { return true }
        let lower = fileName.lowercased()
        return lower.hasSuffix(".png")
            || lower.hasSuffix(".jpg")
            || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".webp")
            || lower.hasSuffix(".gif")
            || lower.hasSuffix(".heic")
    }

    // MARK: - Attachment Inspection & 256 KB Chunk Slicing

    /// Inspects a local or security-scoped `URL` (`PhotosPicker` / `.fileImporter` / `ShareExtension`).
    public static func inspectAttachment(fileURL: URL, forceImageFlag: Bool = false) -> StagedAttachmentUi? {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { fileURL.stopAccessingSecurityScopedResource() }
        }

        let rawName = fileURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = rawName.isEmpty ? "upload_\(Int(Date().timeIntervalSince1970))" : rawName

        var sizeBytes: Int64 = 0
        if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = vals.fileSize {
            sizeBytes = Int64(fileSize)
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let num = attrs[.size] as? NSNumber {
            sizeBytes = num.int64Value
        }

        let mime = guessMimeType(for: fileName)
        let isImg = forceImageFlag || isImageFile(fileName: fileName, mimeType: mime)
        return StagedAttachmentUi(
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mime,
            sizeBytes: sizeBytes,
            isImage: isImg
        )
    }

    /// Reads file bytes with security-scoped resource support and slices into `256 KB` Base64 chunks (`<= 64 MB`).
    public static func readAndSliceFile(
        at fileURL: URL,
        chunkRawBytes: Int = ProtocolConstants.chunkRawBytes,
        maxUploadBytes: Int = ProtocolConstants.maxUploadBytes
    ) throws -> [String] {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { fileURL.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            throw AttachmentTransferError.unreadableFile
        }
        return try sliceDataIntoBase64Chunks(data, chunkRawBytes: chunkRawBytes, maxUploadBytes: maxUploadBytes)
    }

    /// Pure function slicing `Data` into `256 KB` raw chunks encoded as single-line Base64 (`NO_WRAP`).
    public static func sliceDataIntoBase64Chunks(
        _ data: Data,
        chunkRawBytes: Int = ProtocolConstants.chunkRawBytes,
        maxUploadBytes: Int = ProtocolConstants.maxUploadBytes
    ) throws -> [String] {
        guard !data.isEmpty else {
            throw AttachmentTransferError.emptyFile
        }
        if data.count > maxUploadBytes {
            throw AttachmentTransferError.exceedsMaxUploadBytes(
                actualBytes: Int64(data.count),
                maxBytes: Int64(maxUploadBytes)
            )
        }
        let step = max(1, chunkRawBytes)
        let totalChunks = max(1, (data.count + step - 1) / step)
        var result: [String] = []
        result.reserveCapacity(totalChunks)

        for idx in 0..<totalChunks {
            let start = idx * step
            let end = min(data.count, start + step)
            let slice = data.subdata(in: start..<end)
            result.append(slice.base64EncodedString())
        }
        return result
    }

    // MARK: - Inbound `artifact.chunk` Reassembly (`<= 64 MB`)

    public func ingestDownloadChunk(_ chunk: ArtifactChunkPayload) -> ChunkIngestionOutcome {
        let transferId = chunk.transferId.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = chunk.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = Self.sanitizeDownloadFileName(rawName.isEmpty ? "artifact.bin" : rawName)
        guard !transferId.isEmpty else {
            return .failed(fileName: safeName, error: "缺少传输编号 transferId")
        }

        if chunk.sizeBytes > Int64(ProtocolConstants.maxUploadBytes) {
            return .failed(fileName: safeName, error: "下载文件超过 64 MB 大小上限")
        }

        guard let decoded = Data(base64Encoded: chunk.base64Chunk, options: [.ignoreUnknownCharacters]) else {
            lock.lock()
            activeDownloads.removeValue(forKey: transferId)
            lock.unlock()
            return .failed(fileName: safeName, error: "下载分片 Base64 解码失败")
        }

        let total = max(1, chunk.totalChunks)
        var completedBytes: Data? = nil
        var finalMime = chunk.mimeType
        var progress: Double = 0.0
        var exceededLimit = false

        lock.lock()
        let acc: TransferAccumulator
        if let existing = activeDownloads[transferId] {
            acc = existing
        } else {
            let created = TransferAccumulator(fileName: safeName, mimeType: chunk.mimeType, totalChunks: total)
            activeDownloads[transferId] = created
            acc = created
        }

        if chunk.chunkIndex >= 0 && chunk.chunkIndex < acc.totalChunks {
            if let old = acc.chunks[chunk.chunkIndex] {
                acc.accumulatedBytes -= Int64(old.count)
            }
            acc.chunks[chunk.chunkIndex] = decoded
            acc.accumulatedBytes += Int64(decoded.count)
        }

        if acc.accumulatedBytes > Int64(ProtocolConstants.maxUploadBytes) {
            exceededLimit = true
            activeDownloads.removeValue(forKey: transferId)
        } else {
            let receivedCount = acc.chunks.reduce(0) { $0 + ($1 != nil ? 1 : 0) }
            progress = Double(receivedCount) / Double(acc.totalChunks)
            if receivedCount == acc.totalChunks {
                activeDownloads.removeValue(forKey: transferId)
                var merged = Data()
                merged.reserveCapacity(Int(acc.accumulatedBytes))
                for part in acc.chunks {
                    if let part { merged.append(part) }
                }
                completedBytes = merged
                finalMime = acc.mimeType
            }
        }
        lock.unlock()

        if exceededLimit {
            return .failed(fileName: safeName, error: "下载文件超过 64 MB 大小上限")
        }

        guard let fullData = completedBytes else {
            return .inProgress(fileName: safeName, progress: progress)
        }

        do {
            try FileManager.default.createDirectory(at: downloadsDirectoryURL, withIntermediateDirectories: true)
            let destURL = downloadsDirectoryURL.appendingPathComponent(safeName, isDirectory: false)
            try fullData.write(to: destURL, options: [.atomic])
            let isProhibited = Self.isProhibitedExecutablePackage(fileName: safeName, mimeType: finalMime)
            let savedMsg: String
            if isProhibited {
                savedMsg = "已保存 \(safeName)（iOS 平台禁止直接安装可执行包，可点打开通过系统分享/AirDrop 导出）"
            } else {
                savedMsg = "已保存至「文件」Downloads/ClawBridge/\(safeName)"
            }
            return .completed(
                fileName: safeName,
                mimeType: finalMime,
                savedFileURL: destURL,
                isProhibitedExecutablePackage: isProhibited,
                savedMessage: savedMsg
            )
        } catch {
            return .failed(fileName: safeName, error: "保存失败: \(error.localizedDescription)")
        }
    }

    public func cancelAllActiveDownloads() {
        lock.lock()
        activeDownloads.removeAll()
        lock.unlock()
    }

    public static func sanitizeDownloadFileName(_ rawName: String) -> String {
        let base = rawName
            .components(separatedBy: CharacterSet(charactersIn: #"\/"#))
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "artifact.bin"
        let cleaned = base.replacingOccurrences(
            of: #"[<>:"/\\|?*\x00-\x1F]"#,
            with: "_",
            options: .regularExpression
        )
        return cleaned.isEmpty ? "artifact.bin" : cleaned
    }
}
