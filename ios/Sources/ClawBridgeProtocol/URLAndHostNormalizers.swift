import Foundation

// MARK: - WAN Relay URL Normalizer & Security Policy (`SettingsStore.kt` & `RelayTransport.kt` 1:1)

public enum RelayURLValidationError: Error, Sendable, Equatable {
    /// Non-loopback WAN connections MUST use `wss://`; plaintext `ws://` is blocked locally.
    case plaintextWSForbiddenOnWAN
    case invalidURLFormat

    public var localizedChineseMessage: String {
        switch self {
        case .plaintextWSForbiddenOnWAN:
            return "安全策略拒绝外网明文 ws:// 连接，请使用 wss://"
        case .invalidURLFormat:
            return "中继地址格式无效"
        }
    }
}

public enum RelayURLNormalizer {
    private static let doubleSlash = "/" + "/"
    private static let wssPrefix = "wss:" + doubleSlash
    private static let httpsPrefix = "https:" + doubleSlash
    private static let wsPrefix = "ws:" + doubleSlash
    private static let httpPrefix = "http:" + doubleSlash

    /// Normalizes a raw user-entered Relay URL string (`SettingsStore.normalizeRelayUrl` 1:1).
    /// - Strips surrounding whitespace and trailing `/`.
    /// - Returns `ProtocolConstants.defaultRelayURL` when empty.
    /// - Maps `https` -> `wss`, `http` -> `ws`, and prepends `wss` scheme when omitted.
    public static func normalize(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return ProtocolConstants.defaultRelayURL
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix(wssPrefix) {
            return wssPrefix + String(trimmed.dropFirst(6))
        }
        if lower.hasPrefix(httpsPrefix) {
            return wssPrefix + String(trimmed.dropFirst(8))
        }
        if lower.hasPrefix(wsPrefix) {
            return wsPrefix + String(trimmed.dropFirst(5))
        }
        if lower.hasPrefix(httpPrefix) {
            return wsPrefix + String(trimmed.dropFirst(7))
        }
        return wssPrefix + trimmed
    }

    /// Extracts the host component from a normalized or raw relay URL.
    public static func extractHost(_ raw: String) -> String {
        let normalized = normalize(raw)
        var remainder = normalized
        if remainder.hasPrefix(wssPrefix) {
            remainder = String(remainder.dropFirst(6))
        } else if remainder.hasPrefix(wsPrefix) {
            remainder = String(remainder.dropFirst(5))
        }
        if let slashIdx = remainder.firstIndex(of: "/") {
            remainder = String(remainder[..<slashIdx])
        }
        // Handle bracketed IPv6 e.g. [::1]:8787
        if remainder.hasPrefix("["), let closeBracket = remainder.firstIndex(of: "]") {
            return String(remainder[...closeBracket])
        }
        if let colonIdx = remainder.firstIndex(of: ":") {
            remainder = String(remainder[..<colonIdx])
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns `true` when the relay URL points directly to a non-loopback IPv4 address,
    /// matching `SettingsStore.isIpv4RelayHost` (`^\d{1,3}(\.\d{1,3}){3}$`) 1:1.
    public static func isIPv4RelayHost(_ raw: String) -> Bool {
        let hostPart = extractHost(raw)
        let octets = hostPart.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        for part in octets {
            guard (1...3).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return false
            }
        }
        return hostPart != "127.0.0.1"
    }

    /// Alias for callers preferring `isPublicIPv4Host`.
    public static func isPublicIPv4Host(_ raw: String) -> Bool {
        isIPv4RelayHost(raw)
    }

    /// Matches `AppSettings.isRelayConfigured` (`SettingsStore.kt:57`).
    public static func isRelayConfigured(_ url: String) -> Bool {
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        return !clean.lowercased().contains("example.com")
    }

    /// Validates WAN TLS security policy (`RelayTransport.kt:299`):
    /// Blocks plaintext `ws` unless targeting loopback (`127.0.0.1`, `localhost`, `[::1]`).
    public static func validateWANSecurity(_ raw: String) -> Result<String, RelayURLValidationError> {
        let normalized = normalize(raw)
        let host = extractHost(normalized).lowercased()
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace }) else {
            return .failure(.invalidURLFormat)
        }
        if normalized.lowercased().hasPrefix(wsPrefix) {
            let isLoopback = (host == "127.0.0.1" || host == "localhost" || host == "[::1]")
            if !isLoopback {
                return .failure(.plaintextWSForbiddenOnWAN)
            }
        }
        guard URL(string: normalized) != nil else {
            return .failure(.invalidURLFormat)
        }
        return .success(normalized)
    }
}

// MARK: - LAN Direct Host & Port Parser (`LanCredentialStore.parseHostAndPort` 1:1)

public struct LANEndpoint: Codable, Sendable, Equatable, Hashable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int = ProtocolConstants.defaultLANPort) {
        self.host = host
        self.port = port
    }

    public var wsURLString: String {
        let sep = "/" + "/"
        return "ws:\(sep)\(host):\(port)"
    }

    public var healthzURLString: String {
        let sep = "/" + "/"
        return "http:\(sep)\(host):\(port)/healthz"
    }
}

public enum LANHostParser {
    private static let doubleSlash = "/" + "/"
    private static let wsPrefix = "ws:" + doubleSlash
    private static let wssPrefix = "wss:" + doubleSlash
    private static let httpPrefix = "http:" + doubleSlash
    private static let httpsPrefix = "https:" + doubleSlash

    /// Parses user input such as `192.168.1.50` or `192.168.1.5:18791`
    /// into `LANEndpoint(host, port)`. Returns `nil` if empty or invalid (`LanCredentialStore.kt:178-200` 1:1).
    public static func parse(
        _ raw: String,
        defaultPort: Int = ProtocolConstants.defaultLANPort
    ) -> LANEndpoint? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = cleaned.lowercased()
        if lower.hasPrefix(wsPrefix) {
            cleaned = String(cleaned.dropFirst(5))
        } else if lower.hasPrefix(wssPrefix) {
            cleaned = String(cleaned.dropFirst(6))
        } else if lower.hasPrefix(httpPrefix) {
            cleaned = String(cleaned.dropFirst(7))
        } else if lower.hasPrefix(httpsPrefix) {
            cleaned = String(cleaned.dropFirst(8))
        }

        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIdx])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let host: String
        let port: Int
        if let colonIdx = cleaned.firstIndex(of: ":") {
            host = String(cleaned[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portPart = String(cleaned[cleaned.index(after: colonIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Reject multiple colons or non-numeric port
            guard !portPart.isEmpty, portPart.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsedPort = Int(portPart) else {
                return nil
            }
            port = parsedPort
        } else {
            host = cleaned
            port = defaultPort
        }

        guard !host.isEmpty, (1...65535).contains(port),
              !host.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        return LANEndpoint(host: host, port: port)
    }
}

// MARK: - Desktop Project Folder Name Validator (`bridge/src/index.mjs:sanitizeProjectName` 1:1)

public enum ProjectNameValidationError: Error, Sendable, Equatable {
    case emptyName
    case dotReservedName
    case tooLong
    case illegalCharacters
    case windowsReservedWord

    public var userMessage: String {
        switch self {
        case .emptyName:
            return "请输入项目文件夹名称"
        case .dotReservedName:
            return "项目文件夹名称不合法"
        case .tooLong:
            return "项目文件夹名称不能超过 80 个字符"
        case .illegalCharacters:
            return "文件夹名称不能包含 \\ / : * ? \" < > | 等特殊字符"
        case .windowsReservedWord:
            return "该名称为 Windows 系统保留名称，请换一个名字"
        }
    }
}

/// Lightweight typed `Error` wrapping a human-readable message so `Result<T, ProtocolMessageError>`
/// satisfies Swift's `Failure: Error` constraint cleanly without retroactive `String: Error` conformance.
public struct ProtocolMessageError: Error, LocalizedError, Sendable, Equatable, Hashable, CustomStringConvertible, ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public init(stringLiteral value: String) {
        self.message = value
    }

    public init(stringInterpolation: DefaultStringInterpolation) {
        self.message = String(stringInterpolation: stringInterpolation)
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

public enum ProjectNameValidator {
    private static let windowsReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    private static let illegalCharSet = CharacterSet(charactersIn: "<>:\"/\\|?*")

    /// Validates and sanitizes a desktop project folder name (`bridge/src/index.mjs:60-78`).
    public static func validate(_ rawName: String) -> Result<String, ProjectNameValidationError> {
        var trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "." || last == " " {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return .failure(.emptyName)
        }
        if trimmed == "." || trimmed == ".." {
            return .failure(.dotReservedName)
        }
        if trimmed.count > 80 {
            return .failure(.tooLong)
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value <= 0x1F || illegalCharSet.contains(scalar) {
                return .failure(.illegalCharacters)
            }
        }
        if windowsReservedNames.contains(trimmed.uppercased()) {
            return .failure(.windowsReservedWord)
        }
        return .success(trimmed)
    }

    /// Convenience typed-message error wrapper matching Phase 1 signature.
    public static func sanitize(_ rawName: String) -> Result<String, ProtocolMessageError> {
        validate(rawName).mapError { ProtocolMessageError($0.userMessage) }
    }
}
