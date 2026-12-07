import Foundation
import ClawBridgeProtocol

// MARK: - Socket & Physical Network Primitives

public enum SocketStatus: String, Sendable, Equatable, Codable {
    case disconnected = "DISCONNECTED"
    case connecting = "CONNECTING"
    case connected = "CONNECTED"
    case error = "ERROR"
}

public enum NetworkBearerKind: String, Sendable, Equatable, Codable {
    case wifi = "WIFI"
    case ethernet = "ETHERNET"
    case cellular = "CELLULAR"
    case none = "NONE"
    case other = "OTHER"

    public var shortLabel: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .ethernet: return "有线网络"
        case .cellular: return "5G/4G"
        case .none: return "无网络"
        case .other: return "在线网络"
        }
    }

    public var isLocalLanCapable: Bool {
        self == .wifi || self == .ethernet
    }
}

public struct PhysicalNetworkSnapshot: Sendable, Equatable, Codable {
    public let kind: NetworkBearerKind
    public let networkKey: String
    public let displayLabel: String
    public let bsdInterfaceName: String?
    public let isVPNActive: Bool

    public init(
        kind: NetworkBearerKind,
        networkKey: String,
        displayLabel: String,
        bsdInterfaceName: String? = nil,
        isVPNActive: Bool = false
    ) {
        self.kind = kind
        self.networkKey = networkKey
        self.displayLabel = displayLabel
        self.bsdInterfaceName = bsdInterfaceName
        self.isVPNActive = isVPNActive
    }
}

public struct DiscoveredBridgeEndpoint: Sendable, Equatable, Codable {
    public let host: String
    public let port: Int
    public let deviceId: String
    public let deviceName: String

    public init(
        host: String,
        port: Int,
        deviceId: String = "",
        deviceName: String = ""
    ) {
        self.host = host
        self.port = port
        self.deviceId = deviceId
        self.deviceName = deviceName
    }
}

public struct LANPairingSnapshot: Sendable, Equatable, Codable {
    public static let defaultLANPort: Int = ProtocolConstants.defaultLANPort

    public let hasLanToken: Bool
    public let bridgeDeviceId: String
    public let bridgeDeviceName: String
    public let knownIp: String
    public let knownPort: Int
    public let manualHostOverride: String

    public var isPaired: Bool { hasLanToken }

    public init(
        hasLanToken: Bool = false,
        bridgeDeviceId: String = "",
        bridgeDeviceName: String = "",
        knownIp: String = "",
        knownPort: Int = ProtocolConstants.defaultLANPort,
        manualHostOverride: String = ""
    ) {
        self.hasLanToken = hasLanToken
        self.bridgeDeviceId = bridgeDeviceId
        self.bridgeDeviceName = bridgeDeviceName
        self.knownIp = knownIp
        self.knownPort = knownPort
        self.manualHostOverride = manualHostOverride
    }
}

// MARK: - 1:1 ConnectionUiState (Aligned with Android ConnectionTransport.kt)

public struct ConnectionUiState: Sendable, Equatable {
    public var connectionMode: ConnectionMode
    public var socketStatus: SocketStatus
    public var relayUrl: String
    public var paired: Bool
    public var desktopOnline: Bool
    public var latencyMs: Int64?
    public var networkTypeLabel: String
    public var physicalNetworkKind: NetworkBearerKind
    public var autoNetworkSwitch: Bool
    public var autoSwitchPausedOnCurrentNet: Bool
    public var protocolError: String?
    public var lastError: String?
    public var pairingBusy: Bool
    public var pairingError: String?
    public var pairingSuccessHint: Bool
    // LAN Direct presentation fields
    public var lanConnectedHost: String
    public var lanKnownIp: String
    public var lanManualHost: String
    public var lanDiscoveredDeviceName: String
    public var lanPairedDeviceName: String
    public var lanDiscoveryFailed: Bool
    public var lanServerOffSuspected: Bool
    public var modeSwitchingHint: String?

    public init(
        connectionMode: ConnectionMode = .wan,
        socketStatus: SocketStatus = .disconnected,
        relayUrl: String = ProtocolConstants.defaultRelayURL,
        paired: Bool = false,
        desktopOnline: Bool = false,
        latencyMs: Int64? = nil,
        networkTypeLabel: String = "检测中",
        physicalNetworkKind: NetworkBearerKind = .other,
        autoNetworkSwitch: Bool = true,
        autoSwitchPausedOnCurrentNet: Bool = false,
        protocolError: String? = nil,
        lastError: String? = nil,
        pairingBusy: Bool = false,
        pairingError: String? = nil,
        pairingSuccessHint: Bool = false,
        lanConnectedHost: String = "",
        lanKnownIp: String = "",
        lanManualHost: String = "",
        lanDiscoveredDeviceName: String = "",
        lanPairedDeviceName: String = "",
        lanDiscoveryFailed: Bool = false,
        lanServerOffSuspected: Bool = false,
        modeSwitchingHint: String? = nil
    ) {
        self.connectionMode = connectionMode
        self.socketStatus = socketStatus
        self.relayUrl = relayUrl
        self.paired = paired
        self.desktopOnline = desktopOnline
        self.latencyMs = latencyMs
        self.networkTypeLabel = networkTypeLabel
        self.physicalNetworkKind = physicalNetworkKind
        self.autoNetworkSwitch = autoNetworkSwitch
        self.autoSwitchPausedOnCurrentNet = autoSwitchPausedOnCurrentNet
        self.protocolError = protocolError
        self.lastError = lastError
        self.pairingBusy = pairingBusy
        self.pairingError = pairingError
        self.pairingSuccessHint = pairingSuccessHint
        self.lanConnectedHost = lanConnectedHost
        self.lanKnownIp = lanKnownIp
        self.lanManualHost = lanManualHost
        self.lanDiscoveredDeviceName = lanDiscoveredDeviceName
        self.lanPairedDeviceName = lanPairedDeviceName
        self.lanDiscoveryFailed = lanDiscoveryFailed
        self.lanServerOffSuspected = lanServerOffSuspected
        self.modeSwitchingHint = modeSwitchingHint
    }
}

// MARK: - Inbound Business Frame

public struct InboundProtocolFrame: Sendable, Equatable {
    public let v: Int
    public let type: String
    public let reqId: String
    public let ts: Int64
    public let rawText: String
    public let payloadData: Data

    public init(
        v: Int = ProtocolConstants.version,
        type: String,
        reqId: String,
        ts: Int64,
        rawText: String,
        payloadData: Data? = nil
    ) {
        self.v = v
        self.type = type
        self.reqId = reqId
        self.ts = ts
        self.rawText = rawText
        if let explicitPayload = payloadData {
            self.payloadData = explicitPayload
        } else {
            self.payloadData = Self.extractPayloadData(from: rawText)
        }
    }

    private static func extractPayloadData(from rawText: String) -> Data {
        guard let rawData = rawText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
              let payloadObj = root["payload"],
              JSONSerialization.isValidJSONObject(payloadObj),
              let encoded = try? JSONSerialization.data(withJSONObject: payloadObj) else {
            return Data("{}".utf8)
        }
        return encoded
    }
}

// MARK: - Auto-Network, Idempotency, Lifecycle & Recovery Types

public enum AutoNetworkDecision: Sendable, Equatable {
    case keepCurrent
    case switchToLanAutoProbe(hint: String)
    case switchToWan(hint: String)
}

public enum IOSAppLifecyclePhase: String, Sendable, Equatable {
    case active
    case inactive
    case background
}

public enum IOSConnectionLifecycleState: Sendable, Equatable {
    case foregroundActive
    case foregroundInactive
    case backgroundDraining
    case backgroundSuspended(sinceMs: Int64)
    case backgroundTaskAwake(trigger: ConnectionRecoveryTrigger)
    case foregroundProbingOrRecovering
}

public enum ZombieProbeOutcome: Sendable, Equatable {
    case noActiveProbe
    case healthyPongReceivedWithinWindow
    case withinGraceWindow(elapsedMs: Int64)
    case zombieDetectedAndReconnected(elapsedMs: Int64)
}

public enum OutboundIdempotencyPolicy: Sendable, Equatable {
    /// Safe read-only state queries (`quota.get`, `session.list.get`, `approval.list.get`, `ping`, etc.).
    case readOnlyQuery
    /// Side-effecting mutations that MUST NOT be auto-replayed across reconnects or force-quits.
    case nonReplayableMutation(semanticKey: String?)

    /// Automatically classifies known protocol message types so mutations are protected even when callers omit an explicit policy.
    public static func inferred(forType type: String, payloadJSON: String) -> OutboundIdempotencyPolicy {
        switch type {
        case ProtocolMessageType.approvalRespond.rawValue:
            let approvalId = Self.extractStringField("approvalId", from: payloadJSON)
            let key = approvalId.map { "approval:\($0)" }
            return .nonReplayableMutation(semanticKey: key)
        case ProtocolMessageType.chatSend.rawValue,
             ProtocolMessageType.quickCommand.rawValue,
             ProtocolMessageType.projectCreate.rawValue,
             ProtocolMessageType.sessionModelSet.rawValue,
             ProtocolMessageType.projectsConfigSet.rawValue:
            return .nonReplayableMutation(semanticKey: nil)
        case ProtocolMessageType.uploadChunk.rawValue:
            let uploadId = Self.extractStringField("uploadId", from: payloadJSON)
            let chunkIndex = Self.extractIntField("chunkIndex", from: payloadJSON)
            if let uploadId, let chunkIndex {
                return .nonReplayableMutation(semanticKey: "upload_chunk:\(uploadId):\(chunkIndex)")
            }
            return .nonReplayableMutation(semanticKey: nil)
        case ProtocolMessageType.uploadComplete.rawValue:
            let uploadId = Self.extractStringField("uploadId", from: payloadJSON)
            return .nonReplayableMutation(semanticKey: uploadId.map { "upload_complete:\($0)" })
        default:
            return .readOnlyQuery
        }
    }

    private static func extractStringField(_ key: String, from rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let val = dict[key] as? String else {
            return nil
        }
        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func extractIntField(_ key: String, from rawJSON: String) -> Int? {
        guard let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let i = dict[key] as? Int { return i }
        if let n = dict[key] as? NSNumber { return n.intValue }
        return nil
    }
}

public enum OutboundMutationState: String, Sendable, Equatable, Codable {
    case inFlight
    case acked
    case failedDesktopOffline
    case failedError
    case uncertainAfterCrash
    case expiredOrTimedOut
}

public struct OutboundLedgerEntry: Sendable, Equatable, Codable {
    public let reqId: String
    public let type: String
    public let semanticKey: String?
    public var state: OutboundMutationState
    public let createdAtMs: Int64
    public var updatedAtMs: Int64

    public init(
        reqId: String,
        type: String,
        semanticKey: String?,
        state: OutboundMutationState,
        createdAtMs: Int64,
        updatedAtMs: Int64
    ) {
        self.reqId = reqId
        self.type = type
        self.semanticKey = semanticKey
        self.state = state
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }
}

public enum SendEnvelopeOutcome: Sendable, Equatable {
    case sent(reqId: String)
    case deduplicatedDrop(reqId: String, reason: String)
    case rejectedSocketNotConnected

    public var isSent: Bool {
        if case .sent = self { return true }
        return false
    }
}

public enum ConnectionRecoveryTrigger: String, Sendable, Equatable, Codable {
    case initialConnect
    case coldLaunchAfterKill
    case foregroundResume
    case networkDropRecovered
    case modeHandover
    case backgroundRefresh
}

public struct ConnectionRecoveryEvent: Sendable, Equatable {
    public let trigger: ConnectionRecoveryTrigger
    public let mode: ConnectionMode
    public let lastOpenSessionId: String?
    public let lastOpenSessionSource: String?

    public init(
        trigger: ConnectionRecoveryTrigger,
        mode: ConnectionMode,
        lastOpenSessionId: String? = nil,
        lastOpenSessionSource: String? = nil
    ) {
        self.trigger = trigger
        self.mode = mode
        self.lastOpenSessionId = lastOpenSessionId
        self.lastOpenSessionSource = lastOpenSessionSource
    }
}

public extension ConnectionMode {
    var displayTitle: String {
        switch self {
        case .lan: return "内网直连"
        case .wan: return "外网中继"
        }
    }
}
