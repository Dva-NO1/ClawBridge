import Foundation

// MARK: - 256 KB Chunk Transfer Boundary Math (`MonitorRepository.kt:675-693` & `session-service.mjs:570` 1:1)

public enum ProtocolChunkUploadError: String, Error, Codable, Sendable, Equatable {
    case emptyFile = "empty_file"
    case exceedsMaxUploadBytes = "exceeds_64mb_limit"
}

public struct ProtocolChunkPlan: Codable, Sendable, Equatable {
    public let sizeBytes: Int64
    public let chunkRawBytes: Int
    public let totalChunks: Int
    public let firstChunkBytes: Int
    public let lastChunkBytes: Int

    public init(
        sizeBytes: Int64,
        chunkRawBytes: Int = ProtocolConstants.chunkRawBytes,
        totalChunks: Int,
        firstChunkBytes: Int,
        lastChunkBytes: Int
    ) {
        self.sizeBytes = sizeBytes
        self.chunkRawBytes = chunkRawBytes
        self.totalChunks = totalChunks
        self.firstChunkBytes = firstChunkBytes
        self.lastChunkBytes = lastChunkBytes
    }
}

public enum ProtocolChunkMath {
    /// Evaluates mobile-to-desktop chunked upload eligibility and exact `256 KB` slice boundaries.
    /// - Rejects `<= 0` bytes (`empty_file`) and `> 64 MB` (`exceeds_64mb_limit`).
    public static func evaluateUpload(
        sizeBytes: Int64,
        chunkRawBytes: Int = ProtocolConstants.chunkRawBytes,
        maxUploadBytes: Int64 = Int64(ProtocolConstants.maxUploadBytes)
    ) -> Result<ProtocolChunkPlan, ProtocolChunkUploadError> {
        if sizeBytes <= 0 {
            return .failure(.emptyFile)
        }
        if sizeBytes > maxUploadBytes {
            return .failure(.exceedsMaxUploadBytes)
        }
        let chunk64 = Int64(max(1, chunkRawBytes))
        let total = Int((sizeBytes + chunk64 - 1) / chunk64)
        let firstLen = Int(min(sizeBytes, chunk64))
        let remainder = Int(sizeBytes % chunk64)
        let lastLen = remainder == 0 ? Int(chunk64) : remainder
        return .success(
            ProtocolChunkPlan(
                sizeBytes: sizeBytes,
                chunkRawBytes: chunkRawBytes,
                totalChunks: max(1, total),
                firstChunkBytes: firstLen,
                lastChunkBytes: lastLen
            )
        )
    }

    /// Computes desktop-to-mobile download `totalChunks` (`Math.max(1, Math.ceil(len / 262144))` in `session-service.mjs:570`).
    public static func downloadTotalChunks(
        sizeBytes: Int64,
        chunkRawBytes: Int = ProtocolConstants.chunkRawBytes
    ) -> Int {
        if sizeBytes <= 0 { return 1 }
        let chunk64 = Int64(max(1, chunkRawBytes))
        return max(1, Int((sizeBytes + chunk64 - 1) / chunk64))
    }
}

// MARK: - Smart Auto-Network Switching Pure Policy (`RelaySocketClient.kt:decideAutoNetworkAction` 1:1)

public enum ProtocolBearerKind: String, Codable, Sendable, Equatable, CaseIterable {
    case wifi = "WIFI"
    case ethernet = "ETHERNET"
    case cellular = "CELLULAR"
    case none = "NONE"
    case other = "OTHER"

    public var isLocalLanCapable: Bool {
        self == .wifi || self == .ethernet
    }
}

public enum ProtocolAutoSwitchDecisionKind: String, Codable, Sendable, Equatable {
    case keepCurrent = "KeepCurrent"
    case switchToLanAutoProbe = "SwitchToLanAutoProbe"
    case switchToWan = "SwitchToWan"
}

public struct ProtocolAutoSwitchEvaluation: Codable, Sendable, Equatable {
    public let action: ProtocolAutoSwitchDecisionKind
    public let hint: String?

    public init(action: ProtocolAutoSwitchDecisionKind, hint: String? = nil) {
        self.action = action
        self.hint = hint
    }
}

public enum ProtocolAutoNetworkPolicy {
    /// Deterministic state-machine specification matching Android `decideAutoNetworkAction` 1:1.
    public static func decide(
        bearerKind: ProtocolBearerKind,
        networkKey: String,
        displayLabel: String = "Wi-Fi",
        currentMode: ConnectionMode,
        autoNetworkSwitchEnabled: Bool,
        isWanConfiguredOrPaired: Bool,
        manualOverrideNetworkKey: String?,
        autoProbeFailedNetworkKey: String?
    ) -> ProtocolAutoSwitchEvaluation {
        if !autoNetworkSwitchEnabled {
            return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
        }
        if let manualKey = manualOverrideNetworkKey, manualKey == networkKey {
            return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
        }

        if bearerKind.isLocalLanCapable {
            if let failedKey = autoProbeFailedNetworkKey, failedKey == networkKey {
                return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
            }
            if currentMode != .lan {
                return ProtocolAutoSwitchEvaluation(
                    action: .switchToLanAutoProbe,
                    hint: "检测到 \(displayLabel)，已自动切换为内网直连..."
                )
            }
            return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
        }

        if bearerKind == .cellular {
            if currentMode != .wan && isWanConfiguredOrPaired {
                return ProtocolAutoSwitchEvaluation(
                    action: .switchToWan,
                    hint: "检测到 5G/4G 移动网络，已自动切换为外网中继"
                )
            }
            return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
        }

        return ProtocolAutoSwitchEvaluation(action: .keepCurrent)
    }
}
