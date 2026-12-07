import Foundation
import XCTest
@testable import ClawBridgeProtocol

final class ProtocolUnitAndEdgeCaseTests: XCTestCase {

    func testReadOnlyVsNonReplayableMutationDisjointness() {
        for msgType in ProtocolMessageType.allCases {
            XCTAssertFalse(
                msgType.isReadOnlySyncQuery && msgType.isNonReplayableMutation,
                "\(msgType.rawValue) cannot be both read-only sync and non-replayable mutation"
            )
        }
        XCTAssertTrue(ProtocolMessageType.approvalRespond.isNonReplayableMutation)
        XCTAssertTrue(ProtocolMessageType.chatSend.isNonReplayableMutation)
        XCTAssertTrue(ProtocolMessageType.quickCommand.isNonReplayableMutation)
        XCTAssertTrue(ProtocolMessageType.projectCreate.isNonReplayableMutation)
        XCTAssertTrue(ProtocolMessageType.uploadComplete.isNonReplayableMutation)

        XCTAssertTrue(ProtocolMessageType.quotaGet.isReadOnlySyncQuery)
        XCTAssertTrue(ProtocolMessageType.sessionListGet.isReadOnlySyncQuery)
        XCTAssertTrue(ProtocolMessageType.approvalListGet.isReadOnlySyncQuery)
        XCTAssertTrue(ProtocolMessageType.sessionOpen.isReadOnlySyncQuery)
        XCTAssertTrue(ProtocolMessageType.metricsGet.isReadOnlySyncQuery)
        XCTAssertTrue(ProtocolMessageType.symbolManifestGet.isReadOnlySyncQuery)
        XCTAssertFalse(ProtocolMessageType.symbolManifestGet.isNonReplayableMutation)
        XCTAssertEqual(ProtocolMessageType.symbolManifestGet.direction, .phoneToServer)
        XCTAssertEqual(ProtocolMessageType.symbolManifestData.direction, .serverToPhone)
    }

    func testDshQuotaStringBalancesAndStaleness() throws {
        let json = """
        {
          "available": true,
          "planName": "Google AI Ultra",
          "tierCode": "ULTRA",
          "fetchedAt": 1796375600000,
          "fromCache": false,
          "dshQuota": {
            "available": true,
            "pausedBySafetyGate": true,
            "planName": "DeepSeek Harness",
            "accountLabel": "acct-01",
            "cnyBalance": "128.50",
            "usdBalance": "18.00",
            "bonusBalance": "¥20.00",
            "fetchedAt": 1796375600000
          }
        }
        """
        let decoded = try JSONDecoder().decode(QuotaDataPayload.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.dshQuota?.cnyBalance, "128.50")
        XCTAssertEqual(decoded.dshQuota?.usdBalance, "18.00")
        XCTAssertEqual(decoded.dshQuota?.bonusBalance, "¥20.00")
        XCTAssertEqual(decoded.dshQuota?.pausedBySafetyGate, true)

        XCTAssertFalse(decoded.isQuotaStale(nowMs: 1796375600000 + 14 * 60 * 1000))
        XCTAssertTrue(decoded.isQuotaStale(nowMs: 1796375600000 + 16 * 60 * 1000))
    }

    func testSparseMetricsDisabledAndActiveDisplayableLogic() throws {
        let sparseJSON = """
        {"ok":true,"enabled":false,"sessionId":"s-1","source":"codex","ts":1796375600000}
        """
        let sparse = try JSONDecoder().decode(SessionMetricsPayload.self, from: Data(sparseJSON.utf8))
        XCTAssertFalse(sparse.enabled)
        XCTAssertFalse(sparse.hasDisplayableMetrics)

        let active = SessionMetricsPayload(
            enabled: true,
            available: true,
            sessionId: "s-1",
            source: "antigravity",
            decodeTps: 72.5,
            outputTokens: 512,
            ts: 1796375600000
        )
        XCTAssertTrue(active.hasDisplayableMetrics)
    }

    func testPongLatencyMinimumOneMillisecond() {
        let pong = PongPayload(clientTs: 1_000_000, serverTs: 1_000_000, peerOnline: true)
        XCTAssertEqual(pong.computeLatencyMs(nowMs: 1_000_000), 1)
        XCTAssertEqual(pong.computeLatencyMs(nowMs: 1_000_024), 24)
    }

    func testFrameExceeding16MBRejected() {
        let oversized = String(repeating: "a", count: ProtocolConstants.maxFrameBytes + 32)
        let result = ProtocolFrameDispatcher.decodeTextFrame(oversized)
        guard case .failure(.frameTooLarge(let count, let maxBytes)) = result else {
            XCTFail("Expected frameTooLarge error")
            return
        }
        XCTAssertGreaterThan(count, maxBytes)
    }

    func testLANHealthzAndDiscoveryReplyDecoding() throws {
        let healthzJSON = """
        {"ok":true,"service":"clawbridge-lan","deviceName":"DESKTOP-PC","lanPort":18791,"lanEnabled":true}
        """
        let healthz = try JSONDecoder().decode(LANHealthzResponse.self, from: Data(healthzJSON.utf8))
        XCTAssertTrue(healthz.isReadyForDirectConnect)
        XCTAssertEqual(healthz.deviceName, "DESKTOP-PC")

        let udpJSON = """
        {"deviceId":"bridge-01","deviceName":"DESKTOP-PC","lanPort":18791,"lanEnabled":true}
        """
        let udp = try JSONDecoder().decode(LANDiscoveryReply.self, from: Data(udpJSON.utf8))
        XCTAssertEqual(udp.deviceId, "bridge-01")
        XCTAssertEqual(udp.lanPort, 18791)
        XCTAssertTrue(udp.lanEnabled)
    }

    func testSymbolManifestGetWireEncodingOmitsBlankWorkspaceAndDefaultsSource() throws {
        let minimal = SymbolManifestGetPayload(
            sessionId: "sess-agy-01",
            source: "   ",
            workspacePath: "   "
        )
        XCTAssertEqual(minimal.source, "antigravity")
        XCTAssertNil(minimal.workspacePath)

        let minimalFrame = try ProtocolFrameDispatcher.encodeFrame(
            type: .symbolManifestGet,
            payload: minimal,
            reqId: "req-sym-min",
            ts: 1796375920000
        )
        let minimalVal = try JSONDecoder().decode(JSONValue.self, from: Data(minimalFrame.utf8))
        guard case .object(let envObj) = minimalVal,
              case .object(let payloadObj) = envObj["payload"] else {
            XCTFail("Expected JSON object envelope and payload")
            return
        }
        XCTAssertEqual(envObj["type"], .string("symbol.manifest.get"))
        XCTAssertEqual(Set(payloadObj.keys), Set(["sessionId", "source"]))
        XCTAssertEqual(payloadObj["source"], .string("antigravity"))
        XCTAssertNil(payloadObj["workspacePath"])

        let withWorkspace = SymbolManifestGetPayload(
            sessionId: "sess-codex-01",
            source: .codex,
            workspacePath: "C:/Users/DevUser/Desktop/mobile-workspace"
        )
        let wsFrame = try ProtocolFrameDispatcher.encodeFrame(
            type: .symbolManifestGet,
            payload: withWorkspace,
            reqId: "req-sym-ws",
            ts: 1796375921000
        )
        let decoded = try ProtocolFrameDispatcher.decodeTextFrame(wsFrame).get()
        XCTAssertEqual(decoded.knownType, .symbolManifestGet)
        guard case .symbolManifestGet(let roundTripped) = decoded.outboundRequest else {
            XCTFail("Expected outbound symbolManifestGet request")
            return
        }
        XCTAssertEqual(roundTripped, withWorkspace)
    }

    func testSymbolManifestDataDecodingResilientDefaultsUnicodeAndErrors() throws {
        // 1. Completely empty object defaults every field safely
        let emptyDecoded = try JSONDecoder().decode(SymbolManifestDataPayload.self, from: Data("{}".utf8))
        XCTAssertTrue(emptyDecoded.ok)
        XCTAssertEqual(emptyDecoded.sessionId, "")
        XCTAssertEqual(emptyDecoded.source, "antigravity")
        XCTAssertEqual(emptyDecoded.engineSource, .antigravity)
        XCTAssertEqual(emptyDecoded.workspacePath, "")
        XCTAssertEqual(emptyDecoded.fetchedAt, 0)
        XCTAssertTrue(emptyDecoded.commands.isEmpty)
        XCTAssertTrue(emptyDecoded.skills.isEmpty)
        XCTAssertTrue(emptyDecoded.files.isEmpty)
        XCTAssertNil(emptyDecoded.error)

        // 2. Unicode workspace + CJK/emoji files + entries missing description
        let unicodeJSON = """
        {
          "v": 1,
          "type": "symbol.manifest.data",
          "reqId": "req-sym-uni",
          "ts": 1796375922000,
          "payload": {
            "ok": true,
            "sessionId": "sess-uni-01",
            "source": "dsh",
            "workspacePath": "D:/工作区/移动端 🚀/mobile-workspace",
            "fetchedAt": 1796375922000,
            "commands": [{"name": "swarm"}],
            "skills": [{"name": "ui-ux-pro-max", "description": "UI/UX 指南"}],
            "files": ["源码/入口.swift", "文档/说明 🚀.md"]
          }
        }
        """
        let decodedFrame = try ProtocolFrameDispatcher.decodeTextFrame(unicodeJSON).get()
        XCTAssertEqual(decodedFrame.knownType, .symbolManifestData)
        guard case .symbolManifestData(let payload) = decodedFrame.event else {
            XCTFail("Expected symbolManifestData event")
            return
        }
        XCTAssertTrue(payload.ok)
        XCTAssertEqual(payload.engineSource, .dsh)
        XCTAssertEqual(payload.workspacePath, "D:/工作区/移动端 🚀/mobile-workspace")
        XCTAssertEqual(payload.commands, [SymbolCommandEntry(name: "swarm", description: "")])
        XCTAssertEqual(payload.skills, [SymbolSkillEntry(name: "ui-ux-pro-max", description: "UI/UX 指南")])
        XCTAssertEqual(payload.files, ["源码/入口.swift", "文档/说明 🚀.md"])

        // 3. Error payload (ok: false)
        let errJSON = #"{"ok":false,"sessionId":"sess-err","source":"codex","error":"workspace_unavailable"}"#
        let errPayload = try JSONDecoder().decode(SymbolManifestDataPayload.self, from: Data(errJSON.utf8))
        XCTAssertFalse(errPayload.ok)
        XCTAssertEqual(errPayload.engineSource, .codex)
        XCTAssertEqual(errPayload.error, "workspace_unavailable")
        XCTAssertTrue(errPayload.commands.isEmpty)
        XCTAssertTrue(errPayload.skills.isEmpty)
        XCTAssertTrue(errPayload.files.isEmpty)
    }
}
