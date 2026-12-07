import Foundation

/// Empty JSON object payload (`{}`) used for parameterless requests
/// (`pair.unpair`, `ping`, `session.list.get`, `session.close`, `projects.config.get`, `approval.list.get`).
public struct EmptyPayload: Codable, Sendable, Equatable, Hashable {
    public init() {}

    public init(from decoder: Decoder) throws {
        _ = try? decoder.container(keyedBy: EmptyCodingKeys.self)
    }

    public func encode(to encoder: Encoder) throws {
        _ = encoder.container(keyedBy: EmptyCodingKeys.self)
    }

    private enum EmptyCodingKeys: CodingKey {}
}

/// Arbitrary lossless JSON value representation for untyped diagnostic fields (e.g. `receivedVersion`).
public enum JSONValue: Codable, Sendable, Equatable, Hashable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let dblVal = try? container.decode(Double.self) {
            self = .double(dblVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else if let objVal = try? container.decode([String: JSONValue].self) {
            self = .object(objVal)
        } else if let arrVal = try? container.decode([JSONValue].self) {
            self = .array(arrVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s):
            try container.encode(s)
        case .int(let i):
            try container.encode(i)
        case .double(let d):
            try container.encode(d)
        case .bool(let b):
            try container.encode(b)
        case .object(let o):
            try container.encode(o)
        case .array(let a):
            try container.encode(a)
        case .null:
            try container.encodeNil()
        }
    }
}

/// Unified Protocol v1 UTF-8 JSON message envelope (`docs/IOS_PROTOCOL_AND_FEATURE_ALIGNMENT.md` Section 2.1).
///
/// ```json
/// {
///   "v": 1,
///   "type": "string",
///   "reqId": "uuid-v4-string",
///   "ts": 1796375600000,
///   "payload": {}
/// }
/// ```
public struct RelayEnvelope<Payload: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public let v: Int
    public let type: String
    public let reqId: String
    public let ts: Int64
    public let payload: Payload

    public enum CodingKeys: String, CodingKey {
        case v = "v"
        case type = "type"
        case reqId = "reqId"
        case ts = "ts"
        case payload = "payload"
    }

    public init(
        v: Int = ProtocolConstants.version,
        type: String,
        reqId: String = UUID().uuidString.lowercased(),
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        payload: Payload
    ) {
        self.v = v
        self.type = type
        self.reqId = reqId
        self.ts = ts
        self.payload = payload
    }

    public init(
        v: Int = ProtocolConstants.version,
        type: ProtocolMessageType,
        reqId: String = UUID().uuidString.lowercased(),
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        payload: Payload
    ) {
        self.init(v: v, type: type.rawValue, reqId: reqId, ts: ts, payload: payload)
    }

    /// Strongly-typed message enum if `type` matches a known Protocol v1 identifier.
    public var messageType: ProtocolMessageType? {
        ProtocolMessageType(rawValue: type)
    }
}
