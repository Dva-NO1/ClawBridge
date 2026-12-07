import Foundation
import XCTest
@testable import ClawBridgeProtocol

final class ProtocolGoldenVectorsTests: XCTestCase {

    // MARK: - Golden Vector Schema Models

    private struct VectorBundle: Decodable {
        let schemaVersion: String
        let protocolVersion: Int
        let totalVectorCount: Int
        let allMessageTypes: [String]
        let positiveVectors: [PositiveVector]
        let negativeVectors: [NegativeVector]
        let relayUrlVectors: [RelayURLVector]
        let lanHostVectors: [LANHostVector]
        let projectNameVectors: [ProjectNameVector]
        let pinHashVectors: [PinHashVector]
        let chunkBoundaryVectors: [ChunkBoundaryVector]
        let autoNetworkSwitchVectors: [AutoNetworkSwitchVector]
    }

    private struct PositiveVector: Decodable {
        let id: String
        let specRef: String
        let direction: String
        let channel: String
        let strictOutboundKeys: Bool?
        let forbiddenPayloadKeys: [String]?
        let expectedShouldSendClientMode: Bool?
        let expectedCanDownload: Bool?
        let expectedRiskLevel: String?
        let expectedResolvedTs: Int64?
        let expectedDshNegativeBalance: String?
        let expectedDshSafetyGatePaused: Bool?
        let envelope: JSONValue
    }

    private struct NegativeVector: Decodable {
        let id: String
        let kind: String
        let frameKind: String?
        let rawFrame: String?
        let binaryHex: String?
        let expectEnvelopeRejected: Bool?
        let expectedErrorCode: String?
        let expectedReplyType: String?
        let expectedDomainCode: String?
        let expectedPinRequired: Bool?
        let expectedRiskLevel: String?
        let expectedRollbackOptimisticBubble: Bool?
        let envelope: JSONValue?
    }

    private struct RelayURLVector: Decodable {
        let id: String
        let raw: String
        let expectedNormalized: String
        let expectedIsIPv4: Bool
        let expectedIsConfigured: Bool
        let expectedWanValid: Bool
    }

    private struct LANHostVector: Decodable {
        let id: String
        let raw: String
        let defaultPort: Int
        let valid: Bool
        let expectedHost: String?
        let expectedPort: Int?
    }

    private struct ProjectNameVector: Decodable {
        let id: String
        let raw: String
        let valid: Bool
        let sanitized: String?
    }

    private struct PinHashVector: Decodable {
        let id: String
        let saltHex: String
        let pin: String
        let expectedSha256Hex: String
    }

    private struct ChunkBoundaryVector: Decodable {
        let id: String
        let sizeBytes: Int64
        let valid: Bool
        let uploadAllowed: Bool
        let uploadErrorCode: String?
        let expectedTotalChunks: Int?
        let expectedFirstChunkBytes: Int?
        let expectedLastChunkBytes: Int?
        let expectedDownloadTotalChunks: Int
    }

    private struct AutoNetworkSwitchVector: Decodable {
        let id: String
        let kind: ProtocolBearerKind
        let networkKey: String
        let displayLabel: String
        let currentMode: ConnectionMode
        let autoEnabled: Bool
        let wanConfiguredOrPaired: Bool
        let manualOverrideKey: String?
        let probeFailedKey: String?
        let expectedAction: ProtocolAutoSwitchDecisionKind
    }

    private func loadGoldenBundle() throws -> VectorBundle {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let iosRootURL = testFileURL
            .deletingLastPathComponent() // ClawBridgeProtocolTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ios
        let vectorURL = iosRootURL
            .appendingPathComponent("TestVectors")
            .appendingPathComponent("protocol_v1_vectors.json")
        let data = try Data(contentsOf: vectorURL)
        return try JSONDecoder().decode(VectorBundle.self, from: data)
    }

    // MARK: - Tests

    func testAll55MessageTypesCoveredAndExact() throws {
        let bundle = try loadGoldenBundle()
        XCTAssertEqual(bundle.protocolVersion, ProtocolConstants.version)
        XCTAssertGreaterThanOrEqual(bundle.totalVectorCount, 170)

        let swiftSet = Set(ProtocolMessageType.allCases.map(\.rawValue))
        let vectorSet = Set(bundle.allMessageTypes)
        XCTAssertEqual(swiftSet, vectorSet, "ProtocolMessageType cases must match allMessageTypes 1:1")
        XCTAssertEqual(ProtocolMessageType.allCases.count, 55)
        XCTAssertTrue(swiftSet.contains("symbol.manifest.get"))
        XCTAssertTrue(swiftSet.contains("symbol.manifest.data"))
        XCTAssertTrue(swiftSet.contains("session.question.answer"))
        XCTAssertTrue(swiftSet.contains("session.question.ack"))
        XCTAssertTrue(ProtocolMessageType.sessionQuestionAnswer.isNonReplayableMutation)
        XCTAssertFalse(ProtocolMessageType.sessionQuestionAnswer.isReadOnlySyncQuery)
        XCTAssertEqual(ProtocolMessageType.sessionQuestionAnswer.direction, .phoneToServer)
        XCTAssertEqual(ProtocolMessageType.sessionQuestionAck.direction, .serverToPhone)
    }

    func testAllPositiveVectorsDecodeAndRoundTripWithoutExtraKeys() throws {
        let bundle = try loadGoldenBundle()
        let encoder = JSONEncoder()

        for vec in bundle.positiveVectors {
            let rawData = try encoder.encode(vec.envelope)
            let rawText = try XCTUnwrap(String(data: rawData, encoding: .utf8))

            let result = ProtocolFrameDispatcher.decodeTextFrame(rawText)
            guard case .success(let decoded) = result else {
                XCTFail("Positive vector \(vec.id) (\(vec.specRef)) failed to decode: \(result)")
                continue
            }

            XCTAssertEqual(decoded.v, 1, "Vector \(vec.id)")
            XCTAssertNotNil(decoded.knownType, "Vector \(vec.id) must resolve to known ProtocolMessageType")

            // Check specific v1.1 Section 3.4 wire semantic assertions
            if let expectedSendMode = vec.expectedShouldSendClientMode {
                guard case .helloAck(let ack) = decoded.event else {
                    XCTFail("Expected helloAck on \(vec.id)")
                    continue
                }
                XCTAssertEqual(ack.shouldSendClientMode, expectedSendMode, "Vector \(vec.id) shouldSendClientMode mismatch")
            }

            if let expectedCanDl = vec.expectedCanDownload {
                guard case .artifactData(let art) = decoded.event else {
                    XCTFail("Expected artifactData on \(vec.id)")
                    continue
                }
                XCTAssertEqual(art.canDownload, expectedCanDl, "Vector \(vec.id) canDownload mismatch")
            }

            if let expectedRisk = vec.expectedRiskLevel {
                switch decoded.event {
                case .eventNotify(let notify):
                    XCTAssertEqual(notify.riskLevel?.rawValue, expectedRisk, "Vector \(vec.id)")
                case .approvalPending(let pending):
                    XCTAssertEqual(pending.riskLevel.rawValue, expectedRisk, "Vector \(vec.id)")
                default:
                    XCTFail("Unexpected event for risk check on \(vec.id)")
                }
            }

            if let expectedTs = vec.expectedResolvedTs {
                guard case .approvalList(let list) = decoded.event,
                      let first = list.approvals.first else {
                    XCTFail("Expected non-empty approvalList on \(vec.id)")
                    continue
                }
                XCTAssertEqual(first.ts, expectedTs, "Vector \(vec.id) createdAt -> ts fallback mismatch")
            }

            if let expectedNegBal = vec.expectedDshNegativeBalance {
                guard case .quotaData(let quota) = decoded.event else {
                    XCTFail("Expected quotaData on \(vec.id)")
                    continue
                }
                XCTAssertEqual(quota.dshQuota?.cnyBalance, expectedNegBal, "Vector \(vec.id) DSH negative balance mismatch")
                if let expectedPaused = vec.expectedDshSafetyGatePaused {
                    XCTAssertEqual(quota.dshQuota?.pausedBySafetyGate, expectedPaused, "Vector \(vec.id) safety gate mismatch")
                }
            }

            // v2.3.5 Dynamic Symbol Manifest golden payload assertions
            if vec.id == "pos_r3_77_symbol_manifest_data_full" {
                guard case .symbolManifestData(let manifest) = decoded.event else {
                    XCTFail("Expected symbolManifestData on \(vec.id)")
                    continue
                }
                XCTAssertTrue(manifest.ok)
                XCTAssertEqual(manifest.sessionId, "sess-agy-001")
                XCTAssertEqual(manifest.engineSource, .antigravity)
                XCTAssertEqual(manifest.workspacePath, "C:/Users/DevUser/Desktop/mobile-workspace")
                XCTAssertEqual(manifest.commands.count, 3)
                XCTAssertEqual(manifest.skills.count, 2)
                XCTAssertEqual(manifest.files.count, 3)
                XCTAssertEqual(manifest.commands.first?.name, "swarm")
                XCTAssertEqual(manifest.skills.first?.name, "ui-ux-pro-max")
                XCTAssertEqual(manifest.files.first, "bridge/src/index.mjs")
            } else if vec.id == "pos_r3_78_symbol_manifest_data_empty" {
                guard case .symbolManifestData(let manifest) = decoded.event else {
                    XCTFail("Expected symbolManifestData on \(vec.id)")
                    continue
                }
                XCTAssertTrue(manifest.ok)
                XCTAssertEqual(manifest.engineSource, .dsh)
                XCTAssertEqual(manifest.workspacePath, "")
                XCTAssertTrue(manifest.commands.isEmpty)
                XCTAssertTrue(manifest.skills.isEmpty)
                XCTAssertTrue(manifest.files.isEmpty)
            } else if vec.id == "pos_r3_79_symbol_manifest_data_unicode_paths" {
                guard case .symbolManifestData(let manifest) = decoded.event else {
                    XCTFail("Expected symbolManifestData on \(vec.id)")
                    continue
                }
                XCTAssertEqual(manifest.workspacePath, "D:/工作空间/项目_αβγ/移动端 🚀/ClawBridge")
                XCTAssertEqual(manifest.commands.first?.name, "部署-预发")
                XCTAssertEqual(manifest.files, [
                    "文档/设计规范 (v2.3.5).md",
                    "源码/模块_α/配置.json",
                    "assets/图标 🚀/logo.svg",
                ])
            } else if vec.id == "pos_r3_80_symbol_manifest_data_missing_optional_fields" {
                guard case .symbolManifestData(let manifest) = decoded.event else {
                    XCTFail("Expected symbolManifestData on \(vec.id)")
                    continue
                }
                XCTAssertTrue(manifest.ok)
                XCTAssertEqual(manifest.sessionId, "")
                XCTAssertEqual(manifest.source, "antigravity")
                XCTAssertEqual(manifest.engineSource, .antigravity)
                XCTAssertEqual(manifest.workspacePath, "")
                XCTAssertEqual(manifest.fetchedAt, 0)
                XCTAssertEqual(manifest.commands, [SymbolCommandEntry(name: "swarm", description: "")])
                XCTAssertEqual(manifest.skills, [SymbolSkillEntry(name: "plan", description: "")])
                XCTAssertTrue(manifest.files.isEmpty)
                XCTAssertNil(manifest.error)
            } else if vec.id == "pos_r4_81_session_stream_waiting_input_pending_question" {
                guard case .sessionStream(let stream) = decoded.event else {
                    XCTFail("Expected sessionStream on \(vec.id)")
                    continue
                }
                XCTAssertEqual(stream.session?.status, "waiting_input")
                let pq = try XCTUnwrap(stream.pendingQuestion)
                XCTAssertEqual(pq.questionId, "traj_6126f2d5-638e-4d9e-a12a-7446ef67a875_step_2")
                XCTAssertEqual(pq.stepIndex, 2)
                XCTAssertTrue(pq.allowFreeText)
                XCTAssertEqual(pq.questions.count, 1)
                let q0 = try XCTUnwrap(pq.questions.first)
                XCTAssertEqual(q0.recommendedOption, 1)
                XCTAssertFalse(q0.isMultiSelect)
                XCTAssertEqual(q0.options.count, 3)
                XCTAssertEqual(q0.options.first?.label, "Release optimized")
                XCTAssertEqual(q0.options.first?.rawValue, "(Recommended) Release optimized")
                XCTAssertEqual(q0.options.first?.isRecommended, true)
            } else if vec.id == "pos_r4_86_session_question_ack_ok" {
                guard case .sessionQuestionAck(let ack) = decoded.event else {
                    XCTFail("Expected sessionQuestionAck on \(vec.id)")
                    continue
                }
                XCTAssertTrue(ack.ok)
                XCTAssertEqual(ack.questionId, "traj_6126f2d5-638e-4d9e-a12a-7446ef67a875_step_2")
                XCTAssertFalse(ack.isAlreadyAnswered)
            } else if vec.id == "pos_r4_87_session_question_ack_already_answered" {
                guard case .sessionQuestionAck(let ack) = decoded.event else {
                    XCTFail("Expected sessionQuestionAck on \(vec.id)")
                    continue
                }
                XCTAssertFalse(ack.ok)
                XCTAssertEqual(ack.code, "already_answered")
                XCTAssertTrue(ack.isAlreadyAnswered)
            }

            // Verify outbound requests re-encode with ZERO extra keys
            if vec.strictOutboundKeys == true,
               case .object(let origEnvObj) = vec.envelope,
               case .object(let origPayloadObj) = origEnvObj["payload"],
               let outbound = decoded.outboundRequest,
               let msgType = decoded.knownType {
                let reencodedText = try reencodeOutbound(type: msgType, reqId: decoded.reqId, ts: decoded.ts, request: outbound)
                let reencodedVal = try JSONDecoder().decode(JSONValue.self, from: Data(reencodedText.utf8))
                guard case .object(let reEnvObj) = reencodedVal,
                      case .object(let rePayloadObj) = reEnvObj["payload"] else {
                    XCTFail("Re-encoded envelope invalid on \(vec.id)")
                    continue
                }
                XCTAssertEqual(
                    Set(rePayloadObj.keys),
                    Set(origPayloadObj.keys),
                    "Outbound vector \(vec.id) emitted unexpected or missing JSON keys"
                )
                if let forbidden = vec.forbiddenPayloadKeys {
                    for badKey in forbidden {
                        XCTAssertNil(rePayloadObj[badKey], "Forbidden key \(badKey) present in \(vec.id)")
                    }
                }
            }
        }
    }

    func testAllNegativeAndSecurityVectors() throws {
        let bundle = try loadGoldenBundle()
        let encoder = JSONEncoder()

        for neg in bundle.negativeVectors {
            switch neg.kind {
            case "envelope_error":
                if neg.frameKind == "binary" {
                    let err = ProtocolFrameDispatcher.rejectBinaryFrame(Data([0x89, 0x50, 0x4E, 0x47]))
                    XCTAssertEqual(err.wireErrorCode, neg.expectedErrorCode, "Vector \(neg.id)")
                    let reply = try XCTUnwrap(err.toOutboundErrorEnvelope())
                    XCTAssertEqual(reply.type, neg.expectedReplyType)
                    XCTAssertEqual(reply.payload.code, "binary_not_supported")
                } else {
                    let rawText = try XCTUnwrap(neg.rawFrame)
                    let res = ProtocolFrameDispatcher.decodeTextFrame(rawText)
                    guard case .failure(let err) = res else {
                        XCTFail("Expected envelope failure on \(neg.id), but succeeded")
                        continue
                    }
                    XCTAssertEqual(err.wireErrorCode, neg.expectedErrorCode, "Vector \(neg.id)")
                    if let expectedReply = neg.expectedReplyType {
                        let reply = try XCTUnwrap(err.toOutboundErrorEnvelope())
                        XCTAssertEqual(reply.type, expectedReply)
                        XCTAssertEqual(reply.payload.code, neg.expectedErrorCode)
                    }
                }

            case "domain_rejection":
                let frameVal = try XCTUnwrap(neg.envelope)
                let rawText = try XCTUnwrap(String(data: encoder.encode(frameVal), encoding: .utf8))
                let decoded = try ProtocolFrameDispatcher.decodeTextFrame(rawText).get()

                switch decoded.event {
                case .desktopOffline(let p):
                    XCTAssertEqual(p.reason, neg.expectedDomainCode)
                case .approvalAck(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                    if let expPin = neg.expectedPinRequired {
                        XCTAssertEqual(p.isPinRequired, expPin)
                    }
                case .authError(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                case .chatAck(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                    if let expRollback = neg.expectedRollbackOptimisticBubble {
                        XCTAssertEqual(p.shouldRollbackOptimisticBubble, expRollback)
                    }
                case .pairResult(let p):
                    XCTAssertFalse(p.success)
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                case .helloError(let p):
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                case .artifactData(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertNotNil(p.error)
                case .uploadAck(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertNotNil(p.error)
                case .sessionQuestionAck(let p):
                    XCTAssertFalse(p.ok)
                    XCTAssertEqual(p.code, neg.expectedDomainCode)
                    XCTAssertNotNil(p.error)
                default:
                    XCTFail("Unhandled domain_rejection event on \(neg.id)")
                }

            case "fail_closed_security":
                let frameVal = try XCTUnwrap(neg.envelope)
                let rawText = try XCTUnwrap(String(data: encoder.encode(frameVal), encoding: .utf8))
                let decoded = try ProtocolFrameDispatcher.decodeTextFrame(rawText).get()
                guard case .approvalPending(let pending) = decoded.event else {
                    XCTFail("Expected approvalPending on \(neg.id)")
                    continue
                }
                XCTAssertEqual(pending.riskLevel.rawValue, neg.expectedRiskLevel, "Fail-closed risk check failed on \(neg.id)")

            default:
                XCTFail("Unknown negative vector kind \(neg.kind) on \(neg.id)")
            }
        }
    }

    func testRelayURLNormalizerVectors() throws {
        let bundle = try loadGoldenBundle()
        for v in bundle.relayUrlVectors {
            let norm = RelayURLNormalizer.normalize(v.raw)
            XCTAssertEqual(norm, v.expectedNormalized, "Vector \(v.id)")
            XCTAssertEqual(RelayURLNormalizer.isIPv4RelayHost(v.raw), v.expectedIsIPv4, "Vector \(v.id) isIPv4")
            XCTAssertEqual(RelayURLNormalizer.isRelayConfigured(norm), v.expectedIsConfigured, "Vector \(v.id) configured")

            let sec = RelayURLNormalizer.validateWANSecurity(v.raw)
            switch sec {
            case .success:
                XCTAssertTrue(v.expectedWanValid, "Expected WAN security rejection on \(v.id)")
            case .failure(let err):
                XCTAssertFalse(v.expectedWanValid, "Unexpected WAN security error \(err) on \(v.id)")
                XCTAssertEqual(err, .plaintextWSForbiddenOnWAN)
            }
        }
    }

    func testLANHostParserVectors() throws {
        let bundle = try loadGoldenBundle()
        for v in bundle.lanHostVectors {
            let parsed = LANHostParser.parse(v.raw, defaultPort: v.defaultPort)
            if v.valid {
                let endpoint = try XCTUnwrap(parsed, "Expected valid LANEndpoint on \(v.id)")
                XCTAssertEqual(endpoint.host, v.expectedHost, "Vector \(v.id)")
                XCTAssertEqual(endpoint.port, v.expectedPort, "Vector \(v.id)")
            } else {
                XCTAssertNil(parsed, "Expected nil LANEndpoint on \(v.id)")
            }
        }
    }

    func testProjectNameValidatorVectors() throws {
        let bundle = try loadGoldenBundle()
        for v in bundle.projectNameVectors {
            let res = ProjectNameValidator.validate(v.raw)
            switch res {
            case .success(let clean):
                XCTAssertTrue(v.valid, "Expected invalid project name on \(v.id)")
                XCTAssertEqual(clean, v.sanitized, "Vector \(v.id)")
            case .failure:
                XCTAssertFalse(v.valid, "Expected valid project name on \(v.id)")
            }
        }
    }

    func testChunkBoundaryVectors() throws {
        let bundle = try loadGoldenBundle()
        XCTAssertGreaterThanOrEqual(bundle.chunkBoundaryVectors.count, 10)
        for v in bundle.chunkBoundaryVectors {
            XCTAssertEqual(
                ProtocolChunkMath.downloadTotalChunks(sizeBytes: v.sizeBytes),
                v.expectedDownloadTotalChunks,
                "Download chunk math mismatch on \(v.id)"
            )
            let uploadEval = ProtocolChunkMath.evaluateUpload(sizeBytes: v.sizeBytes)
            switch uploadEval {
            case .success(let plan):
                XCTAssertTrue(v.uploadAllowed, "Expected upload rejection on \(v.id)")
                XCTAssertEqual(plan.totalChunks, v.expectedTotalChunks, "Vector \(v.id)")
                XCTAssertEqual(plan.firstChunkBytes, v.expectedFirstChunkBytes, "Vector \(v.id)")
                XCTAssertEqual(plan.lastChunkBytes, v.expectedLastChunkBytes, "Vector \(v.id)")
            case .failure(let err):
                XCTAssertFalse(v.uploadAllowed, "Unexpected upload failure \(err) on \(v.id)")
                XCTAssertEqual(err.rawValue, v.uploadErrorCode, "Vector \(v.id)")
            }
        }
    }

    func testAutoNetworkSwitchVectors() throws {
        let bundle = try loadGoldenBundle()
        XCTAssertGreaterThanOrEqual(bundle.autoNetworkSwitchVectors.count, 14)
        for v in bundle.autoNetworkSwitchVectors {
            let eval = ProtocolAutoNetworkPolicy.decide(
                bearerKind: v.kind,
                networkKey: v.networkKey,
                displayLabel: v.displayLabel,
                currentMode: v.currentMode,
                autoNetworkSwitchEnabled: v.autoEnabled,
                isWanConfiguredOrPaired: v.wanConfiguredOrPaired,
                manualOverrideNetworkKey: v.manualOverrideKey,
                autoProbeFailedNetworkKey: v.probeFailedKey
            )
            XCTAssertEqual(eval.action, v.expectedAction, "Auto-switch mismatch on \(v.id)")
        }
    }

    // MARK: - Helper

    private func reencodeOutbound(
        type: ProtocolMessageType,
        reqId: String,
        ts: Int64,
        request: ProtocolOutboundRequest
    ) throws -> String {
        switch request {
        case .hello(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .auth(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .pairRequest(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .pairUnpair(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .clientMode(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .ping(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .sessionListGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .sessionOpen(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .sessionClose(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .symbolManifestGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .sessionQuestionAnswer(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .modelListGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .sessionModelSet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .chatSend(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .quickCommand(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .projectCreate(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .projectsConfigGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .projectsConfigSet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .quotaGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .metricsGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .artifactGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .fileDownload(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .uploadChunk(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .uploadComplete(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .approvalListGet(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        case .approvalRespond(let p): return try ProtocolFrameDispatcher.encodeFrame(type: type, payload: p, reqId: reqId, ts: ts)
        }
    }
}
