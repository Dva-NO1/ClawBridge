import Foundation
import SwiftUI

/// Zero-Emoji Reusable SF Symbols Badges, Dots, Cards & Transient Banners.
public struct ClawSourceBadge: View {
    @Environment(\.clawPalette) private var palette
    public let source: String
    public var compact: Bool = false
    public var showIcon: Bool = true

    public init(source: String, compact: Bool = false, showIcon: Bool = true) {
        self.source = source
        self.compact = compact
        self.showIcon = showIcon
    }

    public var body: some View {
        let kind = ClientBrandKind(source: source) ?? .antigravity
        let bg = kind.badgeBackground(in: palette)
        let border = kind.badgeBorder(in: palette)
        let fg = kind.badgeText(in: palette)
        let label = kind.badgeLabel

        HStack(spacing: compact ? 3 : 3.5) {
            if showIcon {
                ClientBrandIconView(source: kind.rawValue, size: 12)
            }
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, compact ? 4 : 6)
        .padding(.vertical, compact ? 4 : 2.5)
        .frame(minWidth: compact ? 56 : nil)
        .background(
            RoundedRectangle(cornerRadius: compact ? 7 : ClawDimens.badgeRadius, style: .continuous)
                .fill(bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 7 : ClawDimens.badgeRadius, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
        .accessibilityIdentifier("source_badge_\(kind.rawValue)")
    }
}

public struct ClawPulsingDot: View {
    public let color: Color
    public var size: CGFloat = 7
    @State private var pulsing = false

    public init(color: Color, size: CGFloat = 7) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(pulsing ? 0.35 : 1.0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
    }
}

public struct ClawSessionStatusDot: View {
    @Environment(\.clawPalette) private var palette
    public let status: String

    public init(status: String) {
        self.status = status
    }

    public var body: some View {
        let color: Color = {
            switch status {
            case "running": return palette.success
            case "waiting_approval": return palette.warning
            case "error": return palette.error
            default: return palette.textMuted
            }
        }()
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }
}

public enum ClawDisplayHelpers {
    public static func statusLabel(_ status: String) -> String {
        switch status {
        case "running": return "运行中"
        case "waiting_approval": return "等确认"
        case "error": return "报错"
        default: return "已完成"
        }
    }

    public static func formatFileSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    public static func formatShortTime(_ tsMs: Int64, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        guard tsMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
        let diff = nowMs - tsMs
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if diff < 24 * 3600 * 1000 && diff >= -60_000 {
            formatter.dateFormat = "HH:mm:ss"
        } else {
            formatter.dateFormat = "MM-dd HH:mm"
        }
        return formatter.string(from: date)
    }

    public static func formatSyncTimestamp(_ tsMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0))
    }

    public static func formatResetCountdown(resetAt: Int64?, nowMs: Int64) -> String {
        guard let resetAt, resetAt > 0 else { return "重置时间：按滚动窗口恢复" }
        let diff = resetAt - nowMs
        if diff <= 0 { return "重置时间：即将刷新" }
        let totalMinutes = diff / 60_000
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let mins = totalMinutes % 60

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        let clock = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(resetAt) / 1000.0))

        if days > 0 { return "\(days) 天 \(hours) 小时后重置 (\(clock))" }
        if hours > 0 { return "\(hours) 小时 \(mins) 分钟后重置 (\(clock))" }
        return "\(max(1, mins)) 分钟后重置 (\(clock))"
    }
}

public struct ClawMetaRow: View {
    @Environment(\.clawPalette) private var palette
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    public var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(palette.textMuted)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

public struct ClawCompactFilterPill: View {
    @Environment(\.clawPalette) private var palette
    public let label: String
    public let selected: Bool
    public var dotColor: Color? = nil
    public var subtle: Bool = false
    public var identifier: String = ""
    public var brandSource: String? = nil
    public let action: () -> Void

    public init(
        label: String,
        selected: Bool,
        dotColor: Color? = nil,
        subtle: Bool = false,
        identifier: String = "",
        brandSource: String? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.selected = selected
        self.dotColor = dotColor
        self.subtle = subtle
        self.identifier = identifier
        self.brandSource = brandSource
        self.action = action
    }

    public var body: some View {
        let bg: Color = {
            if selected && !subtle { return palette.primary }
            if selected && subtle { return palette.surfaceElevated }
            return .clear
        }()
        let fg: Color = {
            if selected && !subtle { return palette.onPrimary }
            if selected && subtle { return palette.textPrimary }
            return palette.textSecondary
        }()
        let border: Color = {
            if selected && !subtle { return palette.primary }
            if selected && subtle { return palette.borderStrong }
            return palette.border
        }()

        Button(action: action) {
            HStack(spacing: 5) {
                if let brandSource {
                    ClientBrandIconView(
                        source: brandSource,
                        size: 12,
                        colorOverride: (selected && !subtle) ? palette.onPrimary : nil
                    )
                } else if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(label)
                    .font(.system(size: subtle ? 11.5 : 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(fg)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, subtle ? 5 : 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
