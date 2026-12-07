import Foundation

/// Global protocol v1 constants shared across ClawBridge iOS modules.
/// Aligned 1:1 with Android `v2.3.5`, Desktop Bridge `v2.3.5`, and Relay `v1`.
public enum ProtocolConstants {
    /// Fixed protocol envelope version (`"v": 1`).
    public static let version: Int = 1

    /// Maximum WebSocket UTF-8 JSON text frame size (`16 MB`).
    public static let maxFrameBytes: Int = 16 * 1024 * 1024

    /// Raw byte slice size before Base64 encoding for chunked file/artifact transfers (`256 KB`).
    public static let chunkRawBytes: Int = 256 * 1024

    /// Maximum total file size for mobile upload and artifact download (`64 MB`).
    public static let maxUploadBytes: Int = 64 * 1024 * 1024

    /// WAN Relay application-level ping interval (`25s`).
    public static let wanPingIntervalMs: Int64 = 25_000

    /// LAN Direct application-level ping interval (`15s`).
    public static let lanPingIntervalMs: Int64 = 15_000

    /// Handshake authentication timeout after WebSocket open (`10s`).
    public static let authHandshakeTimeoutMs: Int64 = 10_000

    /// Quota snapshot staleness threshold (`15 minutes`).
    public static let quotaStaleThresholdMs: Int64 = 15 * 60 * 1000

    /// Optimistic local user chat bubble protection window (`45s`).
    public static let optimisticBubbleGuardMs: Int64 = 45_000

    /// Pending model switch snapshot anti-rollback guard window (`6s`).
    public static let pendingModelSwitchGuardMs: Int64 = 6_000

    /// Per-session `task.done` notification deduplication cooldown (`15s`).
    public static let taskDoneCooldownMs: Int64 = 15_000

    /// Bounded persistence ring capacity for `seen_notify_ids` and `resolved_approval_ids`.
    public static let idempotencyRingCapacity: Int = 500

    /// Relay server FIFO offline notification queue cap (`200`).
    public static let wanOfflineQueueCap: Int = 200

    /// LAN Direct server FIFO offline notification queue cap (`60`).
    public static let lanOfflineQueueCap: Int = 60

    /// Default WAN WSS Relay URL (matches Android `SettingsStore.DEFAULT_RELAY_URL`; freely editable in UI).
    public static let defaultRelayURL: String = "wss://relay.example.com"

    /// Input placeholder hint for custom relay configuration.
    public static let relayURLPlaceholder: String = "wss://relay.example.com"

    /// Default LAN Direct WebSocket port (`18791`).
    public static let defaultLANPort: Int = 18791

    /// Default LAN Direct UDP broadcast discovery port (`18792`).
    public static let defaultDiscoveryUDPPort: Int = 18792

    /// Exact UTF-8 UDP broadcast discovery probe payload.
    public static let lanDiscoverMagic: String = "CLAWBRIDGE_DISCOVER v1"

    /// Default Do-Not-Disturb start time (`23:30`, matches Android `SettingsStore.kt`).
    public static let defaultDndStart: String = "23:30"

    /// Default Do-Not-Disturb end time (`07:00`, matches Android `SettingsStore.kt`).
    public static let defaultDndEnd: String = "07:00"

    /// App Group identifier shared by main app, ShareExtension, NotificationServiceExtension, and AppIntents.
    public static let appGroupIdentifier: String = "group.com.clawbridge.mobile"
}
