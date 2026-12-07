import Foundation
import SwiftUI

// MARK: - Brand Kind & Metadata (1:1 Aligned with Android ClientBrandIcons.kt v2.3.5)

/// Official desktop client brand identity for ClawBridge iOS.
///
/// - `antigravity`: Official Google Antigravity levitating arch / delta mark
/// - `codex`: Official OpenAI / Codex 6-petal blossom knot
/// - `dsh`: Official DeepSeek Whale-Shark brand mark (`FISH_LOGO_PATH`)
public enum ClientBrandKind: String, CaseIterable, Sendable, Equatable, Hashable, Identifiable {
    case antigravity = "antigravity"
    case codex = "codex"
    case dsh = "dsh"

    public var id: String { rawValue }

    /// Parses a raw client source identifier case-insensitively.
    ///
    /// Recognizes official wire keys and aliases (`"antigravity"` / `"agy"`,
    /// `"codex"` / `"openai"`, `"dsh"` / `"deepseek"`). Returns `nil` for `"all"`,
    /// empty strings, or unknown sources so views can render the fallback glyph.
    public init?(source: String) {
        switch source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "antigravity", "agy":
            self = .antigravity
        case "codex", "openai":
            self = .codex
        case "dsh", "deepseek":
            self = .dsh
        default:
            return nil
        }
    }

    /// Canonical English display name (`"Antigravity"`, `"Codex"`, `"DSH"`).
    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        case .dsh: return "DSH"
        }
    }

    /// Localized Chinese-friendly title matching Android desktop selector cards.
    public var localizedName: String {
        switch self {
        case .antigravity: return "反重力"
        case .codex: return "Codex"
        case .dsh: return "DSH"
        }
    }

    /// Compact pill badge label matching Android `SourceBadge` / `CompactSourceBadge`.
    public var badgeLabel: String {
        switch self {
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case .dsh: return "DSH"
        }
    }

    /// Canonical brand display name for any raw `source` string (`"Antigravity"`, `"Codex"`,
    /// `"DSH"`, `"全部"` for `"all"`/empty, or trimmed fallback text for unknown sources).
    public static func canonicalName(for source: String) -> String {
        if let kind = ClientBrandKind(source: source) {
            return kind.displayName
        }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "all" {
            return "全部"
        }
        return trimmed
    }

    /// Normalizes a raw source key to one of `"antigravity"`, `"codex"`, or `"dsh"`,
    /// matching Android `normalizeClientSource(source)` (defaulting unknown to `"antigravity"`).
    public static func normalizedKey(for source: String) -> String {
        (ClientBrandKind(source: source) ?? .antigravity).rawValue
    }

    /// Badge background color from the active `ClawPalette`.
    public func badgeBackground(in palette: ClawPalette) -> Color {
        switch self {
        case .antigravity: return palette.badgeAgyBg
        case .codex: return palette.badgeCodexBg
        case .dsh: return palette.badgeDshBg
        }
    }

    /// Badge border color from the active `ClawPalette`.
    public func badgeBorder(in palette: ClawPalette) -> Color {
        switch self {
        case .antigravity: return palette.badgeAgyBorder
        case .codex: return palette.badgeCodexBorder
        case .dsh: return palette.badgeDshBorder
        }
    }

    /// Badge foreground text color from the active `ClawPalette`.
    public func badgeText(in palette: ClawPalette) -> Color {
        switch self {
        case .antigravity: return palette.badgeAgyText
        case .codex: return palette.badgeCodexText
        case .dsh: return palette.badgeDshText
        }
    }

    /// Default brand tint color for monochrome contexts (matches Android `ClientBrandIcons.kt`).
    public func brandTint(in palette: ClawPalette) -> Color {
        switch self {
        case .antigravity:
            return Color(argb: ClientBrandPalette.antigravityBlueTopArgb)
        case .codex:
            return palette.badgeCodexText
        case .dsh:
            return ClientBrandPalette.dshOfficialColor(isDark: palette.isDark)
        }
    }
}

// MARK: - Official Brand Color Constants (1:1 Android v2.3.5)

public enum ClientBrandPalette {
    // DeepSeek / DSH official whale-shark blue
    public static let dshOfficialBlueLightArgb: UInt32 = 0xFF4D_6BFE
    public static let dshOfficialBlueDarkArgb: UInt32 = 0xFF6C_8EFF

    // OpenAI / Codex official indigo fallback
    public static let codexOfficialIndigoArgb: UInt32 = 0xFF4F_46E5

    // Google Antigravity multi-stop arch gradient colors
    public static let antigravityBlueTopArgb: UInt32 = 0xFF3D_8EFF
    public static let antigravityBlueBottomArgb: UInt32 = 0xFF28_78F8
    public static let antigravityLimeGlowInnerArgb: UInt32 = 0xD9A8_CA44
    public static let antigravityLimeGlowMidArgb: UInt32 = 0x7352_B788
    public static let antigravityLimeGlowClearArgb: UInt32 = 0x0052_B788
    public static let antigravitySunriseInnerArgb: UInt32 = 0xFFF7_6934
    public static let antigravitySunriseMidArgb: UInt32 = 0xB3F3_802D
    public static let antigravitySunriseClearArgb: UInt32 = 0x00F3_802D

    public static func dshOfficialColor(isDark: Bool) -> Color {
        Color(argb: isDark ? dshOfficialBlueDarkArgb : dshOfficialBlueLightArgb)
    }
}

// MARK: - 24x24 Viewport Path Builder

private struct Viewport24PathBuilder {
    var path = Path()
    private let scale: CGFloat
    private let offsetX: CGFloat
    private let offsetY: CGFloat
    private var currentX: CGFloat = 0
    private var currentY: CGFloat = 0
    private var subpathStartX: CGFloat = 0
    private var subpathStartY: CGFloat = 0

    init(in rect: CGRect) {
        let side = min(rect.width, rect.height)
        self.scale = side / 24.0
        self.offsetX = rect.minX + (rect.width - side) * 0.5
        self.offsetY = rect.minY + (rect.height - side) * 0.5
    }

    private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: offsetX + x * scale, y: offsetY + y * scale)
    }

    mutating func moveTo(_ x: CGFloat, _ y: CGFloat) {
        currentX = x
        currentY = y
        subpathStartX = x
        subpathStartY = y
        path.move(to: pt(x, y))
    }

    mutating func lineTo(_ x: CGFloat, _ y: CGFloat) {
        currentX = x
        currentY = y
        path.addLine(to: pt(x, y))
    }

    mutating func verticalLineTo(_ y: CGFloat) {
        currentY = y
        path.addLine(to: pt(currentX, y))
    }

    mutating func horizontalLineTo(_ x: CGFloat) {
        currentX = x
        path.addLine(to: pt(x, currentY))
    }

    mutating func curveTo(
        _ x1: CGFloat, _ y1: CGFloat,
        _ x2: CGFloat, _ y2: CGFloat,
        _ x3: CGFloat, _ y3: CGFloat
    ) {
        currentX = x3
        currentY = y3
        path.addCurve(
            to: pt(x3, y3),
            control1: pt(x1, y1),
            control2: pt(x2, y2)
        )
    }

    mutating func close() {
        currentX = subpathStartX
        currentY = subpathStartY
        path.closeSubpath()
    }

    mutating func addRoundedTile(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat) {
        let tileRect = CGRect(
            x: offsetX + x * scale,
            y: offsetY + y * scale,
            width: width * scale,
            height: height * scale
        )
        let r = radius * scale
        path.addRoundedRect(in: tileRect, cornerSize: CGSize(width: r, height: r), style: .continuous)
    }
}

// MARK: - 1. Official Google Antigravity Mark Shape (24x24 Optically Normalized Arch)

/// Official Google Antigravity levitating arch / delta mark ported 1:1 from Android `ClientBrandIcons.kt`.
public struct AntigravityMarkShape: Shape, Sendable {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        var b = Viewport24PathBuilder(in: rect)
        b.moveTo(20.126, 20.793)
        b.curveTo(21.243, 21.631, 22.918, 21.073, 21.382, 19.537)
        b.curveTo(16.776, 15.071, 17.753, 2.788, 12.031, 2.788)
        b.curveTo(6.308, 2.788, 7.285, 15.071, 2.679, 19.537)
        b.curveTo(1.004, 21.212, 2.819, 21.631, 3.935, 20.793)
        b.curveTo(8.262, 17.862, 7.983, 12.698, 12.031, 12.698)
        b.curveTo(16.078, 12.698, 15.799, 17.862, 20.126, 20.793)
        b.close()
        return b.path
    }
}

// MARK: - 2. Official OpenAI / Codex 6-Petal Blossom Knot Shape (24x24, EvenOdd Fill)

/// Official OpenAI / Codex 6-petal blossom knot ported 1:1 from Android `ClientBrandIcons.kt`.
/// Must be filled with `FillStyle(eoFill: true)` for crisp transparent negative-space cutouts.
public struct CodexMarkShape: Shape, Sendable {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        var b = Viewport24PathBuilder(in: rect)

        // Subpath 1: Top-right petal negative-space cutout
        b.moveTo(9.5545, 9.1695)
        b.verticalLineTo(7.1923)
        b.curveTo(9.5545, 7.0258, 9.6169, 6.9008, 9.7626, 6.8177)
        b.lineTo(13.7379, 4.5283)
        b.curveTo(14.279, 4.2161, 14.9242, 4.0705, 15.5902, 4.0705)
        b.curveTo(18.0876, 4.0705, 19.6695, 6.0061, 19.6695, 8.0665)
        b.curveTo(19.6695, 8.2121, 19.6695, 8.3786, 19.6486, 8.5452)
        b.lineTo(15.5277, 6.1309)
        b.curveTo(15.278, 5.9852, 15.028, 5.9852, 14.7784, 6.1309)
        b.lineTo(9.5545, 9.1695)
        b.close()

        // Subpath 2: Right petal negative-space cutout
        b.moveTo(18.8368, 16.8702)
        b.verticalLineTo(12.1456)
        b.curveTo(18.8368, 11.8542, 18.7119, 11.6461, 18.4622, 11.5005)
        b.lineTo(13.2383, 8.4618)
        b.lineTo(14.9449, 7.4836)
        b.curveTo(15.0905, 7.4004, 15.2155, 7.4004, 15.3611, 7.4836)
        b.lineTo(19.3364, 9.7729)
        b.curveTo(20.4812, 10.4391, 21.2512, 11.8542, 21.2512, 13.2277)
        b.curveTo(21.2512, 14.8094, 20.3147, 16.2664, 18.8368, 16.87)
        b.verticalLineTo(16.8702)
        b.close()

        // Subpath 3: Top-left petal negative-space cutout
        b.moveTo(8.3265, 12.7077)
        b.lineTo(6.6199, 11.7088)
        b.curveTo(6.4742, 11.6256, 6.4118, 11.5006, 6.4118, 11.3342)
        b.verticalLineTo(6.7554)
        b.curveTo(6.4118, 4.5285, 8.1184, 2.8426, 10.4286, 2.8426)
        b.curveTo(11.3029, 2.8426, 12.1144, 3.134, 12.8014, 3.6543)
        b.lineTo(8.7013, 6.027)
        b.curveTo(8.4516, 6.1727, 8.3267, 6.3808, 8.3267, 6.6722)
        b.verticalLineTo(12.7078)
        b.lineTo(8.3265, 12.7077)
        b.close()

        // Subpath 4: Center hexagonal negative-space cutout
        b.moveTo(12.0, 14.8306)
        b.lineTo(9.5545, 13.457)
        b.verticalLineTo(10.5432)
        b.lineTo(12.0, 9.1697)
        b.lineTo(14.4453, 10.5432)
        b.verticalLineTo(13.457)
        b.lineTo(12.0, 14.8306)
        b.close()

        // Subpath 5: Bottom-right petal negative-space cutout
        b.moveTo(13.5714, 21.1577)
        b.curveTo(12.6971, 21.1577, 11.8856, 20.8663, 11.1986, 20.3459)
        b.lineTo(15.2986, 17.9732)
        b.curveTo(15.5484, 17.8276, 15.6733, 17.6195, 15.6733, 17.328)
        b.verticalLineTo(11.2924)
        b.lineTo(17.4008, 12.2913)
        b.curveTo(17.5465, 12.3744, 17.609, 12.4994, 17.609, 12.666)
        b.verticalLineTo(17.2446)
        b.curveTo(17.609, 19.4715, 15.8814, 21.1575, 13.5714, 21.1575)
        b.verticalLineTo(21.1577)
        b.close()

        // Subpath 6: Left petal negative-space cutout
        b.moveTo(8.6387, 16.5165)
        b.lineTo(4.6634, 14.2271)
        b.curveTo(3.5186, 13.5611, 2.7486, 12.1458, 2.7486, 10.7723)
        b.curveTo(2.7486, 9.1697, 3.706, 7.7336, 5.1836, 7.13)
        b.verticalLineTo(11.8752)
        b.curveTo(5.1836, 12.1668, 5.3086, 12.3749, 5.5583, 12.5205)
        b.lineTo(10.7615, 15.5382)
        b.lineTo(9.0549, 16.5165)
        b.curveTo(8.9092, 16.5996, 8.7843, 16.5996, 8.6387, 16.5165)
        b.close()

        // Subpath 7: Bottom-left petal negative-space cutout
        b.moveTo(8.4099, 19.9297)
        b.curveTo(6.058, 19.9297, 4.3305, 18.1607, 4.3305, 15.9753)
        b.curveTo(4.3305, 15.8088, 4.3514, 15.6422, 4.3721, 15.4757)
        b.lineTo(8.4721, 17.8484)
        b.curveTo(8.7218, 17.9941, 8.9717, 17.9941, 9.2214, 17.8484)
        b.lineTo(14.4453, 14.8307)
        b.verticalLineTo(16.8079)
        b.curveTo(14.4453, 16.9745, 14.3829, 17.0994, 14.2372, 17.1826)
        b.lineTo(10.262, 19.472)
        b.curveTo(9.7208, 19.7841, 9.0756, 19.9297, 8.4097, 19.9297)
        b.horizontalLineTo(8.4099)
        b.close()

        // Subpath 8: Outer 6-petal blossom contour
        b.moveTo(13.5714, 22.4063)
        b.curveTo(16.0897, 22.4063, 18.1917, 20.6165, 18.6705, 18.2438)
        b.curveTo(21.0014, 17.6402, 22.5, 15.4549, 22.5, 13.228)
        b.curveTo(22.5, 11.7711, 21.8757, 10.3558, 20.7518, 9.336)
        b.curveTo(20.8558, 8.8989, 20.9183, 8.4618, 20.9183, 8.0249)
        b.curveTo(20.9183, 5.0488, 18.504, 2.8217, 15.715, 2.8217)
        b.curveTo(15.1532, 2.8217, 14.6121, 2.9048, 14.0709, 3.0922)
        b.curveTo(13.1342, 2.1765, 11.8439, 1.5937, 10.4286, 1.5937)
        b.curveTo(7.9103, 1.5937, 5.8083, 3.3835, 5.3295, 5.7562)
        b.curveTo(2.9985, 6.3599, 1.5, 8.5452, 1.5, 10.772)
        b.curveTo(1.5, 12.229, 2.1243, 13.6442, 3.2482, 14.664)
        b.curveTo(3.1442, 15.1011, 3.0817, 15.5382, 3.0817, 15.9751)
        b.curveTo(3.0817, 18.9513, 5.496, 21.1784, 8.2849, 21.1784)
        b.curveTo(8.8468, 21.1784, 9.3879, 21.0952, 9.9291, 20.9078)
        b.curveTo(10.8656, 21.8235, 12.156, 22.4063, 13.5714, 22.4063)
        b.close()

        return b.path
    }
}

// MARK: - 3. Official DeepSeek / DSH Whale-Shark Mark Shape (FISH_LOGO_PATH, 24x24, EvenOdd Fill)

/// Official DeepSeek / DSH Whale-Shark silhouette ported 1:1 from Android `ClientBrandIcons.kt`.
/// Includes outer shark silhouette + transparent EvenOdd cutouts for belly, eye glint, and eye crescent.
public struct DshSharkMarkShape: Shape, Sendable {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        var b = Viewport24PathBuilder(in: rect)

        // Subpath 1: Outer silhouette (dorsal fin, forked tail fluke, rounded head, pectoral flipper)
        b.moveTo(22.769, 5.264)
        b.curveTo(22.536, 5.15, 22.436, 5.367, 22.299, 5.478)
        b.curveTo(22.253, 5.513, 22.213, 5.56, 22.174, 5.603)
        b.curveTo(21.833, 5.966, 21.435, 6.205, 20.916, 6.177)
        b.curveTo(20.156, 6.134, 19.507, 6.373, 18.933, 6.954)
        b.curveTo(18.811, 6.238, 18.406, 5.81, 17.789, 5.535)
        b.curveTo(17.467, 5.393, 17.141, 5.25, 16.914, 4.94)
        b.curveTo(16.757, 4.719, 16.714, 4.473, 16.635, 4.23)
        b.curveTo(16.584, 4.084, 16.534, 3.934, 16.366, 3.909)
        b.curveTo(16.183, 3.88, 16.111, 4.034, 16.04, 4.162)
        b.curveTo(15.753, 4.686, 15.642, 5.264, 15.652, 5.849)
        b.curveTo(15.678, 7.165, 16.233, 8.214, 17.338, 8.959)
        b.curveTo(17.463, 9.045, 17.495, 9.13, 17.456, 9.255)
        b.curveTo(17.38, 9.512, 17.291, 9.761, 17.212, 10.018)
        b.curveTo(17.162, 10.182, 17.087, 10.218, 16.911, 10.147)
        b.curveTo(16.305, 9.894, 15.782, 9.519, 15.319, 9.066)
        b.curveTo(14.534, 8.307, 13.824, 7.468, 12.938, 6.812)
        b.curveTo(12.73, 6.658, 12.522, 6.516, 12.307, 6.38)
        b.curveTo(11.404, 5.503, 12.425, 4.782, 12.662, 4.697)
        b.curveTo(12.909, 4.608, 12.748, 4.301, 11.949, 4.304)
        b.curveTo(11.149, 4.308, 10.418, 4.576, 9.485, 4.932)
        b.curveTo(9.349, 4.986, 9.206, 5.025, 9.059, 5.057)
        b.curveTo(8.213, 4.897, 7.334, 4.861, 6.417, 4.965)
        b.curveTo(4.689, 5.157, 3.308, 5.974, 2.294, 7.369)
        b.curveTo(1.075, 9.045, 0.788, 10.949, 1.139, 12.936)
        b.curveTo(1.508, 15.029, 2.577, 16.763, 4.219, 18.118)
        b.curveTo(5.922, 19.523, 7.883, 20.211, 10.12, 20.079)
        b.curveTo(11.479, 20.001, 12.992, 19.819, 14.699, 18.375)
        b.curveTo(15.129, 18.589, 15.581, 18.674, 16.33, 18.739)
        b.curveTo(16.907, 18.792, 17.463, 18.71, 17.893, 18.621)
        b.curveTo(18.567, 18.478, 18.52, 17.854, 18.277, 17.74)
        b.curveTo(16.301, 16.82, 16.735, 17.194, 16.341, 16.891)
        b.curveTo(17.344, 15.703, 18.878, 13.593, 19.351, 10.719)
        b.curveTo(19.397, 10.401, 19.457, 9.954, 19.449, 9.697)
        b.curveTo(19.446, 9.541, 19.482, 9.48, 19.661, 9.462)
        b.curveTo(20.156, 9.405, 20.636, 9.269, 21.077, 9.027)
        b.curveTo(22.357, 8.328, 22.874, 7.179, 22.995, 5.803)
        b.curveTo(23.013, 5.592, 22.991, 5.375, 22.769, 5.264)
        b.close()

        // Subpath 2: Belly negative-space cutout
        b.moveTo(11.615, 17.654)
        b.curveTo(9.701, 16.149, 8.772, 15.654, 8.389, 15.675)
        b.curveTo(8.03, 15.696, 8.095, 16.107, 8.173, 16.374)
        b.curveTo(8.256, 16.638, 8.363, 16.82, 8.514, 17.052)
        b.curveTo(8.618, 17.205, 8.69, 17.433, 8.41, 17.605)
        b.curveTo(7.793, 17.986, 6.721, 17.477, 6.671, 17.451)
        b.curveTo(5.423, 16.717, 4.38, 15.747, 3.645, 14.42)
        b.curveTo(2.935, 13.143, 2.523, 11.773, 2.455, 10.312)
        b.curveTo(2.437, 9.959, 2.541, 9.834, 2.892, 9.77)
        b.curveTo(3.355, 9.684, 3.832, 9.666, 4.294, 9.734)
        b.curveTo(6.248, 10.019, 7.911, 10.893, 9.306, 12.277)
        b.curveTo(10.102, 13.065, 10.704, 14.007, 11.324, 14.927)
        b.curveTo(11.984, 15.904, 12.694, 16.835, 13.598, 17.598)
        b.curveTo(13.917, 17.866, 14.171, 18.069, 14.415, 18.219)
        b.curveTo(13.68, 18.301, 12.454, 18.319, 11.615, 17.655)
        b.lineTo(11.615, 17.654)
        b.close()

        // Subpath 3: Eye glint / pupil negative-space cutout
        b.moveTo(12.533, 11.752)
        b.curveTo(12.533, 11.595, 12.658, 11.47, 12.816, 11.47)
        b.curveTo(12.852, 11.47, 12.884, 11.477, 12.913, 11.488)
        b.curveTo(12.952, 11.502, 12.988, 11.523, 13.017, 11.555)
        b.curveTo(13.067, 11.605, 13.096, 11.677, 13.096, 11.752)
        b.curveTo(13.096, 11.908, 12.97, 12.033, 12.813, 12.033)
        b.curveTo(12.655, 12.033, 12.533, 11.908, 12.533, 11.752)
        b.close()

        // Subpath 4: Eye crescent negative-space cutout
        b.moveTo(15.383, 13.214)
        b.curveTo(15.2, 13.289, 15.017, 13.353, 14.842, 13.36)
        b.curveTo(14.569, 13.374, 14.272, 13.263, 14.11, 13.128)
        b.curveTo(13.859, 12.918, 13.68, 12.8, 13.605, 12.433)
        b.curveTo(13.573, 12.276, 13.591, 12.033, 13.619, 11.894)
        b.curveTo(13.684, 11.594, 13.612, 11.402, 13.401, 11.227)
        b.curveTo(13.229, 11.085, 13.01, 11.045, 12.769, 11.045)
        b.curveTo(12.68, 11.045, 12.597, 11.006, 12.536, 10.974)
        b.curveTo(12.436, 10.924, 12.353, 10.799, 12.432, 10.646)
        b.curveTo(12.457, 10.596, 12.579, 10.475, 12.608, 10.454)
        b.curveTo(12.934, 10.268, 13.31, 10.329, 13.658, 10.468)
        b.curveTo(13.981, 10.6, 14.225, 10.842, 14.576, 11.185)
        b.curveTo(14.935, 11.598, 14.999, 11.712, 15.204, 12.023)
        b.curveTo(15.365, 12.266, 15.512, 12.515, 15.613, 12.8)
        b.curveTo(15.673, 12.978, 15.595, 13.124, 15.383, 13.214)
        b.close()

        return b.path
    }
}

// MARK: - 4. Fallback Glyph Shape for "all" / Unknown Sources (24x24)

/// Crisp 2x2 rounded-tile vector mark rendered for `"all"` or unrecognized client sources.
public struct ClientFallbackMarkShape: Shape, Sendable {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        var b = Viewport24PathBuilder(in: rect)
        b.addRoundedTile(x: 3.5, y: 3.5, width: 7.2, height: 7.2, radius: 2.0)
        b.addRoundedTile(x: 13.3, y: 3.5, width: 7.2, height: 7.2, radius: 2.0)
        b.addRoundedTile(x: 3.5, y: 13.3, width: 7.2, height: 7.2, radius: 2.0)
        b.addRoundedTile(x: 13.3, y: 13.3, width: 7.2, height: 7.2, radius: 2.0)
        return b.path
    }
}

// MARK: - Unified Brand Icon SwiftUI View

/// Renders the official client brand mark for `"antigravity"`, `"codex"`, or `"dsh"`,
/// plus a crisp 2x2 grid fallback glyph for `"all"` / unknown sources.
///
/// Styling matches Android `ClientBrandIcons.kt` (v2.3.5) 1:1:
/// - **Antigravity**: Multi-stop electric-blue / lime-emerald / sunrise-orange arch (or solid `colorOverride`)
/// - **Codex**: Theme-aware high-contrast OpenAI indigo (`palette.badgeCodexText`)
/// - **DSH**: Official DeepSeek whale-shark blue (`#6C8EFF` dark / `#4D6BFE` light)
/// - **Fallback (`"all"` / unknown)**: Clean 2x2 rounded-tile mark in `palette.textSecondary`
public struct ClientBrandIconView: View {
    @Environment(\.clawPalette) private var palette

    public let source: String
    public let size: CGFloat
    public let colorOverride: Color?
    public let showContainer: Bool

    public init(
        source: String,
        size: CGFloat = 16,
        colorOverride: Color? = nil,
        showContainer: Bool = false
    ) {
        self.source = source
        self.size = size
        self.colorOverride = colorOverride
        self.showContainer = showContainer
    }

    public init(
        kind: ClientBrandKind,
        size: CGFloat = 16,
        colorOverride: Color? = nil,
        showContainer: Bool = false
    ) {
        self.source = kind.rawValue
        self.size = size
        self.colorOverride = colorOverride
        self.showContainer = showContainer
    }

    public var body: some View {
        let brand = ClientBrandKind(source: source)
        let tagSuffix: String = {
            if let brand { return brand.rawValue }
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed == "all" ? "all" : "unknown"
        }()

        Group {
            if showContainer {
                let containerSize = max(size + 6, (size * 1.6).rounded(.up))
                let cornerRadius = max(6, (containerSize * 0.29).rounded())
                let containerBg = brand?.badgeBackground(in: palette) ?? palette.surfaceElevated
                let containerBorder: Color = {
                    guard let brand else { return palette.border }
                    return palette.isDark
                        ? brand.badgeBorder(in: palette)
                        : brand.badgeText(in: palette).opacity(0.35)
                }()

                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(containerBg)
                    iconGlyph(for: brand)
                }
                .frame(width: containerSize, height: containerSize)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(containerBorder, lineWidth: 1)
                )
            } else {
                iconGlyph(for: brand)
            }
        }
        .accessibilityLabel(ClientBrandKind.canonicalName(for: source))
        .accessibilityIdentifier("client_brand_icon_\(tagSuffix)")
    }

    @ViewBuilder
    private func iconGlyph(for brand: ClientBrandKind?) -> some View {
        let eoStyle = FillStyle(eoFill: true, antialiased: true)

        switch brand {
        case .some(.antigravity):
            if let colorOverride {
                AntigravityMarkShape()
                    .fill(colorOverride, style: eoStyle)
                    .frame(width: size, height: size)
            } else {
                ZStack {
                    // Base Electric Google Blue arch
                    AntigravityMarkShape()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(argb: ClientBrandPalette.antigravityBlueTopArgb),
                                    Color(argb: ClientBrandPalette.antigravityBlueBottomArgb),
                                ],
                                startPoint: UnitPoint(x: 0.5, y: 2.8 / 24.0),
                                endPoint: UnitPoint(x: 0.5, y: 21.2 / 24.0)
                            ),
                            style: eoStyle
                        )
                    // Upper-left warm lime-emerald glow
                    AntigravityMarkShape()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(argb: ClientBrandPalette.antigravityLimeGlowInnerArgb),
                                    Color(argb: ClientBrandPalette.antigravityLimeGlowMidArgb),
                                    Color(argb: ClientBrandPalette.antigravityLimeGlowClearArgb),
                                ],
                                center: UnitPoint(x: 9.4 / 24.0, y: 4.6 / 24.0),
                                startRadius: 0,
                                endRadius: max(0.5, size * (6.0 / 24.0))
                            ),
                            style: eoStyle
                        )
                    // Apex sunrise orange-red glow
                    AntigravityMarkShape()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(argb: ClientBrandPalette.antigravitySunriseInnerArgb),
                                    Color(argb: ClientBrandPalette.antigravitySunriseMidArgb),
                                    Color(argb: ClientBrandPalette.antigravitySunriseClearArgb),
                                ],
                                center: UnitPoint(x: 14.0 / 24.0, y: 4.0 / 24.0),
                                startRadius: 0,
                                endRadius: max(0.5, size * (6.4 / 24.0))
                            ),
                            style: eoStyle
                        )
                }
                .frame(width: size, height: size)
            }

        case .some(.codex):
            let tint = colorOverride ?? palette.badgeCodexText
            CodexMarkShape()
                .fill(tint, style: eoStyle)
                .frame(width: size, height: size)

        case .some(.dsh):
            let tint = colorOverride ?? ClientBrandPalette.dshOfficialColor(isDark: palette.isDark)
            DshSharkMarkShape()
                .fill(tint, style: eoStyle)
                .frame(width: size, height: size)

        case .none:
            let tint = colorOverride ?? palette.textSecondary
            ClientFallbackMarkShape()
                .fill(tint, style: eoStyle)
                .frame(width: size, height: size)
        }
    }
}
