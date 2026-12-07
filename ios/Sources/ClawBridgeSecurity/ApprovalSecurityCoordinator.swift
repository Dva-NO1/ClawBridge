import Foundation
#if canImport(Combine)
import Combine
#endif
import ClawBridgeProtocol

/// Describes why the security modal (`ApprovalGateSheet`) is being presented.
public enum SecurityGatePurpose: Sendable, Equatable {
    case approveHighRisk(item: PendingApproval, forcedByBridgePinRequired: Bool)
    case rejectOperation(item: PendingApproval)
    case preSendWriteGate(summary: String)
}

/// Fine-grained interactive state inside `ActiveSecurityPrompt`.
public enum SecurityGateStepState: Sendable, Equatable {
    /// `hasPin == false`: User MUST set up a 4-6 digit security PIN first; Face ID / Touch ID is strictly hidden & forbidden.
    case setupPinRequired
    /// `hasPin == true` and Face ID / Touch ID is enabled & available; user can use biometrics or enter PIN directly.
    case awaitingBiometricOrPin(biometricKind: BiometricHardwareKind)
    /// `hasPin == true` and awaiting 4-6 digit PIN input (either directly or after seamless biometric fallback).
    case awaitingPinEntry(fallbackReason: BiometricFallbackReason?)
    /// `hasPin == false` on a `reject` action: explicit secondary confirmation dialog preventing stray taps while allowing emergency rejection.
    case confirmRejectSecondary
    /// Anti-brute-force cooldown active after consecutive invalid PIN attempts.
    case lockedOut(remainingSeconds: Int)
}

/// Complete observable model driving `ApprovalGateSheet` in `ClawBridgeUI`.
public struct ActiveSecurityPrompt: Sendable, Equatable, Identifiable {
    public var id: String { promptId }
    public let promptId: String
    public let purpose: SecurityGatePurpose
    public var step: SecurityGateStepState
    public var errorMessage: String?

    public init(
        promptId: String = UUID().uuidString.lowercased(),
        purpose: SecurityGatePurpose,
        step: SecurityGateStepState,
        errorMessage: String? = nil
    ) {
        self.promptId = promptId
        self.purpose = purpose
        self.step = step
        self.errorMessage = errorMessage
    }

    public var title: String {
        switch step {
        case .setupPinRequired:
            return "首次安全校验：请先设置 PIN"
        case .lockedOut:
            return "安全 PIN 暂时锁定"
        case .confirmRejectSecondary:
            return "二次确认：拒绝执行该操作？"
        case .awaitingBiometricOrPin, .awaitingPinEntry:
            switch purpose {
            case .approveHighRisk(_, let forced):
                return forced ? "桥端要求安全 PIN 验证" : "高风险操作审批确认"
            case .rejectOperation:
                return "确认拒绝操作"
            case .preSendWriteGate:
                return "发送指令安全校验"
            }
        }
    }

    public var subtitle: String {
        switch step {
        case .setupPinRequired:
            return "高风险与敏感操作必须以 4–6 位数字 PIN 为安全底线。请先设置您的安全 PIN 并立即继续："
        case .lockedOut(let remaining):
            return "连续多次输入错误，请在 \(remaining) 秒后再试。"
        case .confirmRejectSecondary:
            return "确认拒绝后，桌面桥将中止当前待批命令的执行。"
        case .awaitingBiometricOrPin(let kind):
            return "可使用 \(kind.displayName) 快捷验证，或直接输入 4–6 位安全 PIN："
        case .awaitingPinEntry(let fallbackReason):
            if let reason = fallbackReason {
                return reason.userFacingHint
            }
            switch purpose {
            case .approveHighRisk(_, let forced):
                return forced
                    ? "桌面桥拦截了未验 PIN 的高风险请求，请输入 4–6 位安全 PIN 重试："
                    : "即将批准高风险命令，请输入 4–6 位安全 PIN 完成校验："
            case .rejectOperation:
                return "请输入 4–6 位安全 PIN 确认拒绝该操作："
            case .preSendWriteGate(let summary):
                return summary.isEmpty ? "已开启发送前校验，请输入 4–6 位安全 PIN：" : summary
            }
        }
    }

    public var commandPreview: String? {
        switch purpose {
        case .approveHighRisk(let item, _), .rejectOperation(let item):
            return item.commandPreview.isEmpty ? nil : item.commandPreview
        case .preSendWriteGate(let summary):
            return summary.isEmpty ? nil : summary
        }
    }

    public var approvalItem: PendingApproval? {
        switch purpose {
        case .approveHighRisk(let item, _), .rejectOperation(let item):
            return item
        case .preSendWriteGate:
            return nil
        }
    }

    public var forcedByBridgePinRequired: Bool {
        if case .approveHighRisk(_, let forced) = purpose {
            return forced
        }
        return false
    }

    /// Strictly `true` ONLY when `hasPin == true` and state is `.awaitingBiometricOrPin`.
    public var showsBiometricButton: Bool {
        if case .awaitingBiometricOrPin = step {
            return true
        }
        return false
    }

    public var showsPinPad: Bool {
        switch step {
        case .setupPinRequired, .awaitingBiometricOrPin, .awaitingPinEntry:
            return true
        case .confirmRejectSecondary, .lockedOut:
            return false
        }
    }

    public var isSettingNewPin: Bool {
        step == .setupPinRequired
    }
}

/// Deep-link request recorded when tapping notification actions (`APPROVE_HIGH`, `REJECT_HIGH`, `REJECT_OPEN`).
public struct DeepLinkApprovalRequest: Sendable, Equatable {
    public let approvalId: String
    public let sessionId: String
    public let source: String
    public let riskLevel: RiskLevel
    public let requestedDecision: ApprovalDecision

    public init(
        approvalId: String,
        sessionId: String = "",
        source: String = "antigravity",
        riskLevel: RiskLevel,
        requestedDecision: ApprovalDecision
    ) {
        self.approvalId = approvalId
        self.sessionId = sessionId
        self.source = source
        self.riskLevel = riskLevel
        self.requestedDecision = requestedDecision
    }
}

/// Transient feedback banner emitted after approval execution or rejection.
public struct ApprovalFeedbackBanner: Sendable, Equatable {
    public let message: String
    public let isError: Bool
    public let seq: Int64

    public init(message: String, isError: Bool, seq: Int64) {
        self.message = message
        self.isError = isError
        self.seq = seq
    }
}

/// Result of attempting to dispatch `approval.respond`.
public enum ApprovalDispatchOutcome: Sendable, Equatable {
    case sent(ApprovalRespondPayload)
    case duplicateIgnored(approvalId: String)
    case expired(approvalId: String, expiresAtMs: Int64)
    case blockedRequiresSecurityGate(approvalId: String)
    case transportNotConnected(approvalId: String)
}

/// Central security state machine coordinating:
///   - Pending approval queue (`approval.list`, standalone `approval.pending`, and `event.notify(approval.pending)`)
///   - Non-downgradable fail-closed `RiskLevel` enforcement
///   - Mandatory 4-6 digit PIN baseline + `hasPin`-gated Face ID / Touch ID unlock with seamless fallback to PIN
///   - Reject secondary confirmation (PIN/Biometric gate if `hasPin == true`, explicit confirmation modal if `hasPin == false`)
///   - Optional pre-send PIN gate (`requirePinForSend`)
///   - Persistent 500-entry `resolved_approval_ids` idempotency ring & `pin_required` automatic re-prompt
@MainActor
public final class ApprovalSecurityCoordinator: ObservableObject {
    @Published public private(set) var pendingApprovals: [PendingApproval] = []
    @Published public private(set) var activePrompt: ActiveSecurityPrompt? = nil
    @Published public private(set) var deepLinkApprovalPrompt: DeepLinkApprovalRequest? = nil
    @Published public private(set) var lastFeedbackBanner: ApprovalFeedbackBanner? = nil

    public let pinManager: PinSecurityManager
    public let biometricService: BiometricAuthService
    public let resolvedStore: BoundedIdempotencyStore
    public let seenNotifyStore: BoundedIdempotencyStore?
    public let logger: SanitizedLocalLogger

    private let sendApprovalRespond: @MainActor (ApprovalRespondPayload) -> Bool
    private let nowMsProvider: @Sendable () -> Int64

    /// Tracks `approval.respond` commands currently awaiting `approval.ack` in this process session.
    /// Never replayed automatically on reconnect; reconciled against authoritative `approval.list`.
    private var inFlightApprovalIds: Set<String> = []
    /// Retains recently dispatched items until `approval.ack` arrives so `pin_required` can restore & re-prompt immediately.
    private var inFlightSnapshots: [String: PendingApproval] = [:]
    /// Sticky non-downgrade lock: once an `approvalId` is observed as `.high` risk from any frame, no subsequent
    /// companion frame, snapshot, or deep-link parameter can ever downgrade it to `.low`.
    private var observedHighRiskOrder: [String] = []
    private var observedHighRiskLookup: Set<String> = []
    private let maxStickyHighRiskEntries = 1_000
    /// Optional per-approval local expiration deadlines (`nowMs >= expiresAtMs` blocks dispatch with zero wire packets).
    private var approvalExpiresAtById: [String: Int64] = [:]
    private let defaultApprovalTTLMs: Int64?
    /// Tracks single-use `SecurityVerificationReceipt` IDs to prevent replay of a used receipt.
    private var consumedReceiptIds: Set<String> = []
    private var pendingPreSendCallbacks: [String: @MainActor () -> Void] = [:]
    private var feedbackSeq: Int64 = 0

    public init(
        pinManager: PinSecurityManager,
        biometricService: BiometricAuthService,
        resolvedStore: BoundedIdempotencyStore,
        seenNotifyStore: BoundedIdempotencyStore? = nil,
        logger: SanitizedLocalLogger,
        defaultApprovalTTLMs: Int64? = nil,
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        sendApprovalRespond: @escaping @MainActor (ApprovalRespondPayload) -> Bool
    ) {
        self.pinManager = pinManager
        self.biometricService = biometricService
        self.resolvedStore = resolvedStore
        self.seenNotifyStore = seenNotifyStore
        self.logger = logger
        self.defaultApprovalTTLMs = defaultApprovalTTLMs
        self.nowMsProvider = nowMsProvider
        self.sendApprovalRespond = sendApprovalRespond
    }

    // MARK: - Inbound Protocol Frame Ingestion

    /// Unified router for `ProtocolInboundEvent` from `ClawBridgeProtocol.ProtocolFrameDispatcher`.
    public func handleInboundProtocolEvent(_ event: ProtocolInboundEvent) {
        switch event {
        case .approvalList(let payload):
            ingestApprovalListPayload(payload)
        case .approvalPending(let item):
            ingestSingleApproval(item)
        case .eventNotify(let notify):
            ingestEventNotify(notify)
        case .approvalAck(let ack):
            handleApprovalAck(ack)
        case .desktopOffline(let offline):
            handleDesktopOffline(offline)
        default:
            break
        }
    }

    /// Restores any in-flight approval cards if Relay reports `desktop_offline` for `approval.respond`.
    public func handleDesktopOffline(_ payload: DesktopOfflinePayload) {
        guard payload.requestType == "approval.respond" || payload.requestType.isEmpty else { return }
        guard !inFlightApprovalIds.isEmpty else { return }
        let pendingIds = Array(inFlightApprovalIds)
        inFlightApprovalIds.removeAll()
        for aid in pendingIds {
            if let snap = inFlightSnapshots.removeValue(forKey: aid), !resolvedStore.contains(aid) {
                ingestSingleApproval(snap)
            }
        }
        emitBanner(payload.message.isEmpty ? "桌面桥当前不在线，审批未执行" : payload.message, isError: true)
    }

    /// Authoritative snapshot sync (`approval.list`).
    /// Filters out `resolved_approval_ids`, enforces fail-closed `RiskLevel`, and reconciles `inFlightApprovalIds`
    /// after network drops without replaying any mutations.
    public func ingestApprovalList(_ items: [PendingApproval]) {
        resolvedStore.reloadFromDisk()
        let serverIds = Set(items.map(\.approvalId).filter { !$0.isEmpty })

        // Reconcile any in-flight approvals that Bridge already executed & removed while phone was offline/switching networks
        let settledWhileOffline = inFlightApprovalIds.subtracting(serverIds)
        for settledId in settledWhileOffline {
            resolvedStore.insert(settledId)
            inFlightApprovalIds.remove(settledId)
            inFlightSnapshots.removeValue(forKey: settledId)
        }

        var normalizedList: [PendingApproval] = []
        var seenBatch: Set<String> = []
        for raw in items {
            let item = normalizeFailClosed(raw)
            guard !item.approvalId.isEmpty else { continue }
            guard seenBatch.insert(item.approvalId).inserted else { continue }
            guard !resolvedStore.contains(item.approvalId) else { continue }
            guard !inFlightApprovalIds.contains(item.approvalId) else { continue }
            normalizedList.append(item)
        }
        pendingApprovals = Array(normalizedList.prefix(50))
    }

    public func ingestApprovalListPayload(_ payload: ApprovalListPayload) {
        ingestApprovalList(payload.approvals)
    }

    /// Registers an explicit millisecond expiration boundary (`expiresAtMs`) for a pending `approvalId`.
    /// At `nowMs == expiresAtMs - 1` execution is still permitted; at `nowMs >= expiresAtMs` execution is hard-blocked.
    public func registerApprovalExpiry(approvalId: String, expiresAtMs: Int64) {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        approvalExpiresAtById[cleanId] = expiresAtMs
    }

    public func isApprovalExpired(_ approvalId: String) -> Bool {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expiresAtMs = approvalExpiresAtById[cleanId] else { return false }
        return nowMsProvider() >= expiresAtMs
    }

    /// Single-argument protocol witness matching `ClawBridgeCore.ApprovalEventForwarding` in Swift 5.9+.
    public func ingestSingleApproval(_ rawItem: PendingApproval) {
        ingestSingleApproval(rawItem, expiresAtMs: nil)
    }

    /// Ingests a standalone `approval.pending` frame (`notification-engine.mjs:347`), deduplicating against
    /// `resolved_approval_ids`, `inFlightApprovalIds`, and any companion `event.notify` already queued.
    public func ingestSingleApproval(_ rawItem: PendingApproval, expiresAtMs: Int64?) {
        let item = normalizeFailClosed(rawItem)
        guard !item.approvalId.isEmpty else { return }
        resolvedStore.reloadFromDisk()

        if let explicitDeadline = expiresAtMs {
            approvalExpiresAtById[item.approvalId] = explicitDeadline
        } else if approvalExpiresAtById[item.approvalId] == nil, let ttl = defaultApprovalTTLMs, ttl > 0 {
            let baseTs = item.ts > 0 ? item.ts : nowMsProvider()
            approvalExpiresAtById[item.approvalId] = baseTs + ttl
        }

        if let deadline = approvalExpiresAtById[item.approvalId], nowMsProvider() >= deadline {
            pendingApprovals.removeAll { $0.approvalId == item.approvalId }
            logger.info("ApprovalSec", "Dropped already-expired approval \(item.approvalId) (expiresAtMs=\(deadline))")
            return
        }

        if resolvedStore.contains(item.approvalId) || inFlightApprovalIds.contains(item.approvalId) {
            logger.info("ApprovalSec", "Ignored already-resolved or in-flight approval \(item.approvalId)")
            return
        }

        var updated: [PendingApproval] = [item]
        for existing in pendingApprovals where existing.approvalId != item.approvalId {
            // Never allow a duplicate frame to downgrade a previously observed `.high` risk level
            updated.append(existing)
        }
        if let prev = pendingApprovals.first(where: { $0.approvalId == item.approvalId }),
           prev.riskLevel == .high && item.riskLevel == .low {
            updated[0] = PendingApproval(
                approvalId: item.approvalId,
                sessionId: item.sessionId,
                source: item.source,
                project: item.project,
                title: item.title,
                commandPreview: item.commandPreview,
                riskLevel: .high,
                ts: item.ts
            )
        }
        pendingApprovals = Array(updated.prefix(50))
    }

    /// Ingests an `event.notify` frame; if `category == "approval.pending"`, extracts and deduplicates the pending approval.
    public func ingestEventNotify(_ notify: EventNotifyPayload) {
        if let notifyDedup = seenNotifyStore, !notify.notifyId.isEmpty {
            notifyDedup.reloadFromDisk()
            if notifyDedup.contains(notify.notifyId) {
                // Even if notification banner was already shown by Extension/BGTask, still ensure pending queue has unresolved item
            } else {
                notifyDedup.insert(notify.notifyId)
            }
        }

        guard isApprovalPendingCategory(notify.category),
              let rawApprovalId = notify.approvalId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawApprovalId.isEmpty else {
            return
        }

        let preview = (notify.commandPreview?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? notify.body

        let effectiveRisk = evaluateNotifyRisk(notify.riskLevel, commandPreview: preview)
        let candidate = PendingApproval(
            approvalId: rawApprovalId,
            sessionId: notify.sessionId,
            source: notify.source.isEmpty ? "antigravity" : notify.source,
            project: notify.project.isEmpty ? "Project" : notify.project,
            title: notify.title.isEmpty ? "待确认操作" : notify.title,
            commandPreview: preview,
            riskLevel: effectiveRisk,
            ts: notify.ts > 0 ? notify.ts : nowMsProvider()
        )
        ingestSingleApproval(candidate)
    }

    /// Handles `approval.ack` from Desktop Bridge, committing `resolved_approval_ids` on `ok == true`
    /// or immediately re-opening the PIN gate on `code == "pin_required"`.
    public func handleApprovalAck(_ ack: ApprovalAckPayload) {
        handleApprovalAck(
            ok: ack.ok,
            approvalId: ack.approvalId,
            sessionId: ack.sessionId,
            decision: extractDecisionWireString(ack.decision),
            code: ack.code,
            message: ack.message
        )
    }

    public func handleApprovalAck(
        ok: Bool,
        approvalId: String,
        sessionId: String? = nil,
        decision: String?,
        code: String?,
        message: String?
    ) {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        inFlightApprovalIds.remove(cleanId)
        let snapshot = inFlightSnapshots.removeValue(forKey: cleanId)

        if ok {
            if !cleanId.isEmpty {
                resolvedStore.insert(cleanId)
                pendingApprovals.removeAll { $0.approvalId == cleanId }
            }
            if activePrompt?.approvalItem?.approvalId == cleanId {
                activePrompt = nil
            }
            let bannerText = (decision == "reject") ? "已拒绝操作" : "已批准执行"
            emitBanner(bannerText, isError: false)
            logger.info("ApprovalSec", "Approval settled: id=\(cleanId) decision=\(decision ?? "unknown")")
            return
        }

        // Bridge rejected with `pin_required` -> DO NOT mark resolved; restore high-risk item & auto-open PIN gate!
        if code == "pin_required" {
            let recoveredItem: PendingApproval
            if let existing = pendingApprovals.first(where: { $0.approvalId == cleanId }) ?? snapshot {
                recoveredItem = PendingApproval(
                    approvalId: existing.approvalId,
                    sessionId: existing.sessionId.isEmpty ? (sessionId ?? "") : existing.sessionId,
                    source: existing.source,
                    project: existing.project,
                    title: existing.title,
                    commandPreview: existing.commandPreview,
                    riskLevel: .high,
                    ts: existing.ts
                )
            } else {
                recoveredItem = PendingApproval(
                    approvalId: cleanId,
                    sessionId: sessionId ?? "",
                    source: "antigravity",
                    project: "Project",
                    title: "高风险操作待确认",
                    commandPreview: message ?? "高风险命令需完成安全 PIN 校验",
                    riskLevel: .high,
                    ts: nowMsProvider()
                )
            }
            ingestSingleApproval(recoveredItem)
            presentPrompt(
                for: .approveHighRisk(item: recoveredItem, forcedByBridgePinRequired: true),
                preferBiometricsIfAvailable: true,
                initialError: message
            )
            emitBanner(message ?? "高风险操作必须在 App 内完成 PIN 校验后方可批准", isError: true)
            logger.warn("ApprovalSec", "Bridge returned pin_required for \(cleanId); re-prompting PIN gate")
            return
        }

        // Other failure (e.g. expired or bridge error): restore to pending list if snapshot exists and notify user
        if let snapshot = snapshot, !resolvedStore.contains(cleanId) {
            ingestSingleApproval(snapshot)
        }
        emitBanner(message ?? "审批操作未通过", isError: true)
    }

    // MARK: - User & Notification Approval Entrypoints

    /// Triggered when user taps "批准" on an approval card in `HomeDashboardView` or `SessionDetailView`.
    public func requestApprove(_ approvalId: String) {
        guard let item = findPendingApproval(approvalId) else { return }
        if let deadline = approvalExpiresAtById[item.approvalId], nowMsProvider() >= deadline {
            _ = rejectExpiredApprovalLocally(approvalId: item.approvalId, expiresAtMs: deadline)
            return
        }
        if item.riskLevel == .low {
            _ = dispatchApprovalRespondInternal(
                approvalId: item.approvalId,
                sessionId: item.sessionId,
                riskLevel: .low,
                decision: .approve,
                receipt: nil,
                itemSnapshot: item
            )
        } else {
            presentPrompt(
                for: .approveHighRisk(item: item, forcedByBridgePinRequired: false),
                preferBiometricsIfAvailable: true
            )
        }
    }

    /// Triggered when user taps "拒绝" on an approval card (enforces secondary confirmation).
    /// - When `hasPin == true` or `isPinStoreCorrupted`: verifies/recovers via security gate (`pinVerified: true`).
    /// - When genuinely unconfigured (`hasPin == false`): presents explicit secondary confirmation dialog (`confirmRejectSecondary`).
    public func requestReject(_ approvalId: String) {
        guard let item = findPendingApproval(approvalId) else { return }
        if let deadline = approvalExpiresAtById[item.approvalId], nowMsProvider() >= deadline {
            _ = rejectExpiredApprovalLocally(approvalId: item.approvalId, expiresAtMs: deadline)
            return
        }
        if pinManager.hasPin || pinManager.isPinStoreCorrupted {
            presentPrompt(
                for: .rejectOperation(item: item),
                preferBiometricsIfAvailable: true
            )
        } else {
            activePrompt = ActiveSecurityPrompt(
                purpose: .rejectOperation(item: item),
                step: .confirmRejectSecondary
            )
        }
    }

    /// Handles deep-links from iOS Notification actions (`APPROVE_HIGH`, `REJECT_HIGH`, `REJECT_OPEN`) or Siri `AppIntents`.
    /// High-risk approvals NEVER execute directly here — they always open the in-App security gate.
    public func handleNotificationDeepLink(
        approvalId: String,
        riskLevelRaw: String,
        requestedAction: String,
        sessionId: String = "",
        source: String = "antigravity",
        title: String = "待确认操作",
        commandPreview: String = ""
    ) {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        resolvedStore.reloadFromDisk()
        guard !resolvedStore.contains(cleanId) else {
            emitBanner("该审批事项已处理完毕", isError: false)
            return
        }

        let decision: ApprovalDecision = (requestedAction.lowercased() == "reject") ? .reject : .approve
        let effectiveRisk: RiskLevel
        if let known = findPendingApproval(cleanId) {
            effectiveRisk = (known.riskLevel == .high)
                ? .high
                : RiskLevel.evaluateFailClosed(raw: riskLevelRaw, commandPreview: known.commandPreview)
        } else {
            // Fail-closed: if not yet in memory and command preview is empty on high-risk deep-link, default to `.high`
            effectiveRisk = (riskLevelRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "low" && decision == .approve && !commandPreview.isEmpty)
                ? .low
                : (riskLevelRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "low" && decision == .reject) ? .low : .high
        }

        deepLinkApprovalPrompt = DeepLinkApprovalRequest(
            approvalId: cleanId,
            sessionId: sessionId,
            source: source,
            riskLevel: effectiveRisk,
            requestedDecision: decision
        )

        let targetItem = findPendingApproval(cleanId) ?? PendingApproval(
            approvalId: cleanId,
            sessionId: sessionId,
            source: source,
            project: source.uppercased(),
            title: title,
            commandPreview: commandPreview,
            riskLevel: effectiveRisk,
            ts: nowMsProvider()
        )
        ingestSingleApproval(targetItem)

        switch decision {
        case .approve:
            if targetItem.riskLevel == .low {
                _ = dispatchApprovalRespondInternal(
                    approvalId: targetItem.approvalId,
                    sessionId: targetItem.sessionId,
                    riskLevel: .low,
                    decision: .approve,
                    receipt: nil,
                    itemSnapshot: targetItem
                )
            } else {
                presentPrompt(
                    for: .approveHighRisk(item: targetItem, forcedByBridgePinRequired: false),
                    preferBiometricsIfAvailable: true
                )
            }
        case .reject:
            requestReject(targetItem.approvalId)
        }
    }

    /// Background quick-approve entrypoint exclusively for `UNNotificationAction` `APPROVE_LOW` (`ClawBridgePlatform`).
    /// Hard-blocks any item known to be `.high` risk or already in `resolved_approval_ids`.
    public func executeLowRiskQuickApproveFromBackground(approvalId: String, sessionId: String) -> Bool {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }

        resolvedStore.reloadFromDisk()
        guard !resolvedStore.contains(cleanId), !inFlightApprovalIds.contains(cleanId) else {
            logger.info("ApprovalSec", "Skipped duplicate background low-risk approve for \(cleanId)")
            return false
        }

        if let known = findPendingApproval(cleanId), known.riskLevel == .high {
            logger.warn("ApprovalSec", "Blocked background quick-approve attempt on HIGH-RISK approval \(cleanId)!")
            return false
        }
        if observedHighRiskLookup.contains(cleanId) {
            logger.warn("ApprovalSec", "Blocked background quick-approve via sticky HIGH-RISK lock for \(cleanId)!")
            return false
        }

        let outcome = dispatchApprovalRespondInternal(
            approvalId: cleanId,
            sessionId: sessionId,
            riskLevel: .low,
            decision: .approve,
            receipt: nil,
            itemSnapshot: findPendingApproval(cleanId)
        )
        if case .sent = outcome {
            return true
        }
        return false
    }

    /// Direct typed dispatch method requiring a genuine `SecurityVerificationReceipt` whenever `riskLevel == .high && decision == .approve`.
    @discardableResult
    public func respondApproval(
        approvalId: String,
        sessionId: String,
        decision: ApprovalDecision,
        receipt: SecurityVerificationReceipt?
    ) -> ApprovalDispatchOutcome {
        let existing = findPendingApproval(approvalId)
        let effectiveRisk = existing?.riskLevel ?? .high
        return dispatchApprovalRespondInternal(
            approvalId: approvalId,
            sessionId: sessionId.isEmpty ? (existing?.sessionId ?? "") : sessionId,
            riskLevel: effectiveRisk,
            decision: decision,
            receipt: receipt,
            itemSnapshot: existing
        )
    }

    /// Optional PIN / Face ID gate before outgoing `chat.send`, `quick.command`, or `upload.complete(deliverToChat: true)`.
    public func gateOutgoingSend(
        requirePinForSend: Bool,
        summary: String,
        onAuthorized: @escaping @MainActor () -> Void
    ) {
        guard requirePinForSend else {
            onAuthorized()
            return
        }
        let prompt = buildInitialPrompt(
            for: .preSendWriteGate(summary: summary),
            preferBiometricsIfAvailable: true
        )
        pendingPreSendCallbacks[prompt.promptId] = onAuthorized
        activePrompt = prompt
    }

    // MARK: - Sheet Interactive Actions (`ApprovalGateSheet`)

    /// Invokes Face ID / Touch ID for the currently presented `activePrompt`.
    /// Enforces `hasPin == true` and seamlessly transitions in-place to `.awaitingPinEntry` on cancel/failure/lockout.
    public func triggerBiometricInActivePrompt() async {
        guard let current = activePrompt else { return }

        guard pinManager.hasPin else {
            var updated = current
            updated.step = .setupPinRequired
            updated.errorMessage = "未设置安全 PIN 前严禁使用生物识别，请先设置 4–6 位数字 PIN"
            activePrompt = updated
            return
        }

        let reason: String
        switch current.purpose {
        case .approveHighRisk:
            reason = "验证身份以批准高风险命令执行"
        case .rejectOperation:
            reason = "验证身份以确认拒绝该操作"
        case .preSendWriteGate:
            reason = "验证身份以向桌面会话发送指令"
        }

        let outcome = await biometricService.authenticateForSecurityGate(reason: reason)
        // Ensure the same prompt is still active after suspension
        guard let latest = activePrompt, latest.promptId == current.promptId else { return }

        switch outcome {
        case .authenticated(let receipt):
            completeVerifiedPrompt(latest, receipt: receipt)

        case .requiresPinSetupFirst:
            var updated = latest
            updated.step = .setupPinRequired
            updated.errorMessage = "请先设置 4–6 位数字安全 PIN"
            activePrompt = updated

        case .fallbackToPin(let fallbackReason):
            var updated = latest
            updated.step = .awaitingPinEntry(fallbackReason: fallbackReason)
            updated.errorMessage = nil
            activePrompt = updated
            logger.info("ApprovalSec", "Biometric fallback to PIN: \(fallbackReason.rawValue)")
        }
    }

    /// Submits a 4-6 digit PIN inside `activePrompt` (handles both initial PIN setup when `hasPin == false` and verification when `hasPin == true`).
    public func submitPinInActivePrompt(_ rawPin: String) {
        guard var current = activePrompt else { return }
        let trimmed = rawPin.trimmingCharacters(in: .whitespacesAndNewlines)

        if pinManager.isPinStoreCorrupted {
            do {
                let receipt = try pinManager.recoverCorruptedPinStoreBySettingNewPin(trimmed)
                _ = biometricService.rebindCurrentBiometricDomainState(using: receipt)
                completeVerifiedPrompt(current, receipt: receipt)
            } catch {
                current.step = .setupPinRequired
                current.errorMessage = error.localizedDescription
                activePrompt = current
            }
            return
        }

        if !pinManager.hasPin || current.step == .setupPinRequired {
            do {
                let receipt = try pinManager.setupInitialPin(trimmed)
                _ = biometricService.rebindCurrentBiometricDomainState(using: receipt)
                completeVerifiedPrompt(current, receipt: receipt)
            } catch {
                current.step = .setupPinRequired
                current.errorMessage = error.localizedDescription
                activePrompt = current
            }
            return
        }

        let verifyResult = pinManager.verifyPin(trimmed)
        switch verifyResult {
        case .verified(let receipt):
            _ = biometricService.rebindCurrentBiometricDomainState(using: receipt)
            completeVerifiedPrompt(current, receipt: receipt)

        case .notConfigured:
            current.step = .setupPinRequired
            current.errorMessage = "尚未设置安全 PIN，请先设置 4–6 位数字 PIN"
            activePrompt = current

        case .corruptedStorage:
            current.step = .setupPinRequired
            current.errorMessage = "检测到安全 PIN 存储校验异常，请重新设置 4–6 位数字 PIN 完成自愈修复"
            activePrompt = current

        case .invalidFormat:
            current.errorMessage = "请输入 4–6 位纯数字 PIN"
            activePrompt = current

        case .invalidPin(let remaining):
            if case .awaitingBiometricOrPin = current.step {
                current.step = .awaitingPinEntry(fallbackReason: nil)
            }
            current.errorMessage = "PIN 校验错误，还可重试 \(remaining) 次"
            activePrompt = current

        case .lockedOut(let remainingSeconds):
            current.step = .lockedOut(remainingSeconds: remainingSeconds)
            current.errorMessage = "错误次数过多，请等待 \(remainingSeconds) 秒后重试"
            activePrompt = current
        }
    }

    /// Confirms secondary rejection dialog when `hasPin == false`.
    public func confirmSecondaryRejectWithoutPin() {
        guard let current = activePrompt,
              case .rejectOperation(let item) = current.purpose,
              current.step == .confirmRejectSecondary else {
            return
        }
        activePrompt = nil
        _ = dispatchApprovalRespondInternal(
            approvalId: item.approvalId,
            sessionId: item.sessionId,
            riskLevel: item.riskLevel,
            decision: .reject,
            receipt: nil,
            itemSnapshot: item
        )
    }

    /// Refreshes lockout countdown state on the active prompt (if locked out and cooldown expired, transitions back to `.awaitingPinEntry`).
    public func refreshActivePromptLockoutState() {
        guard var current = activePrompt, case .lockedOut = current.step else { return }
        let rem = pinManager.remainingLockoutSeconds()
        if rem > 0 {
            current.step = .lockedOut(remainingSeconds: rem)
        } else {
            current.step = .awaitingPinEntry(fallbackReason: nil)
            current.errorMessage = nil
        }
        activePrompt = current
    }

    public func dismissActivePrompt() {
        if let pid = activePrompt?.promptId {
            pendingPreSendCallbacks.removeValue(forKey: pid)
        }
        activePrompt = nil
    }

    public func clearDeepLinkApprovalPrompt() {
        deepLinkApprovalPrompt = nil
    }

    public func clearFeedbackBanner() {
        lastFeedbackBanner = nil
    }

    // MARK: - Private State Machine Mechanics

    private func presentPrompt(
        for purpose: SecurityGatePurpose,
        preferBiometricsIfAvailable: Bool,
        initialError: String? = nil
    ) {
        var prompt = buildInitialPrompt(for: purpose, preferBiometricsIfAvailable: preferBiometricsIfAvailable)
        if let err = initialError, !err.isEmpty {
            prompt.errorMessage = err
        }
        activePrompt = prompt
    }

    private func buildInitialPrompt(
        for purpose: SecurityGatePurpose,
        preferBiometricsIfAvailable: Bool
    ) -> ActiveSecurityPrompt {
        if pinManager.isPinStoreCorrupted {
            return ActiveSecurityPrompt(
                purpose: purpose,
                step: .setupPinRequired,
                errorMessage: "检测到本地安全 PIN 存储记录损坏，请重新设置 4–6 位数字 PIN 修复后继续"
            )
        }

        guard pinManager.hasPin else {
            return ActiveSecurityPrompt(purpose: purpose, step: .setupPinRequired)
        }

        let lockRem = pinManager.remainingLockoutSeconds()
        if lockRem > 0 {
            return ActiveSecurityPrompt(purpose: purpose, step: .lockedOut(remainingSeconds: lockRem))
        }

        if biometricService.isDomainStateTamperedOrPendingPinRebind {
            return ActiveSecurityPrompt(
                purpose: purpose,
                step: .awaitingPinEntry(fallbackReason: .biometryEnrollmentChanged)
            )
        }

        if preferBiometricsIfAvailable && biometricService.canUseBiometricsNow {
            let kind = biometricService.biometricType
            return ActiveSecurityPrompt(
                purpose: purpose,
                step: .awaitingBiometricOrPin(biometricKind: kind == .none ? .faceID : kind)
            )
        }

        return ActiveSecurityPrompt(
            purpose: purpose,
            step: .awaitingPinEntry(fallbackReason: nil)
        )
    }

    private func completeVerifiedPrompt(_ prompt: ActiveSecurityPrompt, receipt: SecurityVerificationReceipt) {
        activePrompt = nil
        switch prompt.purpose {
        case .approveHighRisk(let item, _):
            _ = dispatchApprovalRespondInternal(
                approvalId: item.approvalId,
                sessionId: item.sessionId,
                riskLevel: .high,
                decision: .approve,
                receipt: receipt,
                itemSnapshot: item
            )

        case .rejectOperation(let item):
            _ = dispatchApprovalRespondInternal(
                approvalId: item.approvalId,
                sessionId: item.sessionId,
                riskLevel: item.riskLevel,
                decision: .reject,
                receipt: receipt,
                itemSnapshot: item
            )

        case .preSendWriteGate:
            if let callback = pendingPreSendCallbacks.removeValue(forKey: prompt.promptId) {
                callback()
            }
        }
    }

    private func rejectExpiredApprovalLocally(approvalId: String, expiresAtMs: Int64) -> ApprovalDispatchOutcome {
        pendingApprovals.removeAll { $0.approvalId == approvalId }
        if activePrompt?.approvalItem?.approvalId == approvalId {
            activePrompt = nil
        }
        emitBanner("该审批请求已过期失效，已安全拦截未发送", isError: true)
        logger.warn("ApprovalSec", "Blocked expired approval \(approvalId) at nowMs>=\(expiresAtMs)")
        return .expired(approvalId: approvalId, expiresAtMs: expiresAtMs)
    }

    private func dispatchApprovalRespondInternal(
        approvalId: String,
        sessionId: String,
        riskLevel: RiskLevel,
        decision: ApprovalDecision,
        receipt: SecurityVerificationReceipt?,
        itemSnapshot: PendingApproval?
    ) -> ApprovalDispatchOutcome {
        let cleanId = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            return .duplicateIgnored(approvalId: "")
        }

        let nowMs = nowMsProvider()
        if let deadline = approvalExpiresAtById[cleanId], nowMs >= deadline {
            return rejectExpiredApprovalLocally(approvalId: cleanId, expiresAtMs: deadline)
        }

        resolvedStore.reloadFromDisk()
        if resolvedStore.contains(cleanId) || inFlightApprovalIds.contains(cleanId) {
            logger.info("ApprovalSec", "Dropped duplicate approval.respond for \(cleanId)")
            return .duplicateIgnored(approvalId: cleanId)
        }

        let effectiveRisk: RiskLevel = observedHighRiskLookup.contains(cleanId) ? .high : riskLevel

        // Validate receipt freshness & single-use integrity if provided
        let validReceipt: SecurityVerificationReceipt?
        if let candidateReceipt = receipt {
            if candidateReceipt.isExpired(at: nowMs) || consumedReceiptIds.contains(candidateReceipt.receiptId) {
                validReceipt = nil
                logger.warn("ApprovalSec", "Rejected expired or replayed SecurityVerificationReceipt for \(cleanId)")
            } else {
                validReceipt = candidateReceipt
            }
        } else {
            validReceipt = nil
        }

        // IRON LAW ENFORCEMENT: High-risk approve MUST carry a fresh, unconsumed `SecurityVerificationReceipt` AND `pinManager.hasPin == true`!
        if effectiveRisk == .high && decision == .approve {
            guard validReceipt != nil, pinManager.hasPin, !pinManager.isPinStoreCorrupted else {
                logger.warn("ApprovalSec", "Blocked unverified high-risk approve for \(cleanId)")
                if let item = itemSnapshot ?? findPendingApproval(cleanId) {
                    presentPrompt(
                        for: .approveHighRisk(item: item, forcedByBridgePinRequired: false),
                        preferBiometricsIfAvailable: true
                    )
                }
                return .blockedRequiresSecurityGate(approvalId: cleanId)
            }
        }

        if let used = validReceipt {
            consumedReceiptIds.insert(used.receiptId)
        }

        let pinVerifiedFlag = (validReceipt != nil && pinManager.hasPin && !pinManager.isPinStoreCorrupted)
        let command = ApprovalRespondPayload(
            approvalId: cleanId,
            sessionId: sessionId,
            decision: decision,
            pinVerified: pinVerifiedFlag
        )

        inFlightApprovalIds.insert(cleanId)
        if let snap = itemSnapshot {
            inFlightSnapshots[cleanId] = snap
        }

        let sent = sendApprovalRespond(command)
        if !sent {
            inFlightApprovalIds.remove(cleanId)
            inFlightSnapshots.removeValue(forKey: cleanId)
            emitBanner("连接中断，审批发送失败", isError: true)
            return .transportNotConnected(approvalId: cleanId)
        }

        pendingApprovals.removeAll { $0.approvalId == cleanId }
        logger.info("ApprovalSec", "Dispatched approval.respond id=\(cleanId) decision=\(decision.rawValue) pinVerified=\(pinVerifiedFlag)")
        return .sent(command)
    }

    private func findPendingApproval(_ approvalId: String) -> PendingApproval? {
        let clean = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        return pendingApprovals.first { $0.approvalId == clean }
    }

    private func recordStickyHighRisk(_ approvalId: String) {
        let clean = approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        guard observedHighRiskLookup.insert(clean).inserted else { return }
        observedHighRiskOrder.append(clean)
        if observedHighRiskOrder.count > maxStickyHighRiskEntries {
            let evicted = observedHighRiskOrder.removeFirst()
            observedHighRiskLookup.remove(evicted)
        }
    }

    private func normalizeFailClosed(_ item: PendingApproval) -> PendingApproval {
        let cleanId = item.approvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        let enforcedRisk: RiskLevel
        if item.riskLevel == .high || observedHighRiskLookup.contains(cleanId) {
            enforcedRisk = .high
        } else {
            enforcedRisk = RiskLevel.evaluateFailClosed(
                raw: item.riskLevel.rawValue,
                commandPreview: item.commandPreview
            )
        }
        if enforcedRisk == .high {
            recordStickyHighRisk(cleanId)
        }
        guard enforcedRisk != item.riskLevel else { return item }
        return PendingApproval(
            approvalId: item.approvalId,
            sessionId: item.sessionId,
            source: item.source,
            project: item.project,
            title: item.title,
            commandPreview: item.commandPreview,
            riskLevel: enforcedRisk,
            ts: item.ts,
            createdAt: item.createdAt
        )
    }

    private func emitBanner(_ text: String, isError: Bool) {
        feedbackSeq += 1
        lastFeedbackBanner = ApprovalFeedbackBanner(message: text, isError: isError, seq: feedbackSeq)
    }

    // Overloaded type adapters for seamless compatibility with `ClawBridgeProtocol` field types
    private func isApprovalPendingCategory(_ category: String) -> Bool {
        category.trimmingCharacters(in: .whitespacesAndNewlines) == "approval.pending"
    }

    private func isApprovalPendingCategory(_ category: NotifyCategory) -> Bool {
        category == .approvalPending
    }

    private func evaluateNotifyRisk(_ risk: RiskLevel?, commandPreview: String?) -> RiskLevel {
        guard let risk = risk else { return .high }
        return RiskLevel.evaluateFailClosed(raw: risk.rawValue, commandPreview: commandPreview)
    }

    private func evaluateNotifyRisk(_ risk: String?, commandPreview: String?) -> RiskLevel {
        RiskLevel.evaluateFailClosed(raw: risk, commandPreview: commandPreview)
    }

    private func extractDecisionWireString(_ decision: String?) -> String? {
        decision
    }

    private func extractDecisionWireString(_ decision: ApprovalDecision?) -> String? {
        decision?.rawValue
    }
}

/// Alignment Spec §6 alias.
public typealias ApprovalCoordinator = ApprovalSecurityCoordinator
