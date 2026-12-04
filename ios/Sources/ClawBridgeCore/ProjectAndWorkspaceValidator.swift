import Foundation

// MARK: - Project Folder & Desktop Workspace Directory Validator

public enum ProjectFolderValidationError: Error, LocalizedError, Sendable, Equatable {
    case emptyName
    case dotTraversal
    case tooLong(maxLength: Int)
    case illegalCharacters
    case windowsReservedName(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "请输入项目文件夹名称"
        case .dotTraversal:
            return "文件夹名称不合法"
        case .tooLong(let maxLen):
            return "项目文件夹名称不能超过 \(maxLen) 个字符"
        case .illegalCharacters:
            return #"文件夹名不能包含 \ / : * ? " < > | 等特殊符号"#
        case .windowsReservedName:
            return "该名称为 Windows 系统保留名称，请换一个名字"
        }
    }
}

public enum WorkspaceRootValidationError: Error, LocalizedError, Sendable, Equatable {
    case emptyPath
    case driveRootForbidden
    case systemDirectoryForbidden
    case sensitiveCredentialDirectoryForbidden

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "默认工作目录路径不能为空"
        case .driveRootForbidden:
            return #"安全保护：不允许直接使用磁盘根目录，请指定具体文件夹（如 C:\Users\...\Desktop）"#
        case .systemDirectoryForbidden:
            return "安全保护：禁止将项目工作目录设置在 Windows 系统目录内"
        case .sensitiveCredentialDirectoryForbidden:
            return "安全保护：禁止将项目工作目录设置在敏感凭据目录内"
        }
    }
}

/// Validates mobile-created desktop project folder names and workspace root paths.
/// Aligned 1:1 with `bridge/src/index.mjs:sanitizeProjectName` & `validateWorkspaceRootDir`
/// and Android `CreateProjectDialogCard` (`ClawBridgeScreens.kt:2886` & `V190FeaturesAuditTest.kt:411`).
public enum WorkspaceProjectValidator {
    private static let illegalFolderCharRegex = try! NSRegularExpression(
        pattern: #"[<>:"/\\|?*\x00-\x1F]"#,
        options: []
    )
    private static let windowsReservedNameRegex = try! NSRegularExpression(
        pattern: #"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$"#,
        options: [.caseInsensitive]
    )

    private static let blockedSystemPrefixes: [String] = [
        #"c:\windows"#,
        #"c:\program files"#,
        #"c:\program files (x86)"#,
        #"c:\programdata"#,
        #"c:\$recycle.bin"#,
    ]

    /// Validates and sanitizes a desktop project folder name before sending `project.create`.
    public static func validateFolderName(_ rawName: String) -> Result<String, ProjectFolderValidationError> {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = cleaned.last, (last == "." || last == " ") {
            cleaned.removeLast()
        }
        if cleaned.isEmpty {
            let onlyDotsOrSpaces = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if onlyDotsOrSpaces == "." || onlyDotsOrSpaces == ".." {
                return .failure(.dotTraversal)
            }
            return .failure(.emptyName)
        }
        if cleaned == "." || cleaned == ".." {
            return .failure(.dotTraversal)
        }
        if cleaned.count > 80 {
            return .failure(.tooLong(maxLength: 80))
        }
        let fullRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        if illegalFolderCharRegex.firstMatch(in: cleaned, options: [], range: fullRange) != nil {
            return .failure(.illegalCharacters)
        }
        if windowsReservedNameRegex.firstMatch(in: cleaned, options: [], range: fullRange) != nil {
            return .failure(.windowsReservedName(cleaned))
        }
        return .success(cleaned)
    }

    /// Client-side pre-validation for custom Windows workspace root directory (`projects.config.set`).
    public static func validateWorkspaceRootDir(_ rawDir: String) -> Result<String, WorkspaceRootValidationError> {
        let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.emptyPath)
        }

        var normalizedWin = trimmed.replacingOccurrences(of: "/", with: "\\")
        while normalizedWin.count > 3 && normalizedWin.hasSuffix("\\") {
            normalizedWin.removeLast()
        }
        let lower = normalizedWin.lowercased()

        // Reject bare drive roots like `C:`, `C:\`, `/`
        if lower == "\\" || lower.range(of: #"^[a-z]:\\?$"#, options: .regularExpression) != nil {
            return .failure(.driveRootForbidden)
        }

        for prefix in blockedSystemPrefixes {
            if lower == prefix || lower.hasPrefix(prefix + "\\") {
                return .failure(.systemDirectoryForbidden)
            }
        }

        if lower.contains(#"\.ssh"#)
            || lower.contains(#"\.antigravity_tools"#)
            || lower.contains(#"\.gnupg"#) {
            return .failure(.sensitiveCredentialDirectoryForbidden)
        }

        return .success(trimmed)
    }

    /// Builds the live full target path preview (`ClawBridgeScreens.kt:2651`).
    public static func previewFullProjectPath(effectiveRootDir: String, folderName: String) -> String {
        var base = effectiveRootDir.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("\\") || base.hasSuffix("/") {
            base.removeLast()
        }
        if base.isEmpty {
            base = #"C:\Users\<用户>\Desktop"#
        }
        let sep = base.contains("/") && !base.contains("\\") ? "/" : "\\"
        var cleanFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = cleanFolder.last, (last == "." || last == " ") {
            cleanFolder.removeLast()
        }
        return cleanFolder.isEmpty ? "\(base)\(sep)<新文件夹名>" : "\(base)\(sep)\(cleanFolder)"
    }

    /// Compact workspace root display badge (`"C盘桌面 (Desktop)"`, `ClawBridgeScreens.kt:1725`).
    public static func shortWorkspaceDisplayLabel(_ effectiveRootDir: String) -> String {
        var clean = effectiveRootDir.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("\\") || clean.hasSuffix("/") {
            clean.removeLast()
        }
        guard !clean.isEmpty else {
            return #"C:\Users\<用户>\Desktop (C盘桌面)"#
        }
        let leaf = clean
            .components(separatedBy: CharacterSet(charactersIn: #"\/"#))
            .last(where: { !$0.isEmpty }) ?? clean
        if clean.localizedCaseInsensitiveContains("desktop") && clean.localizedCaseInsensitiveContains("users") {
            return "C盘桌面 (\(leaf))"
        }
        return leaf.isEmpty ? clean : leaf
    }
}
