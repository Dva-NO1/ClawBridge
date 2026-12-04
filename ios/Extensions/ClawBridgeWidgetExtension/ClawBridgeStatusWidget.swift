import Foundation
import ClawBridgeProtocol
import ClawBridgePlatform

#if canImport(WidgetKit) && canImport(SwiftUI)
import WidgetKit
import SwiftUI

// MARK: - Read-Only Lock Screen & Home Screen Status Widget (P1 Companion Replacement)

@available(iOS 16.0, macOS 13.0, *)
public struct ClawBridgeStatusTimelineEntry: TimelineEntry {
    public let date: Date
    public let presentation: ClawBridgeWidgetPresentation

    public init(date: Date, presentation: ClawBridgeWidgetPresentation) {
        self.date = date
        self.presentation = presentation
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ClawBridgeStatusTimelineProvider: TimelineProvider {
    public init() {}

    public func placeholder(in context: Context) -> ClawBridgeStatusTimelineEntry {
        ClawBridgeStatusTimelineEntry(
            date: Date(),
            presentation: ClawBridgeWidgetPresentation(
                modeBadge: "外网中继",
                modeSymbolName: "globe",
                statusHeadline: "桌面在线 · 24ms (5G)",
                isDesktopOnline: true,
                pendingTotalCount: 1,
                pendingHighRiskCount: 1,
                codexSummary: "Codex 90%",
                dshSummary: "DSH ¥128.50",
                geminiSummary: "Gemini 85%",
                claudeSummary: "Claude 80%",
                isQuotaStale: false,
                widgetTapURL: URL(string: "clawbridge://approvals")!
            )
        )
    }

    public func getSnapshot(in context: Context, completion: @escaping (ClawBridgeStatusTimelineEntry) -> Void) {
        Task {
            let model = await WidgetStatusSummaryBuilder.build(from: .shared)
            completion(ClawBridgeStatusTimelineEntry(date: Date(), presentation: model))
        }
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<ClawBridgeStatusTimelineEntry>) -> Void) {
        Task {
            let now = Date()
            let model = await WidgetStatusSummaryBuilder.build(from: .shared)
            let entry = ClawBridgeStatusTimelineEntry(date: now, presentation: model)
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ClawBridgeStatusWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    public let entry: ClawBridgeStatusTimelineEntry

    public init(entry: ClawBridgeStatusTimelineEntry) {
        self.entry = entry
    }

    public var body: some View {
        Group {
            #if os(iOS)
            if family == .accessoryRectangular {
                lockScreenRectangularView
            } else if family == .systemSmall {
                homeSmallView
            } else {
                homeMediumView
            }
            #else
            if family == .systemSmall {
                homeSmallView
            } else {
                homeMediumView
            }
            #endif
        }
        .widgetURL(entry.presentation.widgetTapURL)
    }

    // Lock Screen `accessoryRectangular`: mirrors Android's lock-screen persistent status notification
    private var lockScreenRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.presentation.modeSymbolName)
                    .font(.caption2)
                Text("ClawBridge · \(entry.presentation.modeBadge)")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            Text(entry.presentation.statusHeadline)
                .font(.caption2)
                .lineLimit(1)
            HStack(spacing: 6) {
                Image(systemName: entry.presentation.pendingTotalCount > 0 ? "exclamationmark.shield.fill" : "checkmark.circle")
                    .font(.caption2)
                Text(entry.presentation.approvalBadgeText)
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
    }

    // Home Screen `systemSmall`: connection status + pending approval badge + top quota
    private var homeSmallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(entry.presentation.isDesktopOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(entry.presentation.modeBadge)
                    .font(.caption)
                    .fontWeight(.bold)
                Spacer()
                Image(systemName: entry.presentation.modeSymbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(entry.presentation.statusHeadline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Spacer(minLength: 2)

            if entry.presentation.pendingTotalCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("待批 \(entry.presentation.pendingTotalCount) · 点此进App")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                }
            } else {
                Text("\(entry.presentation.codexSummary) · \(entry.presentation.geminiSummary)")
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
        .padding(12)
    }

    // Home Screen `systemMedium`: full connection status + approval gate link + all 4 quota pools
    private var homeMediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.presentation.isDesktopOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("ClawBridge · \(entry.presentation.modeBadge)")
                    .font(.subheadline)
                    .fontWeight(.bold)
                Spacer()
                if entry.presentation.pendingTotalCount > 0 {
                    Label("待审批 \(entry.presentation.pendingTotalCount)", systemImage: "exclamationmark.shield.fill")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                } else {
                    Label("无待办", systemImage: "checkmark.shield")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Text(entry.presentation.statusHeadline)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Divider()

            HStack(spacing: 10) {
                Text(entry.presentation.codexSummary)
                Text(entry.presentation.dshSummary)
                Text(entry.presentation.geminiSummary)
                Text(entry.presentation.claudeSummary)
            }
            .font(.caption2)
            .lineLimit(1)

            if entry.presentation.pendingHighRiskCount > 0 {
                Text("含 \(entry.presentation.pendingHighRiskCount) 项高风险操作，点击进入 App 验证安全 PIN 审批")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if entry.presentation.isQuotaStale {
                Text("配额缓存超过 15 分钟，点击进入 App 秒连刷新")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ClawBridgeStatusWidget: Widget {
    public let kind: String = AppGroupConstants.widgetKind

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ClawBridgeStatusTimelineProvider()) { entry in
            ClawBridgeStatusWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("ClawBridge 守护看板")
        .description("只读展示桌面连接状态、待审批角标（点击进入 App 验证 PIN）与四池剩余配额摘要。")
        .supportedFamilies(Self.supportedWidgetFamilies)
    }

    private static var supportedWidgetFamilies: [WidgetFamily] {
        #if os(iOS)
        return [.accessoryRectangular, .systemSmall, .systemMedium]
        #else
        return [.systemSmall, .systemMedium]
        #endif
    }
}

@available(iOS 16.0, macOS 13.0, *)
@main
public struct ClawBridgeWidgetBundle: WidgetBundle {
    public init() {}

    public var body: some Widget {
        ClawBridgeStatusWidget()
    }
}
#endif
