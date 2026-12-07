import Foundation

/// Strongly-typed inbound server -> phone events decoded from a Protocol v1 envelope.
public enum ProtocolInboundEvent: Sendable, Equatable {
    case helloAck(HelloAckPayload)
    case helloError(HelloErrorPayload)
    case authAck(AuthAckPayload)
    case authError(AuthErrorPayload)
    case pairResult(PairResultPayload)
    case pairUnpaired(PairUnpairedPayload)
    case presence(PresencePayload)
    case desktopOffline(DesktopOfflinePayload)
    case pong(PongPayload)
    case sessionList(SessionListPayload)
    case sessionStream(SessionStreamPayload)
    case modelList(ModelListPayload)
    case sessionModelAck(SessionModelAckPayload)
    case chatAck(ChatAckPayload)
    case projectCreateAck(ProjectCreateAckPayload)
    case symbolManifestData(SymbolManifestDataPayload)
    case sessionQuestionAck(SessionQuestionAckPayload)
    case projectsConfigData(ProjectsConfigDataPayload)
    case quotaData(QuotaDataPayload)
    case metricsData(SessionMetricsPayload)
    case artifactData(ArtifactDataPayload)
    case artifactChunk(ArtifactChunkPayload)
    case uploadAck(UploadAckPayload)
    case eventNotify(EventNotifyPayload)
    case approvalPending(PendingApproval)
    case approvalList(ApprovalListPayload)
    case approvalAck(ApprovalAckPayload)
    case ack(GenericAckPayload)
    case protocolError(ProtocolErrorPayload)
    case unknown(type: String, rawPayloadJSON: String)
}

/// Strongly-typed outbound phone -> server requests decoded for cross-platform vector verification.
public enum ProtocolOutboundRequest: Sendable, Equatable {
    case hello(HelloPayload)
    case auth(AuthPayload)
    case pairRequest(PairRequestPayload)
    case pairUnpair(EmptyPayload)
    case clientMode(ClientModePayload)
    case ping(EmptyPayload)
    case sessionListGet(EmptyPayload)
    case sessionOpen(SessionOpenPayload)
    case sessionClose(EmptyPayload)
    case modelListGet(ModelListGetPayload)
    case sessionModelSet(SessionModelSetPayload)
    case chatSend(ChatSendPayload)
    case quickCommand(QuickCommandPayload)
    case projectCreate(ProjectCreatePayload)
    case symbolManifestGet(SymbolManifestGetPayload)
    case sessionQuestionAnswer(SessionQuestionAnswerPayload)
    case projectsConfigGet(EmptyPayload)
    case projectsConfigSet(ProjectsConfigSetPayload)
    case quotaGet(QuotaGetPayload)
    case metricsGet(MetricsGetPayload)
    case artifactGet(ArtifactGetPayload)
    case fileDownload(FileDownloadPayload)
    case uploadChunk(UploadChunkPayload)
    case uploadComplete(UploadCompletePayload)
    case approvalListGet(EmptyPayload)
    case approvalRespond(ApprovalRespondPayload)
}

/// Unified decoded body covering both server->phone events and phone->server requests.
public enum ProtocolDecodedBody: Sendable, Equatable {
    case inbound(ProtocolInboundEvent)
    case outbound(ProtocolOutboundRequest)
}

/// Validated and decoded Protocol v1 frame.
public struct DecodedProtocolFrame: Sendable, Equatable {
    public let v: Int
    public let type: String
    public let knownType: ProtocolMessageType?
    public let reqId: String
    public let ts: Int64
    public let body: ProtocolDecodedBody

    public init(
        v: Int = ProtocolConstants.version,
        type: String,
        knownType: ProtocolMessageType?,
        reqId: String,
        ts: Int64,
        body: ProtocolDecodedBody
    ) {
        self.v = v
        self.type = type
        self.knownType = knownType
        self.reqId = reqId
        self.ts = ts
        self.body = body
    }

    /// Convenience accessor for inbound event consumers (`ClawBridgeNet`, `ClawBridgeCore`, `ClawBridgeSecurity`).
    public var inboundEvent: ProtocolInboundEvent? {
        if case .inbound(let ev) = body { return ev }
        return nil
    }

    /// Convenience non-optional inbound view (returns `.unknown` if an outbound request was decoded).
    public var event: ProtocolInboundEvent {
        switch body {
        case .inbound(let ev):
            return ev
        case .outbound:
            return .unknown(type: type, rawPayloadJSON: "{}")
        }
    }

    public var outboundRequest: ProtocolOutboundRequest? {
        if case .outbound(let req) = body { return req }
        return nil
    }
}

/// Explicit Protocol v1 frame validation / decoding errors.
/// Never silently swallows version mismatches or binary frames (Alignment Spec Section 2.1).
public enum ProtocolFrameError: Error, Sendable, Equatable {
    case binaryFrameNotSupported
    case frameTooLarge(byteCount: Int, maxBytes: Int)
    case invalidJSON(String)
    case invalidEnvelope(String)
    case versionMismatch(expected: Int, received: JSONValue?, reqId: String)
    case missingType(reqId: String)
    case invalidPayloadObject(type: String, reqId: String)
    case payloadDecodeFailed(type: String, reqId: String, reason: String)

    /// Standardized wire error code matching `bridge/src/transport-router.mjs` & `relay/src/server.mjs`.
    public var wireErrorCode: String {
        switch self {
        case .binaryFrameNotSupported: return "binary_not_supported"
        case .frameTooLarge: return "frame_too_large"
        case .invalidJSON: return "invalid_json"
        case .invalidEnvelope: return "invalid_envelope"
        case .versionMismatch: return "version_mismatch"
        case .missingType: return "missing_type"
        case .invalidPayloadObject: return "invalid_payload"
        case .payloadDecodeFailed: return "payload_decode_error"
        }
    }

    /// User-facing diagnostic message suitable for `ConnectionUiState.protocolError`.
    public var userMessage: String {
        switch self {
        case .binaryFrameNotSupported:
            return "协议错误：严禁使用二进制 WebSocket 帧，Protocol v1 仅支持 UTF-8 JSON 文本帧"
        case .frameTooLarge(let bytes, let maxBytes):
            return "单帧大小 (\(bytes) B) 超过上限 (\(maxBytes) B)"
        case .invalidJSON(let detail):
            return "JSON 帧解析失败：\(detail)"
        case .invalidEnvelope(let detail):
            return "协议信封结构无效：\(detail)"
        case .versionMismatch(let expected, let received, _):
            let revDesc: String
            switch received {
            case .int(let i): revDesc = String(i)
            case .string(let s): revDesc = "\"\(s)\""
            case .double(let d): revDesc = String(d)
            case .bool(let b): revDesc = String(b)
            case .null, .none: revDesc = "null"
            case .array, .object: revDesc = "invalid"
            }
            return "协议版本不匹配：手机端 v=\(expected)，收到 v=\(revDesc)"
        case .missingType:
            return "协议信封缺失 type 字段"
        case .invalidPayloadObject(let type, _):
            return "消息 \(type) 的 payload 必须为 JSON 对象"
        case .payloadDecodeFailed(let type, _, let reason):
            return "消息 \(type) 载荷解码失败：\(reason)"
        }
    }

    /// Constructs the outbound `protocol.error` reply envelope (e.g. on `version_mismatch`, matching `RelayTransport.kt:428`).
    public func toOutboundErrorEnvelope(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> RelayEnvelope<ProtocolErrorPayload>? {
        switch self {
        case .versionMismatch(let expected, let received, let reqId):
            return RelayEnvelope(
                v: ProtocolConstants.version,
                type: .protocolError,
                reqId: reqId,
                ts: nowMs,
                payload: ProtocolErrorPayload(
                    code: "version_mismatch",
                    message: userMessage,
                    expectedVersion: expected,
                    receivedVersion: received
                )
            )
        case .binaryFrameNotSupported:
            return RelayEnvelope(
                v: ProtocolConstants.version,
                type: .protocolError,
                ts: nowMs,
                payload: ProtocolErrorPayload(
                    code: "binary_not_supported",
                    message: "Binary frames are disabled; protocol v1 uses UTF-8 JSON envelopes"
                )
            )
        case .invalidJSON:
            return RelayEnvelope(
                v: ProtocolConstants.version,
                type: .protocolError,
                ts: nowMs,
                payload: ProtocolErrorPayload(code: "invalid_json", message: "Malformed JSON frame")
            )
        case .invalidEnvelope:
            return RelayEnvelope(
                v: ProtocolConstants.version,
                type: .protocolError,
                ts: nowMs,
                payload: ProtocolErrorPayload(code: "invalid_envelope", message: "Envelope must be a JSON object")
            )
        case .missingType(let reqId):
            return RelayEnvelope(
                v: ProtocolConstants.version,
                type: .protocolError,
                reqId: reqId,
                ts: nowMs,
                payload: ProtocolErrorPayload(code: "missing_type", message: "Envelope missing message type")
            )
        default:
            return nil
        }
    }
}

/// Stateless, thread-safe (`Sendable`) Protocol v1 UTF-8 JSON frame validator, encoder, and type-safe dispatcher.
public struct ProtocolFrameDispatcher: Sendable {
    public init() {}

    /// Rejects any WebSocket binary frame immediately per Alignment Spec Section 2.1.
    public static func rejectBinaryFrame(_ data: Data) -> ProtocolFrameError {
        _ = data
        return .binaryFrameNotSupported
    }

    /// Encodes a strongly-typed `Payload` into a Protocol v1 UTF-8 JSON text frame, enforcing `v == 1` and `<= 16 MB`.
    public static func encodeFrame<P: Codable & Sendable & Equatable>(
        type: ProtocolMessageType,
        payload: P,
        reqId: String = UUID().uuidString.lowercased(),
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> String {
        let envelope = RelayEnvelope(
            v: ProtocolConstants.version,
            type: type,
            reqId: reqId,
            ts: ts,
            payload: payload
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(envelope)
        if data.count > ProtocolConstants.maxFrameBytes {
            throw ProtocolFrameError.frameTooLarge(
                byteCount: data.count,
                maxBytes: ProtocolConstants.maxFrameBytes
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ProtocolFrameError.invalidJSON("Failed UTF-8 string encoding")
        }
        return text
    }

    /// Validates and decodes an incoming UTF-8 JSON text frame with strict `v == 1` checking
    /// (`bridge/src/transport-router.mjs:parseAndValidateEnvelope` + `RelayTransport.kt:handleIncomingText`).
    public static func decodeTextFrame(
        _ rawText: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Result<DecodedProtocolFrame, ProtocolFrameError> {
        let utf8Count = rawText.utf8.count
        if utf8Count > ProtocolConstants.maxFrameBytes {
            return .failure(.frameTooLarge(byteCount: utf8Count, maxBytes: ProtocolConstants.maxFrameBytes))
        }

        guard let rawData = rawText.data(using: .utf8) else {
            return .failure(.invalidJSON("Invalid UTF-8 byte sequence"))
        }

        let decoder = JSONDecoder()
        let rootValue: JSONValue
        do {
            rootValue = try decoder.decode(JSONValue.self, from: rawData)
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }

        guard case .object(let rootObj) = rootValue else {
            return .failure(.invalidEnvelope("Envelope must be a JSON object"))
        }

        let reqId: String
        if case .string(let rawReqId) = rootObj["reqId"], !rawReqId.isEmpty {
            reqId = rawReqId
        } else {
            reqId = UUID().uuidString.lowercased()
        }

        // Strict integer version == 1 check (rejects v:2, v:0, v:"1", v:true, v:null, or missing v)
        let rawVersion = rootObj["v"]
        guard case .int(let versionInt) = rawVersion,
              versionInt == Int64(ProtocolConstants.version) else {
            return .failure(
                .versionMismatch(
                    expected: ProtocolConstants.version,
                    received: rawVersion,
                    reqId: reqId
                )
            )
        }

        guard case .string(let untrimmedType) = rootObj["type"] else {
            return .failure(.missingType(reqId: reqId))
        }
        let cleanType = untrimmedType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanType.isEmpty else {
            return .failure(.missingType(reqId: reqId))
        }

        let ts: Int64
        if case .int(let rawTs) = rootObj["ts"] {
            ts = rawTs
        } else if case .double(let dblTs) = rootObj["ts"] {
            ts = Int64(dblTs)
        } else {
            ts = nowMs
        }

        let payloadObjValue: JSONValue
        if let existingPayload = rootObj["payload"], existingPayload != .null {
            guard case .object = existingPayload else {
                return .failure(.invalidPayloadObject(type: cleanType, reqId: reqId))
            }
            payloadObjValue = existingPayload
        } else {
            payloadObjValue = .object([:])
        }

        let payloadData: Data
        do {
            payloadData = try JSONEncoder().encode(payloadObjValue)
        } catch {
            return .failure(.payloadDecodeFailed(type: cleanType, reqId: reqId, reason: error.localizedDescription))
        }

        let knownType = ProtocolMessageType(rawValue: cleanType)
        do {
            let decodedBody = try decodeTypedBody(
                knownType: knownType,
                rawType: cleanType,
                payloadData: payloadData,
                decoder: decoder
            )
            return .success(
                DecodedProtocolFrame(
                    v: ProtocolConstants.version,
                    type: cleanType,
                    knownType: knownType,
                    reqId: reqId,
                    ts: ts,
                    body: decodedBody
                )
            )
        } catch {
            return .failure(
                .payloadDecodeFailed(
                    type: cleanType,
                    reqId: reqId,
                    reason: error.localizedDescription
                )
            )
        }
    }

    private static func decodeTypedBody(
        knownType: ProtocolMessageType?,
        rawType: String,
        payloadData: Data,
        decoder: JSONDecoder
    ) throws -> ProtocolDecodedBody {
        guard let knownType else {
            let rawJSON = String(data: payloadData, encoding: .utf8) ?? "{}"
            return .inbound(.unknown(type: rawType, rawPayloadJSON: rawJSON))
        }

        switch knownType {
        // Inbound Server -> Phone
        case .helloAck:
            return .inbound(.helloAck(try decoder.decode(HelloAckPayload.self, from: payloadData)))
        case .helloError:
            return .inbound(.helloError(try decoder.decode(HelloErrorPayload.self, from: payloadData)))
        case .authAck:
            return .inbound(.authAck(try decoder.decode(AuthAckPayload.self, from: payloadData)))
        case .authError:
            return .inbound(.authError(try decoder.decode(AuthErrorPayload.self, from: payloadData)))
        case .pairResult:
            return .inbound(.pairResult(try decoder.decode(PairResultPayload.self, from: payloadData)))
        case .pairUnpaired:
            return .inbound(.pairUnpaired(try decoder.decode(PairUnpairedPayload.self, from: payloadData)))
        case .presence:
            return .inbound(.presence(try decoder.decode(PresencePayload.self, from: payloadData)))
        case .desktopOffline:
            return .inbound(.desktopOffline(try decoder.decode(DesktopOfflinePayload.self, from: payloadData)))
        case .pong:
            return .inbound(.pong(try decoder.decode(PongPayload.self, from: payloadData)))
        case .sessionList:
            return .inbound(.sessionList(try decoder.decode(SessionListPayload.self, from: payloadData)))
        case .sessionStream:
            return .inbound(.sessionStream(try decoder.decode(SessionStreamPayload.self, from: payloadData)))
        case .modelList:
            return .inbound(.modelList(try decoder.decode(ModelListPayload.self, from: payloadData)))
        case .sessionModelAck:
            return .inbound(.sessionModelAck(try decoder.decode(SessionModelAckPayload.self, from: payloadData)))
        case .chatAck:
            return .inbound(.chatAck(try decoder.decode(ChatAckPayload.self, from: payloadData)))
        case .projectCreateAck:
            return .inbound(.projectCreateAck(try decoder.decode(ProjectCreateAckPayload.self, from: payloadData)))
        case .symbolManifestData:
            return .inbound(.symbolManifestData(try decoder.decode(SymbolManifestDataPayload.self, from: payloadData)))
        case .sessionQuestionAck:
            return .inbound(.sessionQuestionAck(try decoder.decode(SessionQuestionAckPayload.self, from: payloadData)))
        case .projectsConfigData:
            return .inbound(.projectsConfigData(try decoder.decode(ProjectsConfigDataPayload.self, from: payloadData)))
        case .quotaData:
            return .inbound(.quotaData(try decoder.decode(QuotaDataPayload.self, from: payloadData)))
        case .metricsData:
            return .inbound(.metricsData(try decoder.decode(SessionMetricsPayload.self, from: payloadData)))
        case .artifactData:
            return .inbound(.artifactData(try decoder.decode(ArtifactDataPayload.self, from: payloadData)))
        case .artifactChunk:
            return .inbound(.artifactChunk(try decoder.decode(ArtifactChunkPayload.self, from: payloadData)))
        case .uploadAck:
            return .inbound(.uploadAck(try decoder.decode(UploadAckPayload.self, from: payloadData)))
        case .eventNotify:
            return .inbound(.eventNotify(try decoder.decode(EventNotifyPayload.self, from: payloadData)))
        case .approvalPending:
            return .inbound(.approvalPending(try decoder.decode(PendingApproval.self, from: payloadData)))
        case .approvalList:
            return .inbound(.approvalList(try decoder.decode(ApprovalListPayload.self, from: payloadData)))
        case .approvalAck:
            return .inbound(.approvalAck(try decoder.decode(ApprovalAckPayload.self, from: payloadData)))
        case .ack:
            return .inbound(.ack(try decoder.decode(GenericAckPayload.self, from: payloadData)))
        case .protocolError:
            return .inbound(.protocolError(try decoder.decode(ProtocolErrorPayload.self, from: payloadData)))

        // Outbound Phone -> Server
        case .hello:
            return .outbound(.hello(try decoder.decode(HelloPayload.self, from: payloadData)))
        case .auth:
            return .outbound(.auth(try decoder.decode(AuthPayload.self, from: payloadData)))
        case .pairRequest:
            return .outbound(.pairRequest(try decoder.decode(PairRequestPayload.self, from: payloadData)))
        case .pairUnpair:
            return .outbound(.pairUnpair(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .clientMode:
            return .outbound(.clientMode(try decoder.decode(ClientModePayload.self, from: payloadData)))
        case .ping:
            return .outbound(.ping(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .sessionListGet:
            return .outbound(.sessionListGet(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .sessionOpen:
            return .outbound(.sessionOpen(try decoder.decode(SessionOpenPayload.self, from: payloadData)))
        case .sessionClose:
            return .outbound(.sessionClose(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .modelListGet:
            return .outbound(.modelListGet(try decoder.decode(ModelListGetPayload.self, from: payloadData)))
        case .sessionModelSet:
            return .outbound(.sessionModelSet(try decoder.decode(SessionModelSetPayload.self, from: payloadData)))
        case .chatSend:
            return .outbound(.chatSend(try decoder.decode(ChatSendPayload.self, from: payloadData)))
        case .quickCommand:
            return .outbound(.quickCommand(try decoder.decode(QuickCommandPayload.self, from: payloadData)))
        case .projectCreate:
            return .outbound(.projectCreate(try decoder.decode(ProjectCreatePayload.self, from: payloadData)))
        case .symbolManifestGet:
            return .outbound(.symbolManifestGet(try decoder.decode(SymbolManifestGetPayload.self, from: payloadData)))
        case .sessionQuestionAnswer:
            return .outbound(.sessionQuestionAnswer(try decoder.decode(SessionQuestionAnswerPayload.self, from: payloadData)))
        case .projectsConfigGet:
            return .outbound(.projectsConfigGet(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .projectsConfigSet:
            return .outbound(.projectsConfigSet(try decoder.decode(ProjectsConfigSetPayload.self, from: payloadData)))
        case .quotaGet:
            return .outbound(.quotaGet(try decoder.decode(QuotaGetPayload.self, from: payloadData)))
        case .metricsGet:
            return .outbound(.metricsGet(try decoder.decode(MetricsGetPayload.self, from: payloadData)))
        case .artifactGet:
            return .outbound(.artifactGet(try decoder.decode(ArtifactGetPayload.self, from: payloadData)))
        case .fileDownload:
            return .outbound(.fileDownload(try decoder.decode(FileDownloadPayload.self, from: payloadData)))
        case .uploadChunk:
            return .outbound(.uploadChunk(try decoder.decode(UploadChunkPayload.self, from: payloadData)))
        case .uploadComplete:
            return .outbound(.uploadComplete(try decoder.decode(UploadCompletePayload.self, from: payloadData)))
        case .approvalListGet:
            return .outbound(.approvalListGet(try decoder.decode(EmptyPayload.self, from: payloadData)))
        case .approvalRespond:
            return .outbound(.approvalRespond(try decoder.decode(ApprovalRespondPayload.self, from: payloadData)))
        }
    }
}
