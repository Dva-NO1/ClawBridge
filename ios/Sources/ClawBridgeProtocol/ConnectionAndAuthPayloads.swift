import Foundation

// MARK: - 3.1 Connection, Authentication, Pairing & Presence Payloads (#1–#15 + Generic)

/// `#1 hello` (Phone -> Relay, WAN).
public struct HelloPayload: Codable, Sendable, Equatable {
    public let role: String
    public let deviceId: String
    public let deviceToken: String
    public let deviceName: String
    public let appVersion: String

    public enum CodingKeys: String, CodingKey {
        case role = "role"
        case deviceId = "deviceId"
        case deviceToken = "deviceToken"
        case deviceName = "deviceName"
        case appVersion = "appVersion"
    }

    public init(
        role: String = "phone",
        deviceId: String,
        deviceToken: String = "",
        deviceName: String,
        appVersion: String = "2.3.5"
    ) {
        self.role = role
        self.deviceId = deviceId
        self.deviceToken = deviceToken
        self.deviceName = deviceName
        self.appVersion = appVersion
    }
}

/// `#2 hello.ack` (Relay -> Phone, WAN).
public struct HelloAckPayload: Codable, Sendable, Equatable {
    public let role: String
    public let deviceId: String
    public let paired: Bool
    public let pairId: String?
    public let peerDeviceId: String?
    public let peerOnline: Bool

    public enum CodingKeys: String, CodingKey {
        case role = "role"
        case deviceId = "deviceId"
        case paired = "paired"
        case pairId = "pairId"
        case peerDeviceId = "peerDeviceId"
        case peerOnline = "peerOnline"
    }

    public init(
        role: String = "phone",
        deviceId: String,
        paired: Bool,
        pairId: String? = nil,
        peerDeviceId: String? = nil,
        peerOnline: Bool = false
    ) {
        self.role = role
        self.deviceId = deviceId
        self.paired = paired
        self.pairId = pairId
        self.peerDeviceId = peerDeviceId
        self.peerOnline = peerOnline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try c.decodeIfPresent(String.self, forKey: .role) ?? "phone"
        self.deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        self.paired = try c.decodeIfPresent(Bool.self, forKey: .paired) ?? false
        self.pairId = try c.decodeIfPresent(String.self, forKey: .pairId)
        self.peerDeviceId = try c.decodeIfPresent(String.self, forKey: .peerDeviceId)
        self.peerOnline = try c.decodeIfPresent(Bool.self, forKey: .peerOnline) ?? false
    }

    /// Alignment Spec v1.1 Section 3.4 #4: WAN only sends `client.mode {"mode":"wan"}` when `paired && peerOnline`
    /// so Relay does not reply with `desktop_offline` while the bridge is offline.
    public var shouldSendClientMode: Bool {
        paired && peerOnline
    }
}

/// `#3 hello.error` (Relay -> Phone, WAN).
public struct HelloErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public enum CodingKeys: String, CodingKey {
        case code = "code"
        case message = "message"
    }

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? "握手鉴权失败"
    }

    public var typedCode: HelloErrorCode {
        HelloErrorCode(rawWireValue: code)
    }

    public var isInvalidToken: Bool {
        code == "invalid_token"
    }
}

/// `#4 auth` (Phone -> Bridge, LAN).
public struct AuthPayload: Codable, Sendable, Equatable {
    public let deviceId: String
    public let lanToken: String
    public let deviceName: String
    public let mode: String

    public enum CodingKeys: String, CodingKey {
        case deviceId = "deviceId"
        case lanToken = "lanToken"
        case deviceName = "deviceName"
        case mode = "mode"
    }

    public init(
        deviceId: String,
        lanToken: String,
        deviceName: String,
        mode: String = ConnectionMode.lan.wireValue
    ) {
        self.deviceId = deviceId
        self.lanToken = lanToken
        self.deviceName = deviceName
        self.mode = mode
    }
}

/// `#5 auth.ack` (Bridge -> Phone, LAN; includes optional `paired` & `peerOnline` per `lan-server.mjs:731`).
public struct AuthAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let bridgeDeviceId: String
    public let bridgeDeviceName: String
    public let paired: Bool?
    public let peerOnline: Bool?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case bridgeDeviceId = "bridgeDeviceId"
        case bridgeDeviceName = "bridgeDeviceName"
        case paired = "paired"
        case peerOnline = "peerOnline"
    }

    public init(
        ok: Bool,
        bridgeDeviceId: String,
        bridgeDeviceName: String,
        paired: Bool? = nil,
        peerOnline: Bool? = nil
    ) {
        self.ok = ok
        self.bridgeDeviceId = bridgeDeviceId
        self.bridgeDeviceName = bridgeDeviceName
        self.paired = paired
        self.peerOnline = peerOnline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.bridgeDeviceId = try c.decodeIfPresent(String.self, forKey: .bridgeDeviceId) ?? ""
        self.bridgeDeviceName = try c.decodeIfPresent(String.self, forKey: .bridgeDeviceName) ?? "ClawBridge-PC"
        self.paired = try c.decodeIfPresent(Bool.self, forKey: .paired)
        self.peerOnline = try c.decodeIfPresent(Bool.self, forKey: .peerOnline)
    }
}

/// `#6 auth.error` (Bridge -> Phone, LAN).
public struct AuthErrorPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let code: String
    public let message: String
    public let retryAfterSec: Int?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case code = "code"
        case message = "message"
        case retryAfterSec = "retryAfterSec"
    }

    public init(ok: Bool = false, code: String, message: String, retryAfterSec: Int? = nil) {
        self.ok = ok
        self.code = code
        self.message = message
        self.retryAfterSec = retryAfterSec
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? "内网鉴权失败"
        self.retryAfterSec = try c.decodeIfPresent(Int.self, forKey: .retryAfterSec)
    }

    public var typedCode: AuthErrorCode {
        AuthErrorCode(rawWireValue: code)
    }

    public var isInvalidLanToken: Bool {
        code == "invalid_lan_token"
    }

    public var isRateLimited: Bool {
        code == "rate_limited"
    }
}

/// `#7 pair.request` (Phone -> Relay/Bridge, WAN/LAN).
/// WAN omits `deviceId` (already sent in `hello`), whereas LAN includes `deviceId` on first-frame pairing.
public struct PairRequestPayload: Codable, Sendable, Equatable {
    public let code: String
    public let deviceId: String?
    public let deviceName: String

    public enum CodingKeys: String, CodingKey {
        case code = "code"
        case deviceId = "deviceId"
        case deviceName = "deviceName"
    }

    public init(code: String, deviceId: String? = nil, deviceName: String) {
        self.code = code
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    public static func wan(code: String, deviceName: String) -> PairRequestPayload {
        PairRequestPayload(code: code, deviceId: nil, deviceName: deviceName)
    }

    public static func lan(code: String, deviceId: String, deviceName: String) -> PairRequestPayload {
        PairRequestPayload(code: code, deviceId: deviceId, deviceName: deviceName)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        if let deviceId, !deviceId.isEmpty {
            try c.encode(deviceId, forKey: .deviceId)
        }
        try c.encode(deviceName, forKey: .deviceName)
    }
}

/// `#8 pair.result` (Relay/Bridge -> Phone, WAN/LAN).
public struct PairResultPayload: Codable, Sendable, Equatable {
    public let success: Bool
    public let pairId: String?
    public let bridgeDeviceId: String?
    public let bridgeDeviceName: String?
    public let deviceToken: String?
    public let lanToken: String?
    public let bridgeOnline: Bool?
    public let code: String?
    public let message: String?

    public enum CodingKeys: String, CodingKey {
        case success = "success"
        case pairId = "pairId"
        case bridgeDeviceId = "bridgeDeviceId"
        case bridgeDeviceName = "bridgeDeviceName"
        case deviceToken = "deviceToken"
        case lanToken = "lanToken"
        case bridgeOnline = "bridgeOnline"
        case code = "code"
        case message = "message"
    }

    public init(
        success: Bool,
        pairId: String? = nil,
        bridgeDeviceId: String? = nil,
        bridgeDeviceName: String? = nil,
        deviceToken: String? = nil,
        lanToken: String? = nil,
        bridgeOnline: Bool? = nil,
        code: String? = nil,
        message: String? = nil
    ) {
        self.success = success
        self.pairId = pairId
        self.bridgeDeviceId = bridgeDeviceId
        self.bridgeDeviceName = bridgeDeviceName
        self.deviceToken = deviceToken
        self.lanToken = lanToken
        self.bridgeOnline = bridgeOnline
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? false
        self.pairId = try c.decodeIfPresent(String.self, forKey: .pairId)
        self.bridgeDeviceId = try c.decodeIfPresent(String.self, forKey: .bridgeDeviceId)
        self.bridgeDeviceName = try c.decodeIfPresent(String.self, forKey: .bridgeDeviceName)
        self.deviceToken = try c.decodeIfPresent(String.self, forKey: .deviceToken)
        self.lanToken = try c.decodeIfPresent(String.self, forKey: .lanToken)
        self.bridgeOnline = try c.decodeIfPresent(Bool.self, forKey: .bridgeOnline)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

/// `#10 pair.unpaired` (Relay/Bridge -> Phone, WAN/LAN).
public struct PairUnpairedPayload: Codable, Sendable, Equatable {
    public let ok: Bool?
    public let reason: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case reason = "reason"
    }

    public init(ok: Bool? = nil, reason: String? = nil) {
        self.ok = ok
        self.reason = reason
    }
}

/// `#11 presence` (Relay -> Phone, WAN).
public struct PresencePayload: Codable, Sendable, Equatable {
    public let peer: String
    public let peerDeviceId: String
    public let online: Bool
    public let ts: Int64

    public enum CodingKeys: String, CodingKey {
        case peer = "peer"
        case peerDeviceId = "peerDeviceId"
        case online = "online"
        case ts = "ts"
    }

    public init(peer: String = "bridge", peerDeviceId: String, online: Bool, ts: Int64) {
        self.peer = peer
        self.peerDeviceId = peerDeviceId
        self.online = online
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peer = try c.decodeIfPresent(String.self, forKey: .peer) ?? "bridge"
        self.peerDeviceId = try c.decodeIfPresent(String.self, forKey: .peerDeviceId) ?? ""
        self.online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        self.ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }

    public var shouldSendClientMode: Bool {
        online
    }
}

/// `#12 desktop_offline` (Relay -> Phone, WAN).
public struct DesktopOfflinePayload: Codable, Sendable, Equatable {
    public let reason: String
    public let requestType: String
    public let message: String

    public enum CodingKeys: String, CodingKey {
        case reason = "reason"
        case requestType = "requestType"
        case message = "message"
    }

    public init(
        reason: String = "bridge_offline",
        requestType: String,
        message: String = "桌面桥当前不在线"
    ) {
        self.reason = reason
        self.requestType = requestType
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? "bridge_offline"
        self.requestType = try c.decodeIfPresent(String.self, forKey: .requestType) ?? ""
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? "桌面桥当前不在线"
    }
}

/// `#13 client.mode` (Phone -> Bridge, WAN/LAN).
public struct ClientModePayload: Codable, Sendable, Equatable {
    public let mode: ConnectionMode

    public enum CodingKeys: String, CodingKey {
        case mode = "mode"
    }

    public init(mode: ConnectionMode) {
        self.mode = mode
    }
}

/// `#15 pong` (Relay/Bridge -> Phone, WAN/LAN).
public struct PongPayload: Codable, Sendable, Equatable {
    public let clientTs: Int64
    public let serverTs: Int64?
    public let peerOnline: Bool?

    public enum CodingKeys: String, CodingKey {
        case clientTs = "clientTs"
        case serverTs = "serverTs"
        case peerOnline = "peerOnline"
    }

    public init(clientTs: Int64, serverTs: Int64? = nil, peerOnline: Bool? = nil) {
        self.clientTs = clientTs
        self.serverTs = serverTs
        self.peerOnline = peerOnline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clientTs = try c.decodeIfPresent(Int64.self, forKey: .clientTs) ?? 0
        self.serverTs = try c.decodeIfPresent(Int64.self, forKey: .serverTs)
        self.peerOnline = try c.decodeIfPresent(Bool.self, forKey: .peerOnline)
    }

    /// Computes RTT latency matching Android `(nowMs - clientTs).coerceAtLeast(1L)`.
    public func computeLatencyMs(nowMs: Int64) -> Int64 {
        max(1, nowMs - clientTs)
    }
}

/// Generic `ack` frame (`bridge/src/transport-router.mjs` & `bridge/src/index.mjs`).
public struct GenericAckPayload: Codable, Sendable, Equatable {
    public let ok: Bool
    public let mode: String?
    public let closed: Bool?
    public let receivedType: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case mode = "mode"
        case closed = "closed"
        case receivedType = "receivedType"
    }

    public init(ok: Bool = true, mode: String? = nil, closed: Bool? = nil, receivedType: String? = nil) {
        self.ok = ok
        self.mode = mode
        self.closed = closed
        self.receivedType = receivedType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        self.mode = try c.decodeIfPresent(String.self, forKey: .mode)
        self.closed = try c.decodeIfPresent(Bool.self, forKey: .closed)
        self.receivedType = try c.decodeIfPresent(String.self, forKey: .receivedType)
    }
}

/// Explicit `protocol.error` frame (`version_mismatch`, `binary_not_supported`, `invalid_json`, etc.).
public struct ProtocolErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let expectedVersion: Int?
    public let receivedVersion: JSONValue?

    public enum CodingKeys: String, CodingKey {
        case code = "code"
        case message = "message"
        case expectedVersion = "expectedVersion"
        case receivedVersion = "receivedVersion"
    }

    public init(
        code: String,
        message: String,
        expectedVersion: Int? = nil,
        receivedVersion: JSONValue? = nil
    ) {
        self.code = code
        self.message = message
        self.expectedVersion = expectedVersion
        self.receivedVersion = receivedVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try c.decodeIfPresent(String.self, forKey: .code) ?? "protocol_error"
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? "协议错误"
        self.expectedVersion = try c.decodeIfPresent(Int.self, forKey: .expectedVersion)
        if c.contains(.receivedVersion) {
            self.receivedVersion = try c.decode(JSONValue.self, forKey: .receivedVersion)
        } else {
            self.receivedVersion = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(expectedVersion, forKey: .expectedVersion)
        if let receivedVersion {
            try c.encode(receivedVersion, forKey: .receivedVersion)
        }
    }
}

// MARK: - LAN HTTP `/healthz` Probe & UDP `18792` Broadcast Discovery Models

/// Response payload from `GET http://<ip>:<port>/healthz` (`lan-server.mjs:384-390`).
public struct LANHealthzResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let lanEnabled: Bool
    public let deviceName: String?
    public let lanPort: Int?
    public let service: String?

    public enum CodingKeys: String, CodingKey {
        case ok = "ok"
        case lanEnabled = "lanEnabled"
        case deviceName = "deviceName"
        case lanPort = "lanPort"
        case service = "service"
    }

    public init(
        ok: Bool,
        lanEnabled: Bool,
        deviceName: String? = nil,
        lanPort: Int? = nil,
        service: String? = nil
    ) {
        self.ok = ok
        self.lanEnabled = lanEnabled
        self.deviceName = deviceName
        self.lanPort = lanPort
        self.service = service
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.lanEnabled = try c.decodeIfPresent(Bool.self, forKey: .lanEnabled) ?? false
        self.deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
        self.lanPort = try c.decodeIfPresent(Int.self, forKey: .lanPort)
        self.service = try c.decodeIfPresent(String.self, forKey: .service)
    }

    public var isReadyForDirectConnect: Bool {
        ok && lanEnabled
    }
}

/// Unicast UDP response to `CLAWBRIDGE_DISCOVER v1` on port `18792` (`lan-server.mjs:451-456`).
public struct LANDiscoveryReply: Codable, Sendable, Equatable {
    public let deviceId: String
    public let deviceName: String
    public let lanPort: Int
    public let lanEnabled: Bool

    public enum CodingKeys: String, CodingKey {
        case deviceId = "deviceId"
        case deviceName = "deviceName"
        case lanPort = "lanPort"
        case lanEnabled = "lanEnabled"
    }

    public init(
        deviceId: String,
        deviceName: String,
        lanPort: Int = ProtocolConstants.defaultLANPort,
        lanEnabled: Bool
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.lanPort = lanPort
        self.lanEnabled = lanEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        self.deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? "ClawBridge-PC"
        self.lanPort = try c.decodeIfPresent(Int.self, forKey: .lanPort) ?? ProtocolConstants.defaultLANPort
        self.lanEnabled = try c.decodeIfPresent(Bool.self, forKey: .lanEnabled) ?? false
    }
}
