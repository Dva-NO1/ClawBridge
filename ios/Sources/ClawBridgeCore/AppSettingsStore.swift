import Foundation
import Combine
import ClawBridgeProtocol
import ClawBridgeSecurity

/// Centralized App Group (`group.com.clawbridge.mobile`) settings, theme overrides,
/// per-session instant chat drafts (`draft_<sessionId>`), and reading scroll anchors (`pos_<sessionId>`).
///
/// Aligned 1:1 with Android `SettingsStore.kt` & Alignment Spec v1.1 §3.4 #6 & §4:
/// - Secrets (`deviceId`, `deviceToken`, `pairedBridgeId`, `lanToken`, `pinHash`, `pinSalt`) live exclusively in `KeychainVault`.
/// - Changing `relayUrl` clears WAN credentials (`deviceToken`, `pairedBridgeId`) and rotates `deviceId`, while preserving LAN credentials.
/// - Synchronizes both snake_case (`ConnectionPreferencesStore` / `SecurityStoreConstants`) and camelCase (`AppGroupSharedContainer`) keys in `UserDefaults`.
@MainActor
public final class AppSettingsStore: ObservableObject {
    public static let appGroupSuiteName: String = ProtocolConstants.appGroupIdentifier
    public static let defaultRelayURL: String = ProtocolConstants.defaultRelayURL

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

        public static let biometricUnlockEnabled = "biometric_unlock_enabled"
        public static let biometricUnlockEnabledCamel = "biometricUnlockEnabled"
        public static let requirePinForSend = "require_pin_for_send"
        public static let requirePinForSendCamel = "requirePinForSend"
        public static let notificationsEnabled = "notifications_enabled"
        public static let notificationsEnabledCamel = "notificationsEnabled"
        public static let taskDoneNotifyEnabled = "task_done_notify_enabled"
        public static let taskDoneNotifyEnabledCamel = "taskDoneNotifyEnabled"
        public static let dndEnabled = "dnd_enabled"
        public static let dndEnabledCamel = "dndEnabled"
        public static let dndStart = "dnd_start"
        public static let dndStartCamel = "dndStart"
        public static let dndEnd = "dnd_end"
        public static let dndEndCamel = "dndEnd"
        public static let morningSchedule = "morning_schedule"
        public static let nightSchedule = "night_schedule"

        public static let pinnedSessions = "pinned_session_ids"
        public static let projectsRootDir = "projects_root_dir"

        public static let themeDarkMode = "theme_dark_mode"
        public static let themePresetId = "theme_preset_id"
        public static let themeDarkOverrides = "theme_dark_overrides"
        public static let themeLightOverrides = "theme_light_overrides"

        public static let draftPrefix = "draft_"
        public static let scrollPositionPrefix = "pos_"
    }

    public let userDefaults: UserDefaults

    @Published public private(set) var settings: AppSettings
    /// Alias matching `ClawBridgeUI` binding conventions.
    public var appSettings: AppSettings { settings }

    /// In-memory + App Group persisted unsent chat input drafts (`sessionId -> draftText`).
    @Published public private(set) var sessionDrafts: [String: String] = [:]

    public init(userDefaults: UserDefaults? = nil) {
        let resolvedDefaults = userDefaults ?? UserDefaults(suiteName: Self.appGroupSuiteName) ?? .standard
        self.userDefaults = resolvedDefaults
        self.settings = Self.loadSettings(from: resolvedDefaults)
        self.sessionDrafts = Self.loadDrafts(from: resolvedDefaults)
    }

    /// Reloads settings and drafts from `UserDefaults` (e.g., when returning from ShareExtension or Settings).
    public func reloadFromUserDefaults() {
        self.settings = Self.loadSettings(from: userDefaults)
        self.sessionDrafts = Self.loadDrafts(from: userDefaults)
    }

    // MARK: - Connection & Relay Preferences

    /// Spec 5.5 & v1.1 §3.4 #6: Saving a changed `relayUrl` normalizes URL, auto-enables `trustSelfSigned`
    /// if raw IPv4 when not explicitly overridden, clears WAN pairing credentials, and rotates `deviceId`.
    /// LAN pairing credentials remain untouched.
    @discardableResult
    public func updateRelayConfig(
        newUrlRaw: String,
        trustSelfSigned: Bool?,
        vault: KeychainVault? = nil
    ) -> Bool {
        let normalized = Self.normalizeRelayURL(newUrlRaw)
        let prevNormalized = Self.normalizeRelayURL(settings.relayUrl)
        let urlChanged = prevNormalized != normalized
        let resolvedTrust = trustSelfSigned ?? (Self.isIPv4RelayHost(normalized) ? true : settings.trustSelfSigned)

        userDefaults.set(normalized, forKey: Keys.relayURL)
        userDefaults.set(normalized, forKey: Keys.relayURLCamel)
        userDefaults.set(resolvedTrust, forKey: Keys.trustSelfSigned)

        settings.relayUrl = normalized
        settings.trustSelfSigned = resolvedTrust

        if urlChanged, let vault {
            try? vault.clearWanPairing(rotateDeviceId: true)
        }
        return urlChanged
    }

    public func setConnectionMode(_ mode: ConnectionMode) {
        userDefaults.set(mode.rawValue, forKey: Keys.connectionMode)
        userDefaults.set(mode.rawValue, forKey: Keys.connectionModeCamel)
        settings.connectionMode = mode
    }

    public func setConnectionMode(_ rawWire: String) {
        setConnectionMode(ConnectionMode.fromWire(rawWire))
    }

    public func setAutoNetworkSwitch(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Keys.autoNetworkSwitch)
        settings.autoNetworkSwitch = enabled
    }

    public func updateLanHostCache(
        knownIp: String? = nil,
        knownPort: Int? = nil,
        manualHost: String? = nil,
        bridgeName: String? = nil
    ) {
        if let knownIp {
            let clean = knownIp.trimmingCharacters(in: .whitespacesAndNewlines)
            userDefaults.set(clean, forKey: Keys.lanKnownIp)
            settings.lanKnownIp = clean
        }
        if let knownPort, (1...65535).contains(knownPort) {
            userDefaults.set(knownPort, forKey: Keys.lanKnownPort)
            settings.lanKnownPort = knownPort
        }
        if let manualHost {
            let clean = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
            userDefaults.set(clean, forKey: Keys.lanManualHost)
            settings.lanManualHost = clean
        }
        if let bridgeName {
            let clean = bridgeName.trimmingCharacters(in: .whitespacesAndNewlines)
            userDefaults.set(clean, forKey: Keys.lanBridgeName)
            settings.lanBridgeName = clean
        }
    }

    // MARK: - Pinned Sessions & Workspace Directory

    public func togglePinSession(_ sessionId: String) {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var current = settings.pinnedSessionIds
        if current.contains(trimmed) {
            current.remove(trimmed)
        } else {
            current.insert(trimmed)
        }
        settings.pinnedSessionIds = current
        userDefaults.set(Array(current).sorted(), forKey: Keys.pinnedSessions)
    }

    public func isSessionPinned(_ sessionId: String) -> Bool {
        settings.pinnedSessionIds.contains(sessionId)
    }

    public func saveCachedProjectsRootDir(_ dir: String) {
        let clean = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        userDefaults.set(clean, forKey: Keys.projectsRootDir)
        settings.projectsRootDir = clean
    }

    // MARK: - Security & Notification Preferences

    /// Updates security and notification preferences in App Group `UserDefaults`.
    /// Note: If `hasPin == false`, attempting to enable `biometricUnlockEnabled` is ignored to uphold the PIN baseline.
    public func updatePreferences(
        biometricUnlockEnabled: Bool? = nil,
        hasPinConfigured: Bool? = nil,
        requirePinForSend: Bool? = nil,
        notificationsEnabled: Bool? = nil,
        taskDoneNotifyEnabled: Bool? = nil,
        dndEnabled: Bool? = nil,
        dndStart: String? = nil,
        dndEnd: String? = nil,
        morningSchedule: String? = nil,
        nightSchedule: String? = nil
    ) {
        if let hasPinConfigured {
            userDefaults.set(hasPinConfigured, forKey: "hasPinConfigured")
        }
        if let biometricUnlockEnabled {
            let pinOk = hasPinConfigured ?? (userDefaults.object(forKey: "hasPinConfigured") as? Bool ?? true)
            if !biometricUnlockEnabled || pinOk {
                userDefaults.set(biometricUnlockEnabled, forKey: Keys.biometricUnlockEnabled)
                userDefaults.set(biometricUnlockEnabled, forKey: Keys.biometricUnlockEnabledCamel)
                settings.biometricUnlockEnabled = biometricUnlockEnabled
            }
        }
        if let requirePinForSend {
            userDefaults.set(requirePinForSend, forKey: Keys.requirePinForSend)
            userDefaults.set(requirePinForSend, forKey: Keys.requirePinForSendCamel)
            settings.requirePinForSend = requirePinForSend
        }
        if let notificationsEnabled {
            userDefaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled)
            userDefaults.set(notificationsEnabled, forKey: Keys.notificationsEnabledCamel)
            settings.notificationsEnabled = notificationsEnabled
        }
        if let taskDoneNotifyEnabled {
            userDefaults.set(taskDoneNotifyEnabled, forKey: Keys.taskDoneNotifyEnabled)
            userDefaults.set(taskDoneNotifyEnabled, forKey: Keys.taskDoneNotifyEnabledCamel)
            settings.taskDoneNotifyEnabled = taskDoneNotifyEnabled
        }
        if let dndEnabled {
            userDefaults.set(dndEnabled, forKey: Keys.dndEnabled)
            userDefaults.set(dndEnabled, forKey: Keys.dndEnabledCamel)
            settings.dndEnabled = dndEnabled
        }
        if let dndStart, !dndStart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = dndStart.trimmingCharacters(in: .whitespacesAndNewlines)
            userDefaults.set(clean, forKey: Keys.dndStart)
            userDefaults.set(clean, forKey: Keys.dndStartCamel)
            settings.dndStart = clean
        }
        if let dndEnd, !dndEnd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = dndEnd.trimmingCharacters(in: .whitespacesAndNewlines)
            userDefaults.set(clean, forKey: Keys.dndEnd)
            userDefaults.set(clean, forKey: Keys.dndEndCamel)
            settings.dndEnd = clean
        }
        if let morningSchedule {
            userDefaults.set(morningSchedule, forKey: Keys.morningSchedule)
            settings.morningSchedule = morningSchedule
        }
        if let nightSchedule {
            userDefaults.set(nightSchedule, forKey: Keys.nightSchedule)
            settings.nightSchedule = nightSchedule
        }
    }

    // MARK: - Theme Preferences (Dark/Light + 10 Presets + 6-Section Custom Hex)

    public func setDarkMode(_ isDark: Bool) {
        userDefaults.set(isDark, forKey: Keys.themeDarkMode)
        settings.isDarkMode = isDark
    }

    public func toggleDarkMode() {
        setDarkMode(!settings.isDarkMode)
    }

    public func applyThemePreset(isDark: Bool, presetId: String = "", overridesSerialized: String) {
        let key = isDark ? Keys.themeDarkOverrides : Keys.themeLightOverrides
        userDefaults.set(overridesSerialized, forKey: key)
        if !presetId.isEmpty {
            userDefaults.set(presetId, forKey: Keys.themePresetId)
            settings.themePresetId = presetId
        }
        if isDark {
            settings.darkOverridesRaw = overridesSerialized
        } else {
            settings.lightOverridesRaw = overridesSerialized
        }
    }

    /// Updates a single section override (`key=#RRGGBB;...`), 100% compatible with Android `SectionColorOverrides`.
    public func updateSectionColor(isDark: Bool, sectionKey: String, hexRRGGBB: String?) {
        let raw = isDark ? settings.darkOverridesRaw : settings.lightOverridesRaw
        let updated = Self.mutateSerializedOverrides(raw: raw, sectionKey: sectionKey, hexRRGGBB: hexRRGGBB)
        let key = isDark ? Keys.themeDarkOverrides : Keys.themeLightOverrides
        userDefaults.set(updated, forKey: key)
        if isDark {
            settings.darkOverridesRaw = updated
        } else {
            settings.lightOverridesRaw = updated
        }
    }

    public func resetCurrentModeColors(isDark: Bool) {
        let key = isDark ? Keys.themeDarkOverrides : Keys.themeLightOverrides
        userDefaults.set("", forKey: key)
        if isDark {
            settings.darkOverridesRaw = ""
        } else {
            settings.lightOverridesRaw = ""
        }
    }

    // MARK: - Per-Session Unsent Chat Input Draft Cache (0ms Memory + Disk Persistence)

    public func getSessionDraft(_ sessionId: String) -> String {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return "" }
        if let mem = sessionDrafts[cleanId] {
            return mem
        }
        let disk = userDefaults.string(forKey: Keys.draftPrefix + cleanId) ?? ""
        if !disk.isEmpty {
            sessionDrafts[cleanId] = disk
        }
        return disk
    }

    public func saveSessionDraft(_ sessionId: String, draft: String) {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        if draft.isEmpty {
            clearSessionDraft(cleanId)
            return
        }
        if sessionDrafts[cleanId] == draft {
            return
        }
        sessionDrafts[cleanId] = draft
        userDefaults.set(draft, forKey: Keys.draftPrefix + cleanId)
    }

    public func clearSessionDraft(_ sessionId: String) {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        sessionDrafts.removeValue(forKey: cleanId)
        userDefaults.removeObject(forKey: Keys.draftPrefix + cleanId)
    }

    // MARK: - Per-Session Reading Anchor Position Memory (`index|offset|anchorMessageId`)

    public func saveSessionScrollPosition(sessionId: String, anchorMessageId: String, index: Int, offset: Int) {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, index >= 0 else { return }
        let pos = SavedScrollPosition(anchorMessageId: anchorMessageId, index: index, offset: max(0, offset))
        userDefaults.set(pos.wireSerialized, forKey: Keys.scrollPositionPrefix + cleanId)
    }

    public func getSessionScrollPosition(_ sessionId: String) -> SavedScrollPosition? {
        let cleanId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }
        let raw = userDefaults.string(forKey: Keys.scrollPositionPrefix + cleanId)
        return SavedScrollPosition.parse(raw)
    }

    // MARK: - Pure URL Normalization Helpers (Aligned 1:1 with SettingsStore.kt)

    public static func normalizeRelayURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return Self.defaultRelayURL
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("wss://") {
            return "wss://" + String(trimmed.dropFirst(6))
        }
        if lower.hasPrefix("https://") {
            return "wss://" + String(trimmed.dropFirst(8))
        }
        if lower.hasPrefix("ws://") {
            return "ws://" + String(trimmed.dropFirst(5))
        }
        if lower.hasPrefix("http://") {
            return "ws://" + String(trimmed.dropFirst(7))
        }
        return "wss://" + trimmed
    }

    public static func isIPv4RelayHost(_ raw: String) -> Bool {
        let normalized = normalizeRelayURL(raw)
        var hostPart = normalized
        if hostPart.hasPrefix("wss://") {
            hostPart = String(hostPart.dropFirst(6))
        } else if hostPart.hasPrefix("ws://") {
            hostPart = String(hostPart.dropFirst(5))
        }
        if let slashIdx = hostPart.firstIndex(of: "/") {
            hostPart = String(hostPart[..<slashIdx])
        }
        if let colonIdx = hostPart.firstIndex(of: ":") {
            hostPart = String(hostPart[..<colonIdx])
        }
        hostPart = hostPart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hostPart != "127.0.0.1" else { return false }
        let parts = hostPart.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3, let octet = Int(part), (0...255).contains(octet) else {
                return false
            }
        }
        return true
    }

    // MARK: - Internal Helpers

    private static func loadSettings(from d: UserDefaults) -> AppSettings {
        let rawUrl = (d.string(forKey: Keys.relayURL) ?? d.string(forKey: Keys.relayURLCamel) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let relayUrl = rawUrl.isEmpty ? Self.defaultRelayURL : normalizeRelayURL(rawUrl)
        let trustSelfSigned = d.object(forKey: Keys.trustSelfSigned) as? Bool ?? false
        let modeRaw = d.string(forKey: Keys.connectionMode) ?? d.string(forKey: Keys.connectionModeCamel)
        let connectionMode = ConnectionMode.fromWire(modeRaw)
        let autoNet = d.object(forKey: Keys.autoNetworkSwitch) as? Bool ?? true

        let lanKnownIp = d.string(forKey: Keys.lanKnownIp) ?? ""
        let rawPort = d.integer(forKey: Keys.lanKnownPort)
        let lanKnownPort = (1...65535).contains(rawPort) ? rawPort : ProtocolConstants.defaultLANPort
        let lanManualHost = d.string(forKey: Keys.lanManualHost) ?? ""
        let lanBridgeName = d.string(forKey: Keys.lanBridgeName) ?? ""

        let bioEnabled = (d.object(forKey: Keys.biometricUnlockEnabled) as? Bool)
            ?? (d.object(forKey: Keys.biometricUnlockEnabledCamel) as? Bool)
            ?? true
        let reqPinSend = (d.object(forKey: Keys.requirePinForSend) as? Bool)
            ?? (d.object(forKey: Keys.requirePinForSendCamel) as? Bool)
            ?? false
        let notifsEnabled = (d.object(forKey: Keys.notificationsEnabled) as? Bool)
            ?? (d.object(forKey: Keys.notificationsEnabledCamel) as? Bool)
            ?? true
        let taskDoneEnabled = (d.object(forKey: Keys.taskDoneNotifyEnabled) as? Bool)
            ?? (d.object(forKey: Keys.taskDoneNotifyEnabledCamel) as? Bool)
            ?? true
        let dndEnabled = (d.object(forKey: Keys.dndEnabled) as? Bool)
            ?? (d.object(forKey: Keys.dndEnabledCamel) as? Bool)
            ?? false
        let dndStart = d.string(forKey: Keys.dndStart)
            ?? d.string(forKey: Keys.dndStartCamel)
            ?? AppSettings.defaultDndStart
        let dndEnd = d.string(forKey: Keys.dndEnd)
            ?? d.string(forKey: Keys.dndEndCamel)
            ?? AppSettings.defaultDndEnd
        let morningSchedule = d.string(forKey: Keys.morningSchedule) ?? "07:30"
        let nightSchedule = d.string(forKey: Keys.nightSchedule) ?? "23:00"

        let pinnedArr = d.stringArray(forKey: Keys.pinnedSessions) ?? []
        let projectsRoot = d.string(forKey: Keys.projectsRootDir) ?? ""

        let isDark = d.object(forKey: Keys.themeDarkMode) as? Bool ?? true
        let presetId = d.string(forKey: Keys.themePresetId) ?? "aurora_breeze_dark"
        let darkOv = d.string(forKey: Keys.themeDarkOverrides) ?? ""
        let lightOv = d.string(forKey: Keys.themeLightOverrides) ?? ""

        return AppSettings(
            relayUrl: relayUrl,
            trustSelfSigned: trustSelfSigned,
            connectionMode: connectionMode,
            autoNetworkSwitch: autoNet,
            lanKnownIp: lanKnownIp,
            lanKnownPort: lanKnownPort,
            lanManualHost: lanManualHost,
            lanBridgeName: lanBridgeName,
            biometricUnlockEnabled: bioEnabled,
            requirePinForSend: reqPinSend,
            notificationsEnabled: notifsEnabled,
            taskDoneNotifyEnabled: taskDoneEnabled,
            dndEnabled: dndEnabled,
            dndStart: dndStart,
            dndEnd: dndEnd,
            morningSchedule: morningSchedule,
            nightSchedule: nightSchedule,
            pinnedSessionIds: Set(pinnedArr.filter { !$0.isEmpty }),
            projectsRootDir: projectsRoot,
            isDarkMode: isDark,
            themePresetId: presetId,
            darkOverridesRaw: darkOv,
            lightOverridesRaw: lightOv
        )
    }

    private static func loadDrafts(from d: UserDefaults) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in d.dictionaryRepresentation() {
            guard key.hasPrefix(Keys.draftPrefix),
                  let text = value as? String,
                  !text.isEmpty else {
                continue
            }
            let sessionId = String(key.dropFirst(Keys.draftPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !sessionId.isEmpty {
                result[sessionId] = text
            }
        }
        return result
    }

    private static func mutateSerializedOverrides(
        raw: String,
        sectionKey: String,
        hexRRGGBB: String?
    ) -> String {
        let orderedKeys = ["canvas", "surface", "chromeBar", "primary", "accent", "userBubble"]
        var map: [String: String] = [:]
        for token in raw.split(separator: ";") {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let k = String(pair[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let v = String(pair[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                map[k] = v
            }
        }
        let cleanKey = sectionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = hexRRGGBB?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty {
            let normalizedHex = hex.hasPrefix("#") ? hex.uppercased() : "#\(hex.uppercased())"
            map[cleanKey] = normalizedHex
        } else {
            map.removeValue(forKey: cleanKey)
        }
        var parts: [String] = []
        for k in orderedKeys {
            if let v = map[k] {
                parts.append("\(k)=\(v)")
            }
        }
        for (k, v) in map.sorted(by: { $0.key < $1.key }) where !orderedKeys.contains(k) {
            parts.append("\(k)=\(v)")
        }
        return parts.joined(separator: ";")
    }
}
