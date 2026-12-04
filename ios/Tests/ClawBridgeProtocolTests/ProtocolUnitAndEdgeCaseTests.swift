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
}
