import Foundation
import Security
import ClawBridgeProtocol
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Transport Client Contract (Consumed by ClawBridgeCore, ClawBridgeSecurity, ClawBridgePlatform, ClawBridgeUI)

public typealias ConnectionTransporting = ConnectionTransportProtocol

public protocol ConnectionTransportProtocol: AnyObject, Sendable {
    var currentUiState: ConnectionUiState { get }
    var uiStateStream: AsyncStream<ConnectionUiState> { get }
    var incomingFrames: AsyncStream<InboundProtocolFrame> { get }
    var recoveryEvents: AsyncStream<ConnectionRecoveryEvent> { get }

    func start() async
    func stop(reason: String) async
    func reconnectNow() async
    func sendPingNow() async
    func onForegroundResume() async
    func submitPairingCode(_ code: String) async
    func unpairAndReset() async

    @discardableResult
    func sendEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) async -> SendEnvelopeOutcome

    /// Non-blocking synchronous send entry point matching Android `ConnectionTransport.sendEnvelope(...) -> Boolean`.
    /// Immediately returns `false` when the active socket is disconnected or when idempotency deduplication drops a duplicate mutation.
    @discardableResult
    func sendRawEnvelope(
        type: String,
        payloadJSON: String,
        reqId: String,
        policy: OutboundIdempotencyPolicy
    ) -> Bool
}

public extension ConnectionTransportProtocol {
    @discardableResult
    func sendEnvelope(
        type: String,
        payloadJSON: String = "{}",
        reqId: String = UUID().uuidString.lowercased()
    ) async -> SendEnvelopeOutcome {
        let inferred = OutboundIdempotencyPolicy.inferred(forType: type, payloadJSON: payloadJSON)
        return await sendEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: inferred)
    }

    @discardableResult
    func sendRawEnvelope(
        type: String,
        payloadJSON: String = "{}",
        reqId: String = UUID().uuidString.lowercased()
    ) -> Bool {
        let inferred = OutboundIdempotencyPolicy.inferred(forType: type, payloadJSON: payloadJSON)
        return sendRawEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: inferred)
    }

    @discardableResult
    func sendEnvelope(
        type: String,
        payloadData: Data,
        reqId: String = UUID().uuidString.lowercased()
    ) -> Bool {
        let payloadJSON = String(data: payloadData, encoding: .utf8) ?? "{}"
        let inferred = OutboundIdempotencyPolicy.inferred(forType: type, payloadJSON: payloadJSON)
        return sendRawEnvelope(type: type, payloadJSON: payloadJSON, reqId: reqId, policy: inferred)
    }

    @discardableResult
    func sendTypedEnvelope<P: Codable & Sendable & Equatable>(
        type: ProtocolMessageType,
        payload: P,
        reqId: String = UUID().uuidString.lowercased()
    ) -> Bool {
        guard let encoded = try? JSONEncoder().encode(payload),
              let payloadJSON = String(data: encoded, encoding: .utf8) else {
            return false
        }
        let inferred = OutboundIdempotencyPolicy.inferred(forType: type.rawValue, payloadJSON: payloadJSON)
        return sendRawEnvelope(type: type.rawValue, payloadJSON: payloadJSON, reqId: reqId, policy: inferred)
    }
}

// MARK: - Device Display Name Helper

public enum DeviceIdentityHelper {
    public static func currentDeviceDisplayName() -> String {
        #if canImport(UIKit) && !os(watchOS)
        if Thread.isMainThread {
            let name = MainActor.assumeIsolated { UIDevice.current.name }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return String(trimmed.prefix(64)) }
        }
        return "iPhone"
        #else
        let host = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "ClawBridge iOS" : String(host.prefix(64))
        #endif
    }

    public static func currentTimestampMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}

// MARK: - Pluggable WebSocket Engine (Testable + Production URLSessionWebSocketTask)

public enum WebSocketWireEvent: Sendable {
    case opened
    case textFrame(String)
    case binaryFrameRejected(byteCount: Int)
    case closed(code: Int, reason: String)
    case failed(errorDescription: String, isTLSHandshakeFailure: Bool)
}

public protocol ManagedWebSocketConnectionProtocol: AnyObject, Sendable {
    var events: AsyncStream<WebSocketWireEvent> { get }
    var isRunning: Bool { get }
    /// Sends a UTF-8 JSON text frame ONLY (Protocol v1 strictly forbids WebSocket binary frames).
    func sendText(_ text: String) async throws
    /// Sends a WebSocket control-frame Ping for <100ms foreground half-open zombie detection.
    func sendControlPing() async throws
    func close(code: Int, reason: String)
    func cancelImmediately()
}

public struct WebSocketDialOptions: Sendable, Equatable {
    public let url: URL
    public let mode: ConnectionMode
    public let trustSelfSignedTLS: Bool
    public let expectedTLSHost: String?
    public let connectTimeoutSeconds: TimeInterval

    public init(
        url: URL,
        mode: ConnectionMode,
        trustSelfSignedTLS: Bool = false,
        expectedTLSHost: String? = nil,
        connectTimeoutSeconds: TimeInterval = 10.0
    ) {
        self.url = url
        self.mode = mode
        self.trustSelfSignedTLS = trustSelfSignedTLS
        self.expectedTLSHost = expectedTLSHost
        self.connectTimeoutSeconds = connectTimeoutSeconds
    }
}

public protocol WebSocketClientFactoryProtocol: Sendable {
    func openConnection(_ options: WebSocketDialOptions) -> ManagedWebSocketConnectionProtocol
}

// MARK: - Resilient DNS-over-HTTPS (AliDNS 223.5.5.5 + Cloudflare 1.1.1.1 Fallback, Fake-IP Filtered)

public actor DoHResolver {
    public static let shared = DoHResolver()

    private struct CacheEntry {
        let ipv4Addresses: [String]
        let expiresAtMs: Int64
    }

    private var cache: [String: CacheEntry] = [:]

    public init() {}

    public static func isFakeTunnelIPv4(_ ip: String) -> Bool {
        ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.")
    }

    public func resolveIPv4(hostname: String, nowMs: Int64 = DeviceIdentityHelper.currentTimestampMs()) async -> [String] {
        let cleanHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanHost.isEmpty else { return [] }
        if let hit = cache[cleanHost], hit.expiresAtMs > nowMs {
            return hit.ipv4Addresses
        }

        let providers: [(urlString: String, hostHeader: String)] = [
            ("https://223.5.5.5/resolve?name=\(cleanHost)&type=1", "dns.alidns.com"),
            ("https://1.1.1.1/dns-query?name=\(cleanHost)&type=A", "cloudflare-dns.com"),
        ]

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 3.5
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        for provider in providers {
            guard let url = URL(string: provider.urlString) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue(provider.hostHeader, forHTTPHeaderField: "Host")
            req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let answers = root["Answer"] as? [[String: Any]] else {
                    continue
                }
                let ips = answers.compactMap { ans -> String? in
                    let typeNum = (ans["type"] as? Int) ?? Int((ans["type"] as? String) ?? "")
                    guard typeNum == 1, let ip = ans["data"] as? String, !ip.isEmpty else { return nil }
                    return Self.isFakeTunnelIPv4(ip) ? nil : ip
                }
                if !ips.isEmpty {
                    cache[cleanHost] = CacheEntry(ipv4Addresses: ips, expiresAtMs: nowMs + 300_000)
                    return ips
                }
            } catch {
                continue
            }
        }
        return []
    }
}

// MARK: - Strict Host-Bound Self-Signed TLS Policy Evaluator

public enum ServerTrustDisposition: Sendable, Equatable {
    case acceptSelfSignedForBoundHost(host: String)
    case requireStandardSystemCATrust
    case rejectHandshake(reason: String)
}

public enum WANServerTrustPolicyEvaluator {
    /// Evaluates whether a TLS ServerTrust challenge is permitted under ClawBridge's strict host-pinning rules:
    /// 1. `configuredHost` MUST be non-empty and `challengedHost` MUST match `configuredHost` (prevents redirect / proxy MITM).
    /// 2. When `allowSelfSignedTLS == false` (or `mode != .wan`), requires standard OS CA chain validation (`requireStandardSystemCATrust`).
    /// 3. When `allowSelfSignedTLS == true` on `.wan`, ONLY accepts a self-signed certificate if:
    ///    - `challengedHost == configuredHost`, AND
    ///    - Any presented leaf certificate identity (`leafCommonName` / `sanHosts`) matches `configuredHost`
    ///      (if a certificate claims another host/IP such as `evil.attacker.com` or `198.51.100.99`, it is rejected immediately!).
    public static func evaluatePolicy(
        mode: ConnectionMode,
        allowSelfSignedTLS: Bool,
        configuredHost: String,
        challengedHost: String,
        leafCommonName: String? = nil,
        sanHosts: [String] = []
    ) -> ServerTrustDisposition {
        let normConfigured = normalizeHost(configuredHost)
        let normChallenged = normalizeHost(challengedHost)

        guard !normConfigured.isEmpty else {
            return .rejectHandshake(reason: "empty_configured_host")
        }
        guard normChallenged == normConfigured else {
            return .rejectHandshake(reason: "challenge_host_mismatch:expected=\(normConfigured),actual=\(normChallenged)")
        }
        guard mode == .wan && allowSelfSignedTLS else {
            return .requireStandardSystemCATrust
        }

        let candidateCertHosts = ([leafCommonName].compactMap { $0 } + sanHosts)
            .map { normalizeHost($0) }
            .filter { !$0.isEmpty }

        if !candidateCertHosts.isEmpty {
            let matchesTarget = candidateCertHosts.contains { certHost in
                hostMatchesPattern(targetHost: normConfigured, certHostPattern: certHost)
            }
            if !matchesTarget {
                return .rejectHandshake(
                    reason: "spoofed_cert_host:expected=\(normConfigured),presented=\(candidateCertHosts.joined(separator: ","))"
                )
            }
        }

        return .acceptSelfSignedForBoundHost(host: normConfigured)
    }

    /// Evaluates the runtime `SecTrust` fallback decision once `evaluatePolicy` returns `.acceptSelfSignedForBoundHost`:
    /// - Primary path: `sslPinnedTrustPassed == true` (`SecPolicyCreateSSL(true, boundHost)` anchored to `[leaf]`).
    /// - Legacy CN-only fallback: ONLY permitted when `leafCommonName` is explicitly non-empty, matches `boundHost`,
    ///   AND `[leaf]`-anchored `SecPolicyCreateBasicX509()` signature/validity check passes (`basicX509PinnedPassed == true`).
    /// - A SAN-only spoofed certificate (`leafCommonName == nil` and `sslPinnedTrustPassed == false`) is ALWAYS rejected!
    public static func shouldAcceptPinnedOrLegacyCNTrust(
        boundHost: String,
        sslPinnedTrustPassed: Bool,
        basicX509PinnedPassed: Bool,
        leafCommonName: String?
    ) -> Bool {
        if sslPinnedTrustPassed {
            return true
        }
        guard let cn = leafCommonName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cn.isEmpty,
              basicX509PinnedPassed else {
            return false
        }
        return hostMatchesPattern(targetHost: boundHost, certHostPattern: cn)
    }

    public static func normalizeHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("[") && s.hasSuffix("]") && s.count >= 2 {
            s.removeFirst()
            s.removeLast()
        }
        if s.hasSuffix(".") {
            s.removeLast()
        }
        return s
    }

    public static func hostMatchesPattern(targetHost: String, certHostPattern: String) -> Bool {
        let target = normalizeHost(targetHost)
        let pattern = normalizeHost(certHostPattern)
        guard !target.isEmpty && !pattern.isEmpty else { return false }
        if target == pattern { return true }

        // Wildcard DNS certificate matching (*.example.com matches sub.example.com, never bare IPv4 or root domain)
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst(1)) // ".example.com"
            guard suffix.count > 1, !isIPv4Literal(target), target.hasSuffix(suffix) else {
                return false
            }
            let prefixLabel = String(target.dropLast(suffix.count))
            return !prefixLabel.isEmpty && !prefixLabel.contains(".")
        }
        return false
    }

    private static func isIPv4Literal(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part) else { return false }
            return (0...255).contains(n)
        }
    }
}

// MARK: - Production URLSessionWebSocketTask Implementation + Self-Signed TLS Delegate

public final class URLSessionWebSocketClientFactory: WebSocketClientFactoryProtocol {
    public init() {}

    public func openConnection(_ options: WebSocketDialOptions) -> ManagedWebSocketConnectionProtocol {
        URLSessionManagedWebSocketConnection(options: options)
    }
}

private final class URLSessionManagedWebSocketConnection: NSObject, ManagedWebSocketConnectionProtocol, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let events: AsyncStream<WebSocketWireEvent>
    private let continuation: AsyncStream<WebSocketWireEvent>.Continuation
    private let options: WebSocketDialOptions
    private let stateLock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var terminalEmitted = false

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !terminalEmitted, let t = task else { return false }
        return t.state == .running && t.closeCode == .invalid
    }

    init(options: WebSocketDialOptions) {
        self.options = options
        var capturedContinuation: AsyncStream<WebSocketWireEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(512)) { cont in
            capturedContinuation = cont
        }
        self.continuation = capturedContinuation
        super.init()

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = options.connectTimeoutSeconds
        config.timeoutIntervalForResource = 0

        if options.mode == .lan {
            // Strictly bypass system/VPN HTTP/SOCKS proxies and block 5G/4G cellular routing on LAN Direct
            config.connectionProxyDictionary = [AnyHashable: Any]()
            config.allowsCellularAccess = false
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
        }

        let builtSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        var req = URLRequest(url: options.url, timeoutInterval: options.connectTimeoutSeconds)
        if options.mode == .lan {
            req.allowsCellularAccess = false
            req.allowsExpensiveNetworkAccess = true
            req.allowsConstrainedNetworkAccess = true
        }
        let wsTask = builtSession.webSocketTask(with: req)
        // CRITICAL iOS override: Apple Foundation defaults maximumMessageSize to 1 MB; Protocol v1 requires 16 MB!
        wsTask.maximumMessageSize = ProtocolConstants.maxFrameBytes

        stateLock.lock()
        self.session = builtSession
        self.task = wsTask
        stateLock.unlock()

        wsTask.resume()
    }

    func sendText(_ text: String) async throws {
        let currentTask: URLSessionWebSocketTask? = {
            stateLock.lock()
            defer { stateLock.unlock() }
            return terminalEmitted ? nil : task
        }()
        guard let currentTask else {
            throw URLError(.networkConnectionLost)
        }
        // Strictly send UTF-8 text frames ONLY — never .data(...) binary frames
        try await currentTask.send(.string(text))
    }

    func sendControlPing() async throws {
        let currentTask: URLSessionWebSocketTask? = {
            stateLock.lock()
            defer { stateLock.unlock() }
            return terminalEmitted ? nil : task
        }()
        guard let currentTask else {
            throw URLError(.networkConnectionLost)
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            currentTask.sendPing { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: ())
                }
            }
        }
    }

    func close(code: Int, reason: String) {
        let (wsTask, urlSession): (URLSessionWebSocketTask?, URLSession?) = {
            stateLock.lock()
            defer { stateLock.unlock() }
            let pair = (task, session)
            task = nil
            session = nil
            return pair
        }()
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: max(1000, min(4999, code))) ?? .normalClosure
        wsTask?.cancel(with: closeCode, reason: reason.data(using: .utf8))
        urlSession?.finishTasksAndInvalidate()
        emitTerminalOnce(.closed(code: code, reason: reason))
    }

    func cancelImmediately() {
        let (wsTask, urlSession): (URLSessionWebSocketTask?, URLSession?) = {
            stateLock.lock()
            defer { stateLock.unlock() }
            let pair = (task, session)
            task = nil
            session = nil
            return pair
        }()
        wsTask?.cancel()
        urlSession?.invalidateAndCancel()
        emitTerminalOnce(.closed(code: 1006, reason: "cancelled"))
    }

    private func emitTerminalOnce(_ event: WebSocketWireEvent) {
        let shouldEmit: Bool = {
            stateLock.lock()
            defer { stateLock.unlock() }
            if terminalEmitted { return false }
            terminalEmitted = true
            return true
        }()
        if shouldEmit {
            continuation.yield(event)
            continuation.finish()
        }
    }

    private func receiveNextLoop(on wsTask: URLSessionWebSocketTask) {
        wsTask.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.continuation.yield(.textFrame(text))
                case .data(let binary):
                    self.continuation.yield(.binaryFrameRejected(byteCount: binary.count))
                @unknown default:
                    break
                }
                self.receiveNextLoop(on: wsTask)
            case .failure(let error):
                let nsErr = error as NSError
                let isTLS = Self.isTLSError(nsErr)
                let closeCodeVal = wsTask.closeCode.rawValue
                if closeCodeVal != 0 {
                    let reasonStr = wsTask.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    self.emitTerminalOnce(.closed(code: closeCodeVal, reason: reasonStr))
                } else {
                    self.emitTerminalOnce(.failed(errorDescription: error.localizedDescription, isTLSHandshakeFailure: isTLS))
                }
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate & TLS ServerTrust Challenge

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        continuation.yield(.opened)
        receiveNextLoop(on: webSocketTask)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        session.finishTasksAndInvalidate()
        emitTerminalOnce(.closed(code: closeCode.rawValue, reason: reasonStr))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsErr = error as NSError
        session.finishTasksAndInvalidate()
        emitTerminalOnce(.failed(errorDescription: error.localizedDescription, isTLSHandshakeFailure: Self.isTLSError(nsErr)))
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let challengedHost = challenge.protectionSpace.host
        let expectedHost = options.expectedTLSHost ?? options.url.host ?? ""
        let leafCN = Self.extractLeafCommonName(from: serverTrust)

        let disposition = WANServerTrustPolicyEvaluator.evaluatePolicy(
            mode: options.mode,
            allowSelfSignedTLS: options.trustSelfSignedTLS,
            configuredHost: expectedHost,
            challengedHost: challengedHost,
            leafCommonName: leafCN
        )

        switch disposition {
        case .rejectHandshake:
            completionHandler(.cancelAuthenticationChallenge, nil)

        case .acceptSelfSignedForBoundHost(let boundHost):
            let sslPinnedPassed = Self.evaluateSelfSignedPinnedTrust(serverTrust: serverTrust, expectedHost: boundHost)
            let basicX509Passed = sslPinnedPassed ? true : Self.evaluateBasicX509PinnedTrust(serverTrust: serverTrust)
            if WANServerTrustPolicyEvaluator.shouldAcceptPinnedOrLegacyCNTrust(
                boundHost: boundHost,
                sslPinnedTrustPassed: sslPinnedPassed,
                basicX509PinnedPassed: basicX509Passed,
                leafCommonName: leafCN
            ) {
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }

        case .requireStandardSystemCATrust:
            var cfError: CFError?
            if SecTrustEvaluateWithError(serverTrust, &cfError) {
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    private static func extractLeafCommonName(from serverTrust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            return nil
        }
        var cfName: CFString?
        let status = SecCertificateCopyCommonName(leaf, &cfName)
        if status == errSecSuccess, let name = cfName as String?, !name.isEmpty {
            return name
        }
        return nil
    }

    private static func evaluateSelfSignedPinnedTrust(serverTrust: SecTrust, expectedHost: String) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            return false
        }
        let sslPolicy = SecPolicyCreateSSL(true, expectedHost as CFString)
        var customTrust: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, sslPolicy, &customTrust) == errSecSuccess,
              let pinnedTrust = customTrust else {
            return false
        }
        SecTrustSetAnchorCertificates(pinnedTrust, [leaf] as CFArray)
        SecTrustSetAnchorCertificatesOnly(pinnedTrust, true)
        var cfError: CFError?
        return SecTrustEvaluateWithError(pinnedTrust, &cfError)
    }

    private static func evaluateBasicX509PinnedTrust(serverTrust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            return false
        }
        let basicPolicy = SecPolicyCreateBasicX509()
        var customTrust: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, basicPolicy, &customTrust) == errSecSuccess,
              let pinnedTrust = customTrust else {
            return false
        }
        SecTrustSetAnchorCertificates(pinnedTrust, [leaf] as CFArray)
        SecTrustSetAnchorCertificatesOnly(pinnedTrust, true)
        var cfError: CFError?
        return SecTrustEvaluateWithError(pinnedTrust, &cfError)
    }

    private static func isTLSError(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        let tlsCodes: Set<Int> = [
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorSecureConnectionFailed,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired,
        ]
        return tlsCodes.contains(error.code)
    }
}
