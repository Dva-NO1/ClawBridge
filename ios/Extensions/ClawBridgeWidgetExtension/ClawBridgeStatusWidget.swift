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
        .clawWidgetContainerBackground()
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

    // Home Screen `systemSmall`: connection status + pending approval badge + branded top quotas
    private var homeSmallView: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(entry.presentation.isDesktopOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(entry.presentation.modeBadge)
                    .font(.caption)
                    .fontWeight(.bold)
                    .lineLimit(1)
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
                        .minimumScaleFactor(0.85)
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    widgetQuotaPill(kind: .codex, text: entry.presentation.codexSummary)
                    widgetQuotaPill(kind: .dsh, text: entry.presentation.dshSummary)
                    widgetQuotaPill(kind: .antigravity, text: entry.presentation.geminiSummary)
                }
            }
        }
        .padding(12)
    }

    // Home Screen `systemMedium`: full connection status + approval gate link + all 4 branded quota pools
    private var homeMediumView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.presentation.isDesktopOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("ClawBridge · \(entry.presentation.modeBadge)")
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(1)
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

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    widgetQuotaPill(kind: .codex, text: entry.presentation.codexSummary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    widgetQuotaPill(kind: .dsh, text: entry.presentation.dshSummary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    widgetQuotaPill(kind: .antigravity, text: entry.presentation.geminiSummary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    widgetQuotaPill(kind: .antigravity, text: entry.presentation.claudeSummary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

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

    @ViewBuilder
    private func widgetQuotaPill(kind: WidgetBrandMarkKind, text: String) -> some View {
        HStack(spacing: 4) {
            WidgetMiniBrandIcon(kind: kind, size: 12)
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Self-Contained Inline Brand Marks (Zero Dependency on ClawBridgeUI)

@available(iOS 16.0, macOS 13.0, *)
private enum WidgetBrandMarkKind {
    case antigravity
    case codex
    case dsh
}

@available(iOS 16.0, macOS 13.0, *)
private struct WidgetMiniBrandIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let kind: WidgetBrandMarkKind
    let size: CGFloat

    var body: some View {
        Group {
            switch kind {
            case .antigravity:
                WidgetAntigravityMiniShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.969, green: 0.412, blue: 0.204),
                                Color(red: 0.282, green: 0.722, blue: 0.518),
                                Color(red: 0.169, green: 0.498, blue: 1.0),
                            ],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        ),
                        style: FillStyle(eoFill: true)
                    )
            case .codex:
                WidgetCodexMiniShape()
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.647, green: 0.706, blue: 0.988)
                            : Color(red: 0.310, green: 0.275, blue: 0.898),
                        style: FillStyle(eoFill: true)
                    )
            case .dsh:
                WidgetDshSharkMiniShape()
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.424, green: 0.557, blue: 1.0)
                            : Color(red: 0.302, green: 0.420, blue: 0.996),
                        style: FillStyle(eoFill: true)
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Official Google Antigravity levitating arch (24x24 normalized viewport).
@available(iOS 16.0, macOS 13.0, *)
private struct WidgetAntigravityMiniShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.midX - 12.0 * s
        let oy = rect.midY - 12.0 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }

        var p = Path()
        p.move(to: pt(20.126, 20.793))
        p.addCurve(to: pt(21.382, 19.537), control1: pt(21.243, 21.631), control2: pt(22.918, 21.073))
        p.addCurve(to: pt(12.031, 2.788), control1: pt(16.776, 15.071), control2: pt(17.753, 2.788))
        p.addCurve(to: pt(2.679, 19.537), control1: pt(6.308, 2.788), control2: pt(7.285, 15.071))
        p.addCurve(to: pt(3.935, 20.793), control1: pt(1.004, 21.212), control2: pt(2.819, 21.631))
        p.addCurve(to: pt(12.031, 12.698), control1: pt(8.262, 17.862), control2: pt(7.983, 12.698))
        p.addCurve(to: pt(20.126, 20.793), control1: pt(16.078, 12.698), control2: pt(15.799, 17.862))
        p.closeSubpath()
        return p
    }
}

/// Official OpenAI / Codex 6-petal Blossom knot (24x24 normalized viewport, EvenOdd cutouts).
@available(iOS 16.0, macOS 13.0, *)
private struct WidgetCodexMiniShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.midX - 12.0 * s
        let oy = rect.midY - 12.0 * s
        var p = Path()
        var cx: CGFloat = 0
        var cy: CGFloat = 0

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func move(_ x: CGFloat, _ y: CGFloat) { cx = x; cy = y; p.move(to: pt(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { cx = x; cy = y; p.addLine(to: pt(x, y)) }
        func vLine(_ y: CGFloat) { cy = y; p.addLine(to: pt(cx, y)) }
        func hLine(_ x: CGFloat) { cx = x; p.addLine(to: pt(x, cy)) }
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat) {
            cx = x3; cy = y3
            p.addCurve(to: pt(x3, y3), control1: pt(x1, y1), control2: pt(x2, y2))
        }

        move(9.5545, 9.1695); vLine(7.1923)
        curve(9.5545, 7.0258, 9.6169, 6.9008, 9.7626, 6.8177)
        line(13.7379, 4.5283)
        curve(14.279, 4.2161, 14.9242, 4.0705, 15.5902, 4.0705)
        curve(18.0876, 4.0705, 19.6695, 6.0061, 19.6695, 8.0665)
        curve(19.6695, 8.2121, 19.6695, 8.3786, 19.6486, 8.5452)
        line(15.5277, 6.1309)
        curve(15.278, 5.9852, 15.028, 5.9852, 14.7784, 6.1309)
        line(9.5545, 9.1695); p.closeSubpath()

        move(18.8368, 16.8702); vLine(12.1456)
        curve(18.8368, 11.8542, 18.7119, 11.6461, 18.4622, 11.5005)
        line(13.2383, 8.4618); line(14.9449, 7.4836)
        curve(15.0905, 7.4004, 15.2155, 7.4004, 15.3611, 7.4836)
        line(19.3364, 9.7729)
        curve(20.4812, 10.4391, 21.2512, 11.8542, 21.2512, 13.2277)
        curve(21.2512, 14.8094, 20.3147, 16.2664, 18.8368, 16.87)
        vLine(16.8702); p.closeSubpath()

        move(8.3265, 12.7077); line(6.6199, 11.7088)
        curve(6.4742, 11.6256, 6.4118, 11.5006, 6.4118, 11.3342)
        vLine(6.7554)
        curve(6.4118, 4.5285, 8.1184, 2.8426, 10.4286, 2.8426)
        curve(11.3029, 2.8426, 12.1144, 3.134, 12.8014, 3.6543)
        line(8.7013, 6.027)
        curve(8.4516, 6.1727, 8.3267, 6.3808, 8.3267, 6.6722)
        vLine(12.7078); line(8.3265, 12.7077); p.closeSubpath()

        move(12.0, 14.8306); line(9.5545, 13.457); vLine(10.5432)
        line(12.0, 9.1697); line(14.4453, 10.5432); vLine(13.457)
        line(12.0, 14.8306); p.closeSubpath()

        move(13.5714, 21.1577)
        curve(12.6971, 21.1577, 11.8856, 20.8663, 11.1986, 20.3459)
        line(15.2986, 17.9732)
        curve(15.5484, 17.8276, 15.6733, 17.6195, 15.6733, 17.328)
        vLine(11.2924); line(17.4008, 12.2913)
        curve(17.5465, 12.3744, 17.609, 12.4994, 17.609, 12.666)
        vLine(17.2446)
        curve(17.609, 19.4715, 15.8814, 21.1575, 13.5714, 21.1575)
        vLine(21.1577); p.closeSubpath()

        move(8.6387, 16.5165); line(4.6634, 14.2271)
        curve(3.5186, 13.5611, 2.7486, 12.1458, 2.7486, 10.7723)
        curve(2.7486, 9.1697, 3.706, 7.7336, 5.1836, 7.13)
        vLine(11.8752)
        curve(5.1836, 12.1668, 5.3086, 12.3749, 5.5583, 12.5205)
        line(10.7615, 15.5382); line(9.0549, 16.5165)
        curve(8.9092, 16.5996, 8.7843, 16.5996, 8.6387, 16.5165)
        p.closeSubpath()

        move(8.4099, 19.9297)
        curve(6.058, 19.9297, 4.3305, 18.1607, 4.3305, 15.9753)
        curve(4.3305, 15.8088, 4.3514, 15.6422, 4.3721, 15.4757)
        line(8.4721, 17.8484)
        curve(8.7218, 17.9941, 8.9717, 17.9941, 9.2214, 17.8484)
        line(14.4453, 14.8307); vLine(16.8079)
        curve(14.4453, 16.9745, 14.3829, 17.0994, 14.2372, 17.1826)
        line(10.262, 19.472)
        curve(9.7208, 19.7841, 9.0756, 19.9297, 8.4097, 19.9297)
        hLine(8.4099); p.closeSubpath()

        move(13.5714, 22.4063)
        curve(16.0897, 22.4063, 18.1917, 20.6165, 18.6705, 18.2438)
        curve(21.0014, 17.6402, 22.5, 15.4549, 22.5, 13.228)
        curve(22.5, 11.7711, 21.8757, 10.3558, 20.7518, 9.336)
        curve(20.8558, 8.8989, 20.9183, 8.4618, 20.9183, 8.0249)
        curve(20.9183, 5.0488, 18.504, 2.8217, 15.715, 2.8217)
        curve(15.1532, 2.8217, 14.6121, 2.9048, 14.0709, 3.0922)
        curve(13.1342, 2.1765, 11.8439, 1.5937, 10.4286, 1.5937)
        curve(7.9103, 1.5937, 5.8083, 3.3835, 5.3295, 5.7562)
        curve(2.9985, 6.3599, 1.5, 8.5452, 1.5, 10.772)
        curve(1.5, 12.229, 2.1243, 13.6442, 3.2482, 14.664)
        curve(3.1442, 15.1011, 3.0817, 15.5382, 3.0817, 15.9751)
        curve(3.0817, 18.9513, 5.496, 21.1784, 8.2849, 21.1784)
        curve(8.8468, 21.1784, 9.3879, 21.0952, 9.9291, 20.9078)
        curve(10.8656, 21.8235, 12.156, 22.4063, 13.5714, 22.4063)
        p.closeSubpath()
        return p
    }
}

/// Official DeepSeek / DSH Whale-Shark silhouette (24x24 normalized viewport, EvenOdd cutouts).
@available(iOS 16.0, macOS 13.0, *)
private struct WidgetDshSharkMiniShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.midX - 12.0 * s
        let oy = rect.midY - 12.0 * s
        var p = Path()

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat) {
            p.addCurve(to: pt(x3, y3), control1: pt(x1, y1), control2: pt(x2, y2))
        }

        // Outer silhouette (dorsal fin, forked tail fluke, rounded head, pectoral flipper)
        p.move(to: pt(22.769, 5.264))
        curve(22.536, 5.15, 22.436, 5.367, 22.299, 5.478)
        curve(22.253, 5.513, 22.213, 5.56, 22.174, 5.603)
        curve(21.833, 5.966, 21.435, 6.205, 20.916, 6.177)
        curve(20.156, 6.134, 19.507, 6.373, 18.933, 6.954)
        curve(18.811, 6.238, 18.406, 5.81, 17.789, 5.535)
        curve(17.467, 5.393, 17.141, 5.25, 16.914, 4.94)
        curve(16.757, 4.719, 16.714, 4.473, 16.635, 4.23)
        curve(16.584, 4.084, 16.534, 3.934, 16.366, 3.909)
        curve(16.183, 3.88, 16.111, 4.034, 16.04, 4.162)
        curve(15.753, 4.686, 15.642, 5.264, 15.652, 5.849)
        curve(15.678, 7.165, 16.233, 8.214, 17.338, 8.959)
        curve(17.463, 9.045, 17.495, 9.13, 17.456, 9.255)
        curve(17.38, 9.512, 17.291, 9.761, 17.212, 10.018)
        curve(17.162, 10.182, 17.087, 10.218, 16.911, 10.147)
        curve(16.305, 9.894, 15.782, 9.519, 15.319, 9.066)
        curve(14.534, 8.307, 13.824, 7.468, 12.938, 6.812)
        curve(12.73, 6.658, 12.522, 6.516, 12.307, 6.38)
        curve(11.404, 5.503, 12.425, 4.782, 12.662, 4.697)
        curve(12.909, 4.608, 12.748, 4.301, 11.949, 4.304)
        curve(11.149, 4.308, 10.418, 4.576, 9.485, 4.932)
        curve(9.349, 4.986, 9.206, 5.025, 9.059, 5.057)
        curve(8.213, 4.897, 7.334, 4.861, 6.417, 4.965)
        curve(4.689, 5.157, 3.308, 5.974, 2.294, 7.369)
        curve(1.075, 9.045, 0.788, 10.949, 1.139, 12.936)
        curve(1.508, 15.029, 2.577, 16.763, 4.219, 18.118)
        curve(5.922, 19.523, 7.883, 20.211, 10.12, 20.079)
        curve(11.479, 20.001, 12.992, 19.819, 14.699, 18.375)
        curve(15.129, 18.589, 15.581, 18.674, 16.33, 18.739)
        curve(16.907, 18.792, 17.463, 18.71, 17.893, 18.621)
        curve(18.567, 18.478, 18.52, 17.854, 18.277, 17.74)
        curve(16.301, 16.82, 16.735, 17.194, 16.341, 16.891)
        curve(17.344, 15.703, 18.878, 13.593, 19.351, 10.719)
        curve(19.397, 10.401, 19.457, 9.954, 19.449, 9.697)
        curve(19.446, 9.541, 19.482, 9.48, 19.661, 9.462)
        curve(20.156, 9.405, 20.636, 9.269, 21.077, 9.027)
        curve(22.357, 8.328, 22.874, 7.179, 22.995, 5.803)
        curve(23.013, 5.592, 22.991, 5.375, 22.769, 5.264)
        p.closeSubpath()

        // Belly negative-space cutout
        p.move(to: pt(11.615, 17.654))
        curve(9.701, 16.149, 8.772, 15.654, 8.389, 15.675)
        curve(8.03, 15.696, 8.095, 16.107, 8.173, 16.374)
        curve(8.256, 16.638, 8.363, 16.82, 8.514, 17.052)
        curve(8.618, 17.205, 8.69, 17.433, 8.41, 17.605)
        curve(7.793, 17.986, 6.721, 17.477, 6.671, 17.451)
        curve(5.423, 16.717, 4.38, 15.747, 3.645, 14.42)
        curve(2.935, 13.143, 2.523, 11.773, 2.455, 10.312)
        curve(2.437, 9.959, 2.541, 9.834, 2.892, 9.77)
        curve(3.355, 9.684, 3.832, 9.666, 4.294, 9.734)
        curve(6.248, 10.019, 7.911, 10.893, 9.306, 12.277)
        curve(10.102, 13.065, 10.704, 14.007, 11.324, 14.927)
        curve(11.984, 15.904, 12.694, 16.835, 13.598, 17.598)
        curve(13.917, 17.866, 14.171, 18.069, 14.415, 18.219)
        curve(13.68, 18.301, 12.454, 18.319, 11.615, 17.655)
        p.addLine(to: pt(11.615, 17.654))
        p.closeSubpath()

        // Eye glint negative-space cutout
        p.move(to: pt(12.533, 11.752))
        curve(12.533, 11.595, 12.658, 11.47, 12.816, 11.47)
        curve(12.852, 11.47, 12.884, 11.477, 12.913, 11.488)
        curve(12.952, 11.502, 12.988, 11.523, 13.017, 11.555)
        curve(13.067, 11.605, 13.096, 11.677, 13.096, 11.752)
        curve(13.096, 11.908, 12.97, 12.033, 12.813, 12.033)
        curve(12.655, 12.033, 12.533, 11.908, 12.533, 11.752)
        p.closeSubpath()

        // Eye crescent negative-space cutout
        p.move(to: pt(15.383, 13.214))
        curve(15.2, 13.289, 15.017, 13.353, 14.842, 13.36)
        curve(14.569, 13.374, 14.272, 13.263, 14.11, 13.128)
        curve(13.859, 12.918, 13.68, 12.8, 13.605, 12.433)
        curve(13.573, 12.276, 13.591, 12.033, 13.619, 11.894)
        curve(13.684, 11.594, 13.612, 11.402, 13.401, 11.227)
        curve(13.229, 11.085, 13.01, 11.045, 12.769, 11.045)
        curve(12.68, 11.045, 12.597, 11.006, 12.536, 10.974)
        curve(12.436, 10.924, 12.353, 10.799, 12.432, 10.646)
        curve(12.457, 10.596, 12.579, 10.475, 12.608, 10.454)
        curve(12.934, 10.268, 13.31, 10.329, 13.658, 10.468)
        curve(13.981, 10.6, 14.225, 10.842, 14.576, 11.185)
        curve(14.935, 11.598, 14.999, 11.712, 15.204, 12.023)
        curve(15.365, 12.266, 15.512, 12.515, 15.613, 12.8)
        curve(15.673, 12.978, 15.595, 13.124, 15.383, 13.214)
        p.closeSubpath()
        return p
    }
}

@available(iOS 16.0, macOS 13.0, *)
private extension View {
    @ViewBuilder
    func clawWidgetContainerBackground() -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            self.containerBackground(.background, for: .widget)
        } else {
            self
        }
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
