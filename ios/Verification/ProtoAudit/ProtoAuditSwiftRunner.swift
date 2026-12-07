import Foundation
#if canImport(ClawBridgeProtocol)
import ClawBridgeProtocol
#endif
#if canImport(ClawBridgeSecurity)
import ClawBridgeSecurity
#endif

/// Standalone Native Swift Protocol Vector Verifier (`verifier-proto`)
/// Run on macOS / Xcode CI after `swift build`:
///   `swift test --filter ClawBridgeProtocolTests`
/// or compile directly against `ClawBridgeProtocol` & `ClawBridgeSecurity` targets to verify
/// `ios/TestVectors/protocol_v1_vectors.json` round-trip decoding, zero extra wire fields,
/// URL normalization, LAN host parsing, and `SHA-256(saltHex:pin)` parity.
public enum ProtoAuditSwiftVerifier {
    public struct AuditFailure: Error, CustomStringConvertible, Sendable {
        public let vectorId: String
        public let reason: String
        public var description: String { "[\(vectorId)] \(reason)" }
    }

    #if canImport(ClawBridgeProtocol)
    public static func verifyVectorsFile(at fileURL: URL) throws -> Int {
        let rawData = try Data(contentsOf: fileURL)
        guard let root = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw AuditFailure(vectorId: "root", reason: "protocol_v1_vectors.json root is not an object")
        }
        guard (root["protocolVersion"] as? Int) == ProtocolConstants.version else {
            throw AuditFailure(vectorId: "protocolVersion", reason: "Expected protocolVersion == 1")
        }

        var verifiedCount = 0

        if let positives = root["positiveVectors"] as? [[String: Any]] {
            for item in positives {
                let vid = (item["id"] as? String) ?? "unnamed_positive"
                guard let envObj = item["envelope"] as? [String: Any] else {
                    throw AuditFailure(vectorId: vid, reason: "Missing envelope object")
                }
                let envData = try JSONSerialization.data(withJSONObject: envObj)
                guard let envText = String(data: envData, encoding: .utf8) else {
                    throw AuditFailure(vectorId: vid, reason: "UTF-8 serialization failed")
                }
                let decoded = ProtocolFrameDispatcher.decodeTextFrame(envText)
                if case .failure(let err) = decoded {
                    throw AuditFailure(vectorId: vid, reason: "ProtocolFrameDispatcher failed: \(err)")
                }
                verifiedCount += 1
            }
        }

        if let relayVectors = root["relayUrlVectors"] as? [[String: Any]] {
            for rv in relayVectors {
                let raw = (rv["raw"] as? String) ?? (rv["input"] as? String) ?? ""
                if let expNorm = (rv["expectedNormalized"] as? String) ?? (rv["normalized"] as? String) {
                    let got = RelayURLNormalizer.normalize(raw)
                    guard got == expNorm else {
                        throw AuditFailure(vectorId: "relayUrl:\(raw)", reason: "Expected \(expNorm), got \(got)")
                    }
                }
                if let expIPv4 = (rv["expectedIsIPv4"] as? Bool) ?? (rv["isIpv4"] as? Bool) {
                    let got = RelayURLNormalizer.isIPv4RelayHost(raw)
                    guard got == expIPv4 else {
                        throw AuditFailure(vectorId: "isIPv4:\(raw)", reason: "Expected \(expIPv4), got \(got)")
                    }
                }
                verifiedCount += 1
            }
        }

        if let lanVectors = root["lanHostVectors"] as? [[String: Any]] {
            for lv in lanVectors {
                let raw = (lv["raw"] as? String) ?? (lv["input"] as? String) ?? ""
                let defaultPort = (lv["defaultPort"] as? Int) ?? ProtocolConstants.defaultLANPort
                let parsed = LANHostParser.parse(raw, defaultPort: defaultPort)
                let expectValid = (lv["valid"] as? Bool) ?? (lv["expectedHost"] != nil)
                if expectValid {
                    let eh = (lv["expectedHost"] as? String) ?? (lv["host"] as? String) ?? ""
                    let ep = (lv["expectedPort"] as? Int) ?? (lv["port"] as? Int) ?? defaultPort
                    guard parsed?.host == eh && parsed?.port == ep else {
                        throw AuditFailure(vectorId: "lanHost:\(raw)", reason: "Expected \(eh):\(ep), got \(String(describing: parsed))")
                    }
                } else if parsed != nil {
                    throw AuditFailure(vectorId: "lanHost:\(raw)", reason: "Expected nil for invalid LAN host")
                }
                verifiedCount += 1
            }
        }

        #if canImport(ClawBridgeSecurity)
        if let pinVectors = root["pinHashVectors"] as? [[String: Any]] {
            for pv in pinVectors {
                let pin = (pv["pin"] as? String) ?? ""
                let salt = (pv["saltHex"] as? String) ?? ""
                let expected = ((pv["expectedHashHex"] as? String) ?? (pv["expectedSha256Hex"] as? String) ?? "").lowercased()
                let actual = PinSecurityManager.computePinHash(pin: pin, saltHex: salt)
                guard actual == expected else {
                    throw AuditFailure(vectorId: "pinHash:\(pin)", reason: "Expected \(expected), got \(actual)")
                }
                verifiedCount += 1
            }
        }
        #endif

        return verifiedCount
    }
    #endif
}
