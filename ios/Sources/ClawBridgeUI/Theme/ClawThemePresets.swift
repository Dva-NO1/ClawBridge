import Foundation
import SwiftUI

public struct ThemePresetOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let previewArgb: UInt32
    public let overrides: SectionColorOverrides

    public var previewColor: Color { Color(argb: previewArgb) }

    public init(id: String, name: String, previewArgb: UInt32, overrides: SectionColorOverrides) {
        self.id = id
        self.name = name
        self.previewArgb = previewArgb
        self.overrides = overrides
    }
}

/// 10 Curated Theme Presets (5 Night + 5 Day), 1:1 aligned with Android `ThemeColorPicker.kt`.
public enum ClawThemePresets {
    public static let darkPresets: [ThemePresetOption] = [
        ThemePresetOption(
            id: "aurora_default",
            name: "极光晴空",
            previewArgb: 0xFF6384FF,
            overrides: SectionColorOverrides()
        ),
        ThemePresetOption(
            id: "sakura_night",
            name: "星夜樱粉",
            previewArgb: 0xFFF472B6,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFF16111F,
                surfaceArgb: 0xFF211A2E,
                chromeBarArgb: 0xFF1A1426,
                primaryArgb: 0xFFF472B6,
                accentArgb: 0xFFFB7185,
                userBubbleArgb: 0xFF4A2545
            )
        ),
        ThemePresetOption(
            id: "mint_forest",
            name: "森系薄荷",
            previewArgb: 0xFF34D399,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFF0D1917,
                surfaceArgb: 0xFF152623,
                chromeBarArgb: 0xFF101F1D,
                primaryArgb: 0xFF10B981,
                accentArgb: 0xFF2DD4BF,
                userBubbleArgb: 0xFF1B433B
            )
        ),
        ThemePresetOption(
            id: "twilight_violet",
            name: "暮光紫罗兰",
            previewArgb: 0xFFA78BFA,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFF121024,
                surfaceArgb: 0xFF1C1936,
                chromeBarArgb: 0xFF16132C,
                primaryArgb: 0xFF8B5CF6,
                accentArgb: 0xFFC084FC,
                userBubbleArgb: 0xFF372963
            )
        ),
        ThemePresetOption(
            id: "ocean_amber",
            name: "深海暖珀",
            previewArgb: 0xFFF59E0B,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFF0E1624,
                surfaceArgb: 0xFF172236,
                chromeBarArgb: 0xFF121B2C,
                primaryArgb: 0xFFF59E0B,
                accentArgb: 0xFF38BDF8,
                userBubbleArgb: 0xFF1E3A5F
            )
        ),
    ]

    public static let lightPresets: [ThemePresetOption] = [
        ThemePresetOption(
            id: "daylight_default",
            name: "晨曦晴空",
            previewArgb: 0xFF4F6EF7,
            overrides: SectionColorOverrides()
        ),
        ThemePresetOption(
            id: "peach_cream",
            name: "蜜桃奶油",
            previewArgb: 0xFFEC4899,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFFFFF7F5,
                surfaceArgb: 0xFFFFFFFF,
                chromeBarArgb: 0xFFFFFCFB,
                primaryArgb: 0xFFEC4899,
                accentArgb: 0xFFF43F5E,
                userBubbleArgb: 0xFFFFE4EC
            )
        ),
        ThemePresetOption(
            id: "mint_breeze",
            name: "薄荷清风",
            previewArgb: 0xFF10B981,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFFF0FAF7,
                surfaceArgb: 0xFFFFFFFF,
                chromeBarArgb: 0xFFF8FEFC,
                primaryArgb: 0xFF059669,
                accentArgb: 0xFF0D9488,
                userBubbleArgb: 0xFFD1FAE5
            )
        ),
        ThemePresetOption(
            id: "lavender_mist",
            name: "薰衣草雾",
            previewArgb: 0xFF7C3AED,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFFF6F4FE,
                surfaceArgb: 0xFFFFFFFF,
                chromeBarArgb: 0xFFFAF9FF,
                primaryArgb: 0xFF7C3AED,
                accentArgb: 0xFF6366F1,
                userBubbleArgb: 0xFFEDE9FE
            )
        ),
        ThemePresetOption(
            id: "pure_paper",
            name: "极简纯白",
            previewArgb: 0xFF2563EB,
            overrides: SectionColorOverrides(
                canvasArgb: 0xFFF8FAFC,
                surfaceArgb: 0xFFFFFFFF,
                chromeBarArgb: 0xFFFFFFFF,
                primaryArgb: 0xFF1E293B,
                accentArgb: 0xFF2563EB,
                userBubbleArgb: 0xFFE2E8F0
            )
        ),
    ]

    public static func presets(isDark: Bool) -> [ThemePresetOption] {
        isDark ? darkPresets : lightPresets
    }
}
