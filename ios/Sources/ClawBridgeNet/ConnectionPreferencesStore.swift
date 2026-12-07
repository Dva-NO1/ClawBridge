import Foundation
import ClawBridgeProtocol
import ClawBridgeSecurity

/// Thread-safe App Group (`group.com.clawbridge.mobile`) non-secret connection preferences store.
/// Secret tokens (`deviceId`, `deviceToken`, `pairedBridgeId`, `lanToken`) are strictly isolated in `KeychainVault`.
public final class ConnectionPreferencesStore: @unchecked Sendable {
    public static let appGroupSuiteName = "group.com.clawbridge.mobile"
    public static let defaultRelayURL = ProtocolConstants.defaultRelayURL

    public enum Keys {
        public static let relayURL = "relay_url"
        public static let relayURLCamel = "relayUrl"
        public static let trustSelfSigned = "trust_self_signed"
        public static let connectionMode = "connection_mode"
        public static let connectionModeCamel = "connectionMode"
        public static let autoNetworkSwitch = "auto_network_switch"
        public static let lanKnownIp = "lan_known_ip"
        public static let lanKnownPort = "lan_known_port"
        public static let lanManualHost = "lan_manual_host"
        public static let lanBridgeName = "lan_bridge_name"
        public static let lanBridgeId = "lan_bridge_id"
        public static let activeOpenSessionId = "net_recovery_open_session_id"
        public static let activeOpenSessionSource = "net_recovery_open_session_source"
        public static let appVersionOverride = "net_app_version_override"
    }

    private let lock = NSLock()
    public let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults? = nil) {
        if let provided = userDefaults {
            self.userDefaults = provided
        } else {
            self.userDefaults = UserDefaults(suiteName: Self.appGroupSuiteName) ?? .standard
        }
    }

    public var relayUrl: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            let raw = userDefaults.string(forKey: Keys.relayURL)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? Self.defaultRelayURL : RelayURLNormalizer.normalize(raw)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let normalized = RelayURLNormalizer.normalize(newValue)
            userDefaults.set(normalized, forKey: Keys.relayURL)
            userDefaults.set(normalized, forKey: Keys.relayURLCamel)
        }
    }

    public var trustSelfSigned: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if userDefaults.object(forKey: Keys.trustSelfSigned) == nil {
                return false
            }
            return userDefaults.bool(forKey: Keys.trustSelfSigned)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue, forKey: Keys.trustSelfSigned)
        }
    }

    /// Alias for `trustSelfSigned` used by TLS security policy callers.
    public var allowSelfSignedTls: Bool {
        get { trustSelfSigned }
        set { trustSelfSigned = newValue }
    }

    public var connectionMode: ConnectionMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return ConnectionMode.fromWire(userDefaults.string(forKey: Keys.connectionMode))
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue.rawValue, forKey: Keys.connectionMode)
            userDefaults.set(newValue.rawValue, forKey: Keys.connectionModeCamel)
        }
    }

    public var autoNetworkSwitch: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if userDefaults.object(forKey: Keys.autoNetworkSwitch) == nil {
                return true
            }
            return userDefaults.bool(forKey: Keys.autoNetworkSwitch)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue, forKey: Keys.autoNetworkSwitch)
        }
    }

    public var lanKnownIp: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return userDefaults.string(forKey: Keys.lanKnownIp) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanKnownIp)
        }
    }

    public var lanKnownPort: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            let val = userDefaults.integer(forKey: Keys.lanKnownPort)
            return (1...65535).contains(val) ? val : ProtocolConstants.defaultLANPort
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let valid = (1...65535).contains(newValue) ? newValue : ProtocolConstants.defaultLANPort
            userDefaults.set(valid, forKey: Keys.lanKnownPort)
        }
    }

    public var lanManualHost: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return userDefaults.string(forKey: Keys.lanManualHost) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanManualHost)
        }
    }

    public var lanBridgeName: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return userDefaults.string(forKey: Keys.lanBridgeName) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanBridgeName)
        }
    }

    public var lanBridgeId: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return userDefaults.string(forKey: Keys.lanBridgeId) ?? ""
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanBridgeId)
        }
    }

    public var isRelayConfigured: Bool {
        RelayURLNormalizer.isRelayConfigured(relayUrl)
    }

    public var appVersion: String {
        lock.lock()
        defer { lock.unlock() }
        if let override = userDefaults.string(forKey: Keys.appVersionOverride), !override.isEmpty {
            return override
        }
        if let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !bundleVer.isEmpty {
            return bundleVer
        }
        return "2.3.5"
    }

    /// Updates WAN relay configuration. Per Spec 3.4 #6 & Android `SettingsStore.updateRelayConfig`,
    /// changing `relayUrl` clears WAN pairing credentials and rotates `deviceId`, while leaving LAN credentials untouched.
    @discardableResult
    public func updateRelayConfig(
        newUrlRaw: String,
        trustSelfSigned: Bool?,
        vault: KeychainVault
    ) throws -> Bool {
        let normalized = RelayURLNormalizer.normalize(newUrlRaw)
        let effectiveTrust = trustSelfSigned ?? (RelayURLNormalizer.isIPv4RelayHost(normalized) ? true : self.trustSelfSigned)

        let urlChanged: Bool = {
            lock.lock()
            defer { lock.unlock() }
            let currentRaw = userDefaults.string(forKey: Keys.relayURL)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let previousNormalized = currentRaw.isEmpty ? Self.defaultRelayURL : RelayURLNormalizer.normalize(currentRaw)
            let changed = previousNormalized != normalized
            userDefaults.set(normalized, forKey: Keys.relayURL)
            userDefaults.set(normalized, forKey: Keys.relayURLCamel)
            userDefaults.set(effectiveTrust, forKey: Keys.trustSelfSigned)
            return changed
        }()

        if urlChanged {
            try vault.clearWanPairing(rotateDeviceId: true)
        }
        return urlChanged
    }

    public func updateKnownLanEndpoint(host: String, port: Int) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        userDefaults.set(cleanHost, forKey: Keys.lanKnownIp)
        let cleanPort = (1...65535).contains(port) ? port : ProtocolConstants.defaultLANPort
        userDefaults.set(cleanPort, forKey: Keys.lanKnownPort)
    }

    public func saveLanPairingMetadata(
        bridgeDeviceId: String,
        bridgeDeviceName: String,
        connectedIp: String,
        connectedPort: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        userDefaults.set(bridgeDeviceId.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanBridgeId)
        userDefaults.set(bridgeDeviceName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.lanBridgeName)
        let cleanIp = connectedIp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanIp.isEmpty {
            userDefaults.set(cleanIp, forKey: Keys.lanKnownIp)
        }
        let cleanPort = (1...65535).contains(connectedPort) ? connectedPort : ProtocolConstants.defaultLANPort
        userDefaults.set(cleanPort, forKey: Keys.lanKnownPort)
    }

    public func clearLanPairingMetadata(keepKnownIp: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        userDefaults.removeObject(forKey: Keys.lanBridgeId)
        userDefaults.removeObject(forKey: Keys.lanBridgeName)
        if !keepKnownIp {
            userDefaults.removeObject(forKey: Keys.lanKnownIp)
            userDefaults.removeObject(forKey: Keys.lanKnownPort)
        }
    }

    public func lanSnapshot(vault: KeychainVault) -> LANPairingSnapshot {
        let hasToken = !vault.getLanToken().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        lock.lock()
        defer { lock.unlock() }
        let portVal = userDefaults.integer(forKey: Keys.lanKnownPort)
        return LANPairingSnapshot(
            hasLanToken: hasToken,
            bridgeDeviceId: userDefaults.string(forKey: Keys.lanBridgeId) ?? "",
            bridgeDeviceName: userDefaults.string(forKey: Keys.lanBridgeName) ?? "",
            knownIp: userDefaults.string(forKey: Keys.lanKnownIp) ?? "",
            knownPort: (1...65535).contains(portVal) ? portVal : ProtocolConstants.defaultLANPort,
            manualHostOverride: userDefaults.string(forKey: Keys.lanManualHost) ?? ""
        )
    }

    public func saveActiveOpenSession(sessionId: String?, source: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let sid = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            userDefaults.set(sid, forKey: Keys.activeOpenSessionId)
            userDefaults.set((source?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "antigravity", forKey: Keys.activeOpenSessionSource)
        } else {
            userDefaults.removeObject(forKey: Keys.activeOpenSessionId)
            userDefaults.removeObject(forKey: Keys.activeOpenSessionSource)
        }
    }

    public func loadActiveOpenSession() -> (sessionId: String, source: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let sid = userDefaults.string(forKey: Keys.activeOpenSessionId), !sid.isEmpty else {
            return nil
        }
        let src = userDefaults.string(forKey: Keys.activeOpenSessionSource) ?? "antigravity"
        return (sid, src)
    }
}
