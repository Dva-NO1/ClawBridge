import Foundation
import UserNotifications
import ClawBridgeProtocol
import ClawBridgePlatform

/// Rich Notification Service Extension (`mutable-content: 1` for optional self-hosted APNs pushes).
///
/// Security Invariant:
///   - Formats title/subtitle/command preview and binds the exact `UNNotificationCategory`.
///   - Enforces Fail-Closed risk classification: missing/unknown/`high` risk ALWAYS maps to
///     `CLAWBRIDGE_APPROVAL_HIGH` (forcing Main App launch + PIN / PIN-backed Face ID verification).
///   - NEVER sends `approval.respond` or bypasses PIN verification in this extension.
public final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttemptContent: UNMutableNotificationContent?

    public override init() {
        super.init()
    }

    public override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        guard let mutableContent = (request.content.mutableCopy() as? UNMutableNotificationContent) else {
            contentHandler(request.content)
            return
        }
        self.bestAttemptContent = mutableContent

        let userInfo = mutableContent.userInfo
        let notifyId = (userInfo["notifyId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawCategory = (userInfo["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sessionId = (userInfo["sessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSource = (userInfo["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = rawSource.isEmpty ? EngineSource.antigravity.rawValue : rawSource
        let project = (userInfo["project"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let approvalId = (userInfo["approvalId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandPreview = (userInfo["commandPreview"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRiskString = (userInfo["riskLevel"] as? String)?.lowercased()

        let badge = NotificationContentFormatter.engineBadge(for: source)
        mutableContent.subtitle = project.isEmpty ? badge : "\(project) · \(badge)"
        mutableContent.threadIdentifier = sessionId.isEmpty ? "clawbridge:\(source)" : "\(source):\(sessionId)"

        if mutableContent.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mutableContent.title = NotificationContentFormatter.defaultTitle(for: rawCategory)
        }

        if rawCategory == NotifyCategory.approvalPending.rawValue {
            let parsedRawRisk: RiskLevel? = (rawRiskString == RiskLevel.low.rawValue) ? .low : .high
            let effectiveRisk = NotificationContentFormatter.classifyEffectiveApprovalRisk(
                rawRisk: parsedRawRisk,
                approvalId: approvalId,
                commandPreview: commandPreview,
                fallbackBody: mutableContent.body
            )
            mutableContent.categoryIdentifier = (effectiveRisk == .low)
                ? ClawBridgeNotificationIdentifiers.categoryApprovalLow
                : ClawBridgeNotificationIdentifiers.categoryApprovalHigh

            if let cmd = commandPreview, !cmd.isEmpty, !mutableContent.body.contains(cmd) {
                let previewSnippet = String(cmd.prefix(140))
                mutableContent.body = mutableContent.body.isEmpty ? previewSnippet : "\(mutableContent.body)\n\(previewSnippet)"
            }

            mutableContent.userInfo["riskLevel"] = effectiveRisk.rawValue
            if let aid = approvalId, !aid.isEmpty {
                let route = DeepLinkRoute.approvalPrompt(
                    approvalId: aid,
                    sessionId: sessionId,
                    source: source,
                    riskLevel: effectiveRisk,
                    requestedAction: .approveWithPin
                )
                if let urlString = route.toURL()?.absoluteString {
                    mutableContent.userInfo["deepLink"] = urlString
                }
            }
            mutableContent.relevanceScore = 1.0
        } else {
            mutableContent.categoryIdentifier = ClawBridgeNotificationIdentifiers.categoryTaskEvent
            mutableContent.body = NotificationContentFormatter.cleanReplySummary(mutableContent.body, maxLength: 160)
            if !sessionId.isEmpty {
                let route = DeepLinkRoute.openSession(sessionId: sessionId, source: source)
                if let urlString = route.toURL()?.absoluteString {
                    mutableContent.userInfo["deepLink"] = urlString
                }
            }
            mutableContent.relevanceScore = (rawCategory == NotifyCategory.taskError.rawValue) ? 0.85 : 0.65
        }

        let container = AppGroupSharedContainer.shared
        let prefs = container.loadNotificationPreferences()
        if DNDWindowEvaluator.isInDndWindow(preferences: prefs) {
            mutableContent.sound = nil
            mutableContent.interruptionLevel = .passive
        } else {
            mutableContent.interruptionLevel = (rawCategory == NotifyCategory.approvalPending.rawValue)
                ? .timeSensitive
                : .active
        }

        Task {
            if !notifyId.isEmpty {
                _ = await container.seenNotifyIds.insertIfAbsent(notifyId)
            }
            contentHandler(mutableContent)
        }
    }

    public override func serviceExtensionTimeWillExpire() {
        if let contentHandler, let bestAttemptContent {
            // Fail-closed safety fallback if extension time expires mid-flight:
            if bestAttemptContent.categoryIdentifier.isEmpty {
                bestAttemptContent.categoryIdentifier = ClawBridgeNotificationIdentifiers.categoryApprovalHigh
            }
            contentHandler(bestAttemptContent)
        }
    }
}
