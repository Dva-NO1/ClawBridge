import Foundation
import SwiftUI

/// Six major visual sections ("六大板块") customizable via the interactive 2D HSV Color Picker.
/// 1:1 aligned with Android `ThemeSectionKey` (`Theme.kt`).
public enum ThemeSectionKey: String, CaseIterable, Codable, Sendable, Identifiable {
    case canvas = "canvas"
    case surface = "surface"
    case chromeBar = "chromeBar"
    case primary = "primary"
    case accent = "accent"
    case userBubble = "userBubble"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .canvas: return "全局背景底色"
        case .surface: return "卡片与消息面板"
        case .chromeBar: return "顶栏与底栏导航"
        case .primary: return "主按钮与选中态"
        case .accent: return "点睛强调与进度条"
        case .userBubble: return "我的聊天气泡"
        }
    }

    public var subtitle: String {
        switch self {
        case .canvas: return "首页、会话列表与对话页底层大背景"
        case .surface: return "配额卡、AI 回复卡片、弹窗与设置面板"
        case .chromeBar: return "顶部标题栏、底部导航栏与聊天输入栏"
        case .primary: return "主操作按钮、新建项目与选中筛选标签"
        case .accent: return "配额进度条、实时速率与高亮状态点缀"
        case .userBubble: return "对话窗口中用户发送的消息气泡底色"
        }
    }
}

/// Per-section custom RGB/ARGB overrides (`key=#RRGGBB;...`), 100% wire/storage compatible with Android.
public struct SectionColorOverrides: Codable, Sendable, Equatable {
    public var canvasArgb: UInt32?
    public var surfaceArgb: UInt32?
    public var chromeBarArgb: UInt32?
    public var primaryArgb: UInt32?
    public var accentArgb: UInt32?
    public var userBubbleArgb: UInt32?

    public init(
        canvasArgb: UInt32? = nil,
        surfaceArgb: UInt32? = nil,
        chromeBarArgb: UInt32? = nil,
        primaryArgb: UInt32? = nil,
        accentArgb: UInt32? = nil,
        userBubbleArgb: UInt32? = nil
    ) {
        self.canvasArgb = canvasArgb
        self.surfaceArgb = surfaceArgb
        self.chromeBarArgb = chromeBarArgb
        self.primaryArgb = primaryArgb
        self.accentArgb = accentArgb
        self.userBubbleArgb = userBubbleArgb
    }

    public subscript(key: ThemeSectionKey) -> UInt32? {
        switch key {
        case .canvas: return canvasArgb
        case .surface: return surfaceArgb
        case .chromeBar: return chromeBarArgb
        case .primary: return primaryArgb
        case .accent: return accentArgb
        case .userBubble: return userBubbleArgb
        }
    }

    public func withColor(_ key: ThemeSectionKey, argb: UInt32?) -> SectionColorOverrides {
        var copy = self
        switch key {
        case .canvas: copy.canvasArgb = argb
        case .surface: copy.surfaceArgb = argb
        case .chromeBar: copy.chromeBarArgb = argb
        case .primary: copy.primaryArgb = argb
        case .accent: copy.accentArgb = argb
        case .userBubble: copy.userBubbleArgb = argb
        }
        return copy
    }

    public var hasAnyCustom: Bool {
        canvasArgb != nil || surfaceArgb != nil || chromeBarArgb != nil ||
            primaryArgb != nil || accentArgb != nil || userBubbleArgb != nil
    }

    public func serialize() -> String {
        var parts: [String] = []
        for key in ThemeSectionKey.allCases {
            if let v = self[key] {
                parts.append("\(key.rawValue)=\(ClawColorMath.formatHex(v))")
            }
        }
        return parts.joined(separator: ";")
    }

    public static func deserialize(_ raw: String) -> SectionColorOverrides {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SectionColorOverrides() }
        var out = SectionColorOverrides()
        for token in trimmed.split(separator: ";") {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let k = String(pair[0]).trimmingCharacters(in: .whitespaces)
            let hex = String(pair[1]).trimmingCharacters(in: .whitespaces)
            if let section = ThemeSectionKey(rawValue: k),
               let parsed = ClawColorMath.parseHex(hex) {
                out = out.withColor(section, argb: parsed)
            }
        }
        return out
    }
}

public struct ClawThemeConfig: Codable, Sendable, Equatable {
    public var isDarkMode: Bool
    public var darkOverrides: SectionColorOverrides
    public var lightOverrides: SectionColorOverrides

    public init(
        isDarkMode: Bool = true,
        darkOverrides: SectionColorOverrides = SectionColorOverrides(),
        lightOverrides: SectionColorOverrides = SectionColorOverrides()
    ) {
        self.isDarkMode = isDarkMode
        self.darkOverrides = darkOverrides
        self.lightOverrides = lightOverrides
    }

    public var activeOverrides: SectionColorOverrides {
        isDarkMode ? darkOverrides : lightOverrides
    }
}

/// Deterministic cross-platform RGB / HSV / WCAG luminance math (`0xFFRRGGBB`).
public enum ClawColorMath {
    public static func parseHex(_ hexRaw: String) -> UInt32? {
        var clean = hexRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") {
            clean.removeFirst()
        }
        guard clean.count == 6 || clean.count == 8,
              let parsed = UInt32(clean, radix: 16) else {
            return nil
        }
        return clean.count == 6 ? (0xFF00_0000 | parsed) : parsed
    }

    public static func formatHex(_ argb: UInt32) -> String {
        String(format: "#%06X", argb & 0x00FF_FFFF)
    }

    public static func components(_ argb: UInt32) -> (r: Double, g: Double, b: Double, a: Double) {
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        return (r, g, b, a)
    }

    public static func pack(r: Double, g: Double, b: Double, a: Double = 1.0) -> UInt32 {
        let ai = UInt32((min(max(a, 0.0), 1.0) * 255.0).rounded())
        let ri = UInt32((min(max(r, 0.0), 1.0) * 255.0).rounded())
        let gi = UInt32((min(max(g, 0.0), 1.0) * 255.0).rounded())
        let bi = UInt32((min(max(b, 0.0), 1.0) * 255.0).rounded())
        return (ai << 24) | (ri << 16) | (gi << 8) | bi
    }

    /// Relative WCAG sRGB luminance in `[0, 1]`.
    public static func luminance(_ argb: UInt32) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        let (r, g, b, _) = components(argb)
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public static func lerp(_ from: UInt32, _ to: UInt32, t: Double) -> UInt32 {
        let clamped = min(max(t, 0.0), 1.0)
        let c1 = components(from)
        let c2 = components(to)
        return pack(
            r: c1.r + (c2.r - c1.r) * clamped,
            g: c1.g + (c2.g - c1.g) * clamped,
            b: c1.b + (c2.b - c1.b) * clamped,
            a: c1.a + (c2.a - c1.a) * clamped
        )
    }

    public static func argbToHSV(_ argb: UInt32) -> (hue: Double, saturation: Double, value: Double) {
        let (r, g, b, _) = components(argb)
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        var hue: Double = 0.0
        if delta > 0.00001 {
            if maxC == r {
                hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                hue = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                hue = 60.0 * (((r - g) / delta) + 4.0)
            }
            if hue < 0.0 { hue += 360.0 }
        }
        let sat = maxC <= 0.00001 ? 0.0 : (delta / maxC)
        return (hue, sat, maxC)
    }

    public static func hsvToARGB(hue: Double, saturation: Double, value: Double) -> UInt32 {
        let h = ((hue.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let s = min(max(saturation, 0.0), 1.0)
        let v = min(max(value, 0.0), 1.0)

        let c = v * s
        let x = c * (1.0 - abs(((h / 60.0).truncatingRemainder(dividingBy: 2.0)) - 1.0))
        let m = v - c

        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return pack(r: r1 + m, g: g1 + m, b: b1 + m, a: 1.0)
    }

    public static func shiftHue(_ argb: UInt32, deltaDegrees: Double) -> UInt32 {
        let hsv = argbToHSV(argb)
        return hsvToARGB(hue: hsv.hue + deltaDegrees, saturation: hsv.saturation, value: hsv.value)
    }
}

public extension Color {
    init(argb: UInt32) {
        let c = ClawColorMath.components(argb)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }
}

/// Complete ClawBridge v1.9+ Aurora Breeze Design Token Palette (1:1 with `MASTER.md` & `Theme.kt`).
public struct ClawPalette: Sendable, Equatable {
    public let isDark: Bool
    public let canvasArgb: UInt32
    public let surfaceArgb: UInt32
    public let chromeBarArgb: UInt32
    public let surfaceElevatedArgb: UInt32
    public let surfaceCodeArgb: UInt32
    public let surfaceCodeHeaderArgb: UInt32
    public let borderArgb: UInt32
    public let borderStrongArgb: UInt32
    public let primaryArgb: UInt32
    public let onPrimaryArgb: UInt32
    public let primarySoftArgb: UInt32
    public let primaryBorderArgb: UInt32
    public let heroGradientStartArgb: UInt32
    public let heroGradientEndArgb: UInt32
    public let accentArgb: UInt32
    public let onAccentArgb: UInt32
    public let accentSoftArgb: UInt32
    public let accentBorderArgb: UInt32
    public let secondaryAccentArgb: UInt32
    public let secondarySoftArgb: UInt32
    public let userBubbleBgArgb: UInt32
    public let userBubbleBorderArgb: UInt32
    public let userBubbleTextArgb: UInt32
    public let runningRowBgArgb: UInt32
    public let quotaTrackArgb: UInt32
    public let textPrimaryArgb: UInt32
    public let textSecondaryArgb: UInt32
    public let textMutedArgb: UInt32
    public let successArgb: UInt32
    public let successBgArgb: UInt32
    public let successBorderArgb: UInt32
    public let warningArgb: UInt32
    public let warningBgArgb: UInt32
    public let warningBorderArgb: UInt32
    public let errorArgb: UInt32
    public let errorBgArgb: UInt32
    public let errorBorderArgb: UInt32
    public let infoArgb: UInt32
    public let infoBgArgb: UInt32
    public let infoBorderArgb: UInt32
    public let badgeCodexBgArgb: UInt32
    public let badgeCodexBorderArgb: UInt32
    public let badgeCodexTextArgb: UInt32
    public let badgeAgyBgArgb: UInt32
    public let badgeAgyBorderArgb: UInt32
    public let badgeAgyTextArgb: UInt32
    public let badgeDshBgArgb: UInt32
    public let badgeDshBorderArgb: UInt32
    public let badgeDshTextArgb: UInt32

    // SwiftUI Color Accessors
    public var canvas: Color { Color(argb: canvasArgb) }
    public var surface: Color { Color(argb: surfaceArgb) }
    public var chromeBar: Color { Color(argb: chromeBarArgb) }
    public var surfaceElevated: Color { Color(argb: surfaceElevatedArgb) }
    public var surfaceCode: Color { Color(argb: surfaceCodeArgb) }
    public var surfaceCodeHeader: Color { Color(argb: surfaceCodeHeaderArgb) }
    public var border: Color { Color(argb: borderArgb) }
    public var borderStrong: Color { Color(argb: borderStrongArgb) }
    public var primary: Color { Color(argb: primaryArgb) }
    public var onPrimary: Color { Color(argb: onPrimaryArgb) }
    public var primarySoft: Color { Color(argb: primarySoftArgb) }
    public var primaryBorder: Color { Color(argb: primaryBorderArgb) }
    public var heroGradientStart: Color { Color(argb: heroGradientStartArgb) }
    public var heroGradientEnd: Color { Color(argb: heroGradientEndArgb) }
    public var accent: Color { Color(argb: accentArgb) }
    public var onAccent: Color { Color(argb: onAccentArgb) }
    public var accentSoft: Color { Color(argb: accentSoftArgb) }
    public var accentBorder: Color { Color(argb: accentBorderArgb) }
    public var secondaryAccent: Color { Color(argb: secondaryAccentArgb) }
    public var secondarySoft: Color { Color(argb: secondarySoftArgb) }
    public var userBubbleBg: Color { Color(argb: userBubbleBgArgb) }
    public var userBubbleBorder: Color { Color(argb: userBubbleBorderArgb) }
    public var userBubbleText: Color { Color(argb: userBubbleTextArgb) }
    public var runningRowBg: Color { Color(argb: runningRowBgArgb) }
    public var quotaTrack: Color { Color(argb: quotaTrackArgb) }
    public var textPrimary: Color { Color(argb: textPrimaryArgb) }
    public var textSecondary: Color { Color(argb: textSecondaryArgb) }
    public var textMuted: Color { Color(argb: textMutedArgb) }
    public var success: Color { Color(argb: successArgb) }
    public var successBg: Color { Color(argb: successBgArgb) }
    public var successBorder: Color { Color(argb: successBorderArgb) }
    public var warning: Color { Color(argb: warningArgb) }
    public var warningBg: Color { Color(argb: warningBgArgb) }
    public var warningBorder: Color { Color(argb: warningBorderArgb) }
    public var error: Color { Color(argb: errorArgb) }
    public var errorBg: Color { Color(argb: errorBgArgb) }
    public var errorBorder: Color { Color(argb: errorBorderArgb) }
    public var info: Color { Color(argb: infoArgb) }
    public var infoBg: Color { Color(argb: infoBgArgb) }
    public var infoBorder: Color { Color(argb: infoBorderArgb) }
    public var badgeCodexBg: Color { Color(argb: badgeCodexBgArgb) }
    public var badgeCodexBorder: Color { Color(argb: badgeCodexBorderArgb) }
    public var badgeCodexText: Color { Color(argb: badgeCodexTextArgb) }
    public var badgeAgyBg: Color { Color(argb: badgeAgyBgArgb) }
    public var badgeAgyBorder: Color { Color(argb: badgeAgyBorderArgb) }
    public var badgeAgyText: Color { Color(argb: badgeAgyTextArgb) }
    public var badgeDshBg: Color { Color(argb: badgeDshBgArgb) }
    public var badgeDshBorder: Color { Color(argb: badgeDshBorderArgb) }
    public var badgeDshText: Color { Color(argb: badgeDshTextArgb) }

    public var primaryGradient: LinearGradient {
        LinearGradient(colors: [heroGradientStart, heroGradientEnd], startPoint: .leading, endPoint: .trailing)
    }

    public var healthyQuotaGradient: LinearGradient {
        LinearGradient(colors: [accent, success], startPoint: .leading, endPoint: .trailing)
    }

    public func sectionArgb(_ key: ThemeSectionKey) -> UInt32 {
        switch key {
        case .canvas: return canvasArgb
        case .surface: return surfaceArgb
        case .chromeBar: return chromeBarArgb
        case .primary: return primaryArgb
        case .accent: return accentArgb
        case .userBubble: return userBubbleBgArgb
        }
    }

    public static func auroraDarkBase() -> ClawPalette {
        ClawPalette(
            isDark: true,
            canvasArgb: 0xFF0E1320,
            surfaceArgb: 0xFF161E31,
            chromeBarArgb: 0xFF12192B,
            surfaceElevatedArgb: 0xFF202B44,
            surfaceCodeArgb: 0xFF0A0E18,
            surfaceCodeHeaderArgb: 0xFF131A2B,
            borderArgb: 0xFF293757,
            borderStrongArgb: 0xFF3F5585,
            primaryArgb: 0xFF6384FF,
            onPrimaryArgb: 0xFFFFFFFF,
            primarySoftArgb: 0xFF1D2B53,
            primaryBorderArgb: 0xFF3B5598,
            heroGradientStartArgb: 0xFF5B8CFF,
            heroGradientEndArgb: 0xFF8B6EFF,
            accentArgb: 0xFF2DD4BF,
            onAccentArgb: 0xFF06201D,
            accentSoftArgb: 0xFF112F35,
            accentBorderArgb: 0xFF215B63,
            secondaryAccentArgb: 0xFFA78BFA,
            secondarySoftArgb: 0xFF221E42,
            userBubbleBgArgb: 0xFF234177,
            userBubbleBorderArgb: 0xFF3B64AD,
            userBubbleTextArgb: 0xFFF4F7FE,
            runningRowBgArgb: 0xFF11282B,
            quotaTrackArgb: 0xFF23304C,
            textPrimaryArgb: 0xFFF4F7FE,
            textSecondaryArgb: 0xFFA6B4D0,
            textMutedArgb: 0xFF7384A6,
            successArgb: 0xFF34D399,
            successBgArgb: 0xFF112C27,
            successBorderArgb: 0xFF21574B,
            warningArgb: 0xFFFBBF24,
            warningBgArgb: 0xFF2C2312,
            warningBorderArgb: 0xFF57441E,
            errorArgb: 0xFFFB7185,
            errorBgArgb: 0xFF301824,
            errorBorderArgb: 0xFF5E2B42,
            infoArgb: 0xFF60A5FA,
            infoBgArgb: 0xFF152642,
            infoBorderArgb: 0xFF2B4C7E,
            badgeCodexBgArgb: 0xFF1E2749,
            badgeCodexBorderArgb: 0xFF485CA8,
            badgeCodexTextArgb: 0xFFC7D2FE,
            badgeAgyBgArgb: 0xFF113231,
            badgeAgyBorderArgb: 0xFF256B65,
            badgeAgyTextArgb: 0xFF6EE7B7,
            badgeDshBgArgb: 0xFF14284B,
            badgeDshBorderArgb: 0xFF3B6EF6,
            badgeDshTextArgb: 0xFF93C5FD
        )
    }

    public static func daylightBase() -> ClawPalette {
        ClawPalette(
            isDark: false,
            canvasArgb: 0xFFF2F5FC,
            surfaceArgb: 0xFFFFFFFF,
            chromeBarArgb: 0xFFFFFFFF,
            surfaceElevatedArgb: 0xFFEAF0FA,
            surfaceCodeArgb: 0xFFF4F7FC,
            surfaceCodeHeaderArgb: 0xFFE6ECF8,
            borderArgb: 0xFFDCE4F2,
            borderStrongArgb: 0xFFB8C7E2,
            primaryArgb: 0xFF4F6EF7,
            onPrimaryArgb: 0xFFFFFFFF,
            primarySoftArgb: 0xFFE4EAFF,
            primaryBorderArgb: 0xFFB7C7FF,
            heroGradientStartArgb: 0xFF4F6EF7,
            heroGradientEndArgb: 0xFF7C5CFF,
            accentArgb: 0xFF0D9488,
            onAccentArgb: 0xFFFFFFFF,
            accentSoftArgb: 0xFFE0F7F4,
            accentBorderArgb: 0xFF99E2D8,
            secondaryAccentArgb: 0xFF6D4AFF,
            secondarySoftArgb: 0xFFEDE9FE,
            userBubbleBgArgb: 0xFFDCE8FF,
            userBubbleBorderArgb: 0xFFB2CCFF,
            userBubbleTextArgb: 0xFF142A56,
            runningRowBgArgb: 0xFFE8FBF4,
            quotaTrackArgb: 0xFFE1E8F5,
            textPrimaryArgb: 0xFF111827,
            textSecondaryArgb: 0xFF475569,
            textMutedArgb: 0xFF64748B,
            successArgb: 0xFF059669,
            successBgArgb: 0xFFECFDF5,
            successBorderArgb: 0xFFA7F3D0,
            warningArgb: 0xFFD97706,
            warningBgArgb: 0xFFFFFBEB,
            warningBorderArgb: 0xFFFDE68A,
            errorArgb: 0xFFE11D48,
            errorBgArgb: 0xFFFFF1F2,
            errorBorderArgb: 0xFFFECDD3,
            infoArgb: 0xFF2563EB,
            infoBgArgb: 0xFFEFF6FF,
            infoBorderArgb: 0xFFBFDBFE,
            badgeCodexBgArgb: 0xFFEEF2FF,
            badgeCodexBorderArgb: 0xFFC7D2FE,
            badgeCodexTextArgb: 0xFF4338CA,
            badgeAgyBgArgb: 0xFFECFDF5,
            badgeAgyBorderArgb: 0xFFA7F3D0,
            badgeAgyTextArgb: 0xFF047857,
            badgeDshBgArgb: 0xFFEFF6FF,
            badgeDshBorderArgb: 0xFF93C5FD,
            badgeDshTextArgb: 0xFF1D4ED8
        )
    }

    /// Synthesizes full palette with automatic ink-contrast protection when custom overrides are applied.
    public static func build(from config: ClawThemeConfig) -> ClawPalette {
        let base = config.isDarkMode ? auroraDarkBase() : daylightBase()
        let ov = config.activeOverrides
        guard ov.hasAnyCustom else { return base }

        let canvas = ov.canvasArgb ?? base.canvasArgb
        let surface = ov.surfaceArgb ?? base.surfaceArgb
        let surfaceIsLight = ClawColorMath.luminance(surface) > 0.48

        let chromeBar: UInt32 = ov.chromeBarArgb ?? (
            (ov.surfaceArgb != nil || ov.canvasArgb != nil)
                ? ClawColorMath.lerp(canvas, surface, t: 0.65)
                : base.chromeBarArgb
        )

        let surfaceElevated: UInt32 = ov.surfaceArgb != nil
            ? (surfaceIsLight ? ClawColorMath.lerp(surface, 0xFF1E293B, t: 0.06) : ClawColorMath.lerp(surface, 0xFFFFFFFF, t: 0.08))
            : base.surfaceElevatedArgb

        let surfaceCode: UInt32 = (ov.canvasArgb != nil || ov.surfaceArgb != nil)
            ? (surfaceIsLight ? ClawColorMath.lerp(surface, 0xFF0F172A, t: 0.045) : ClawColorMath.lerp(canvas, 0xFF000000, t: 0.25))
            : base.surfaceCodeArgb

        let surfaceCodeHeader: UInt32 = (ov.canvasArgb != nil || ov.surfaceArgb != nil)
            ? (surfaceIsLight ? ClawColorMath.lerp(surface, 0xFF0F172A, t: 0.09) : ClawColorMath.lerp(surfaceCode, 0xFFFFFFFF, t: 0.06))
            : base.surfaceCodeHeaderArgb

        let border: UInt32 = ov.surfaceArgb != nil
            ? ClawColorMath.lerp(surface, surfaceIsLight ? 0xFF0F172A : 0xFFFFFFFF, t: 0.13)
            : base.borderArgb

        let borderStrong: UInt32 = ov.surfaceArgb != nil
            ? ClawColorMath.lerp(surface, surfaceIsLight ? 0xFF0F172A : 0xFFFFFFFF, t: 0.25)
            : base.borderStrongArgb

        let quotaTrack: UInt32 = ov.surfaceArgb != nil
            ? ClawColorMath.lerp(surface, surfaceIsLight ? 0xFF0F172A : 0xFFFFFFFF, t: 0.10)
            : base.quotaTrackArgb

        // Automatic contrast protection: flip ink colors if user picks light surface in dark mode or vice versa
        let textPrimary: UInt32
        let textSecondary: UInt32
        let textMuted: UInt32
        if surfaceIsLight == !base.isDark {
            textPrimary = base.textPrimaryArgb
            textSecondary = base.textSecondaryArgb
            textMuted = base.textMutedArgb
        } else if surfaceIsLight {
            textPrimary = 0xFF111827
            textSecondary = 0xFF475569
            textMuted = 0xFF64748B
        } else {
            textPrimary = 0xFFF4F7FE
            textSecondary = 0xFFA6B4D0
            textMuted = 0xFF7384A6
        }

        let primary = ov.primaryArgb ?? base.primaryArgb
        let onPrimary: UInt32 = ClawColorMath.luminance(primary) > 0.48 ? 0xFF0F172A : 0xFFFFFFFF
        let primarySoft: UInt32 = (ov.primaryArgb != nil || ov.surfaceArgb != nil)
            ? ClawColorMath.lerp(surface, primary, t: surfaceIsLight ? 0.15 : 0.24)
            : base.primarySoftArgb
        let primaryBorder: UInt32 = (ov.primaryArgb != nil || ov.surfaceArgb != nil)
            ? ClawColorMath.lerp(surface, primary, t: 0.46)
            : base.primaryBorderArgb
        let heroStart = ov.primaryArgb != nil ? primary : base.heroGradientStartArgb
        let heroEnd = ov.primaryArgb != nil ? ClawColorMath.shiftHue(primary, deltaDegrees: 22.0) : base.heroGradientEndArgb

        let accent = ov.accentArgb ?? base.accentArgb
        let onAccent: UInt32 = ClawColorMath.luminance(accent) > 0.45 ? 0xFF06201D : 0xFFFFFFFF
        let accentSoft: UInt32 = (ov.accentArgb != nil || ov.surfaceArgb != nil)
            ? ClawColorMath.lerp(surface, accent, t: surfaceIsLight ? 0.14 : 0.22)
            : base.accentSoftArgb
        let accentBorder: UInt32 = (ov.accentArgb != nil || ov.surfaceArgb != nil)
            ? ClawColorMath.lerp(surface, accent, t: 0.45)
            : base.accentBorderArgb

        let userBubbleBg = ov.userBubbleArgb ?? base.userBubbleBgArgb
        let bubbleIsLight = ClawColorMath.luminance(userBubbleBg) > 0.48
        let userBubbleText: UInt32 = ov.userBubbleArgb != nil
            ? (bubbleIsLight ? 0xFF111827 : 0xFFF8FAFC)
            : base.userBubbleTextArgb
        let userBubbleBorder: UInt32 = ov.userBubbleArgb != nil
            ? ClawColorMath.lerp(userBubbleBg, bubbleIsLight ? 0xFF0F172A : 0xFFFFFFFF, t: 0.18)
            : base.userBubbleBorderArgb

        let runningRowBg: UInt32 = (ov.accentArgb != nil || ov.surfaceArgb != nil)
            ? ClawColorMath.lerp(canvas, accent, t: surfaceIsLight ? 0.10 : 0.14)
            : base.runningRowBgArgb

        return ClawPalette(
            isDark: !surfaceIsLight,
            canvasArgb: canvas,
            surfaceArgb: surface,
            chromeBarArgb: chromeBar,
            surfaceElevatedArgb: surfaceElevated,
            surfaceCodeArgb: surfaceCode,
            surfaceCodeHeaderArgb: surfaceCodeHeader,
            borderArgb: border,
            borderStrongArgb: borderStrong,
            primaryArgb: primary,
            onPrimaryArgb: onPrimary,
            primarySoftArgb: primarySoft,
            primaryBorderArgb: primaryBorder,
            heroGradientStartArgb: heroStart,
            heroGradientEndArgb: heroEnd,
            accentArgb: accent,
            onAccentArgb: onAccent,
            accentSoftArgb: accentSoft,
            accentBorderArgb: accentBorder,
            secondaryAccentArgb: base.secondaryAccentArgb,
            secondarySoftArgb: base.secondarySoftArgb,
            userBubbleBgArgb: userBubbleBg,
            userBubbleBorderArgb: userBubbleBorder,
            userBubbleTextArgb: userBubbleText,
            runningRowBgArgb: runningRowBg,
            quotaTrackArgb: quotaTrack,
            textPrimaryArgb: textPrimary,
            textSecondaryArgb: textSecondary,
            textMutedArgb: textMuted,
            successArgb: base.successArgb,
            successBgArgb: base.successBgArgb,
            successBorderArgb: base.successBorderArgb,
            warningArgb: base.warningArgb,
            warningBgArgb: base.warningBgArgb,
            warningBorderArgb: base.warningBorderArgb,
            errorArgb: base.errorArgb,
            errorBgArgb: base.errorBgArgb,
            errorBorderArgb: base.errorBorderArgb,
            infoArgb: base.infoArgb,
            infoBgArgb: base.infoBgArgb,
            infoBorderArgb: base.infoBorderArgb,
            badgeCodexBgArgb: base.badgeCodexBgArgb,
            badgeCodexBorderArgb: base.badgeCodexBorderArgb,
            badgeCodexTextArgb: base.badgeCodexTextArgb,
            badgeAgyBgArgb: base.badgeAgyBgArgb,
            badgeAgyBorderArgb: base.badgeAgyBorderArgb,
            badgeAgyTextArgb: base.badgeAgyTextArgb,
            badgeDshBgArgb: base.badgeDshBgArgb,
            badgeDshBorderArgb: base.badgeDshBorderArgb,
            badgeDshTextArgb: base.badgeDshTextArgb
        )
    }
}

public enum ClawDimens {
    public static let spaceXs: CGFloat = 4
    public static let spaceSm: CGFloat = 8
    public static let spaceMd: CGFloat = 12
    public static let spaceLg: CGFloat = 16
    public static let spaceXl: CGFloat = 20

    public static let screenPadding: CGFloat = 16
    public static let cardPadding: CGFloat = 16
    public static let sectionGap: CGFloat = 16
    public static let itemGap: CGFloat = 10

    public static let cardRadius: CGFloat = 16
    public static let nestedRadius: CGFloat = 12
    public static let bubbleRadius: CGFloat = 18
    public static let pillRadius: CGFloat = 22
    public static let badgeRadius: CGFloat = 6
}

private struct ClawPaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: ClawPalette = .auroraDarkBase()
}

public extension EnvironmentValues {
    var clawPalette: ClawPalette {
        get { self[ClawPaletteEnvironmentKey.self] }
        set { self[ClawPaletteEnvironmentKey.self] = newValue }
    }
}

public struct ClawBridgeThemeContainer<Content: View>: View {
    public let config: ClawThemeConfig
    private let content: Content

    public init(config: ClawThemeConfig, @ViewBuilder content: () -> Content) {
        self.config = config
        self.content = content()
    }

    public var body: some View {
        let palette = ClawPalette.build(from: config)
        content
            .environment(\.clawPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .tint(palette.primary)
    }
}
