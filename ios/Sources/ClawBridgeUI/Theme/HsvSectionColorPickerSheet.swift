import Foundation
import SwiftUI

/// Settings Theme Card: 1-Tap Night/Day Toggle + 10 Curated Presets + 6-Section Interactive 2D HSV Color Picker.
public struct ThemeCustomizationCard: View {
    @Environment(\.clawPalette) private var palette
    public let themeConfig: ClawThemeConfig
    public let onSetDarkMode: (Bool) -> Void
    public let onUpdateSectionColor: (ThemeSectionKey, UInt32?) -> Void
    public let onApplyPreset: (ThemePresetOption) -> Void
    public let onResetCurrentMode: () -> Void

    @State private var editingSection: ThemeSectionKey?

    public init(
        themeConfig: ClawThemeConfig,
        onSetDarkMode: @escaping (Bool) -> Void,
        onUpdateSectionColor: @escaping (ThemeSectionKey, UInt32?) -> Void,
        onApplyPreset: @escaping (ThemePresetOption) -> Void,
        onResetCurrentMode: @escaping () -> Void
    ) {
        self.themeConfig = themeConfig
        self.onSetDarkMode = onSetDarkMode
        self.onUpdateSectionColor = onUpdateSectionColor
        self.onApplyPreset = onApplyPreset
        self.onResetCurrentMode = onResetCurrentMode
    }

    public var body: some View {
        let basePalette = themeConfig.isDarkMode ? ClawPalette.auroraDarkBase() : ClawPalette.daylightBase()
        let currentPalette = ClawPalette.build(from: themeConfig)
        let presets = ClawThemePresets.presets(isDark: themeConfig.isDarkMode)

        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            // Header + Reset Button
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("外观与主题配色")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                }
                Spacer()
                if themeConfig.activeOverrides.hasAnyCustom {
                    Button(action: onResetCurrentMode) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 12, weight: .semibold))
                            Text("恢复默认")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("btn_reset_theme_colors")
                }
            }

            // 1. One-Tap Night vs Day Segmented Toggle
            HStack(spacing: 8) {
                modeToggleButton(
                    title: "黑夜模式",
                    sfSymbol: "moon.stars.fill",
                    selected: themeConfig.isDarkMode,
                    identifier: "btn_mode_dark"
                ) {
                    onSetDarkMode(true)
                }

                modeToggleButton(
                    title: "白天模式",
                    sfSymbol: "sun.max.fill",
                    selected: !themeConfig.isDarkMode,
                    identifier: "btn_mode_light"
                ) {
                    onSetDarkMode(false)
                }
            }

            // 2. Curated Presets Strip (5 Dark + 5 Light = 10 Presets)
            VStack(alignment: .leading, spacing: 6) {
                Text(themeConfig.isDarkMode ? "精选夜间主题预设" : "精选日间主题预设")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets) { preset in
                            let selected = themeConfig.activeOverrides == preset.overrides
                            Button {
                                onApplyPreset(preset)
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(preset.previewColor)
                                        .frame(width: 12, height: 12)
                                    Text(preset.name)
                                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(palette.textPrimary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? palette.primarySoft : palette.surfaceElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? palette.primary : palette.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("theme_preset_\(preset.id)")
                        }
                    }
                }
            }

            Divider().overlay(palette.border)

            // 3. Six Major App Sections
            Text("各大板块独立取色（点击任一板块打开调色盘）")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.textMuted)

            VStack(spacing: 8) {
                ForEach(ThemeSectionKey.allCases) { section in
                    let activeArgb = currentPalette.sectionArgb(section)
                    let isCustomized = themeConfig.activeOverrides[section] != nil
                    Button {
                        editingSection = section
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color(argb: activeArgb))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(palette.borderStrong, lineWidth: 1.5))

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(section.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    if isCustomized {
                                        Text("自定义")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                Text(section.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textMuted)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Text(ClawColorMath.formatHex(activeArgb))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)

                            Image(systemName: "eyedropper.halffull")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.primary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                                .fill(palette.surfaceElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                                .strokeBorder(isCustomized ? palette.primaryBorder : palette.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("section_color_row_\(section.id)")
                }
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: ClawDimens.cardRadius, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClawDimens.cardRadius, style: .continuous)
                .strokeBorder(palette.primaryBorder, lineWidth: 1)
        )
        .accessibilityIdentifier("settings_theme_card")
        .sheet(item: $editingSection) { section in
            HsvSectionColorPickerSheet(
                section: section,
                initialArgb: currentPalette.sectionArgb(section),
                defaultArgb: basePalette.sectionArgb(section),
                baseConfig: themeConfig,
                onConfirmColor: { chosen in
                    onUpdateSectionColor(section, chosen)
                    editingSection = nil
                },
                onResetSection: {
                    onUpdateSectionColor(section, nil)
                    editingSection = nil
                },
                onDismiss: { editingSection = nil }
            )
            .environment(\.clawPalette, palette)
        }
    }

    @ViewBuilder
    private func modeToggleButton(
        title: String,
        sfSymbol: String,
        selected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: sfSymbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? palette.onPrimary : palette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                    .fill(selected ? palette.primary : palette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                    .strokeBorder(selected ? palette.primary : palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// Interactive 2D Saturation/Value Canvas + 360° Hue Rainbow Slider + Live Miniature App Preview.
public struct HsvSectionColorPickerSheet: View {
    @Environment(\.clawPalette) private var palette
    public let section: ThemeSectionKey
    public let initialArgb: UInt32
    public let defaultArgb: UInt32
    public let baseConfig: ClawThemeConfig
    public let onConfirmColor: (UInt32) -> Void
    public let onResetSection: () -> Void
    public let onDismiss: () -> Void

    @State private var hue: Double
    @State private var saturation: Double
    @State private var value: Double
    @State private var hexInput: String

    public init(
        section: ThemeSectionKey,
        initialArgb: UInt32,
        defaultArgb: UInt32,
        baseConfig: ClawThemeConfig,
        onConfirmColor: @escaping (UInt32) -> Void,
        onResetSection: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.section = section
        self.initialArgb = initialArgb
        self.defaultArgb = defaultArgb
        self.baseConfig = baseConfig
        self.onConfirmColor = onConfirmColor
        self.onResetSection = onResetSection
        self.onDismiss = onDismiss

        let hsv = ClawColorMath.argbToHSV(initialArgb)
        _hue = State(initialValue: hsv.hue)
        _saturation = State(initialValue: hsv.saturation)
        _value = State(initialValue: hsv.value)
        _hexInput = State(initialValue: ClawColorMath.formatHex(initialArgb))
    }

    private var pickedArgb: UInt32 {
        ClawColorMath.hsvToARGB(hue: hue, saturation: saturation, value: value)
    }

    private var livePreviewPalette: ClawPalette {
        let nextOverrides = baseConfig.activeOverrides.withColor(section, argb: pickedArgb)
        var previewCfg = baseConfig
        if baseConfig.isDarkMode {
            previewCfg.darkOverrides = nextOverrides
        } else {
            previewCfg.lightOverrides = nextOverrides
        }
        return ClawPalette.build(from: previewCfg)
    }

    private var quickSwatches: [UInt32] {
        switch section {
        case .canvas:
            return baseConfig.isDarkMode
                ? [0xFF0E1320, 0xFF141418, 0xFF0D1917, 0xFF16111F, 0xFF121024, 0xFF0B192C, 0xFF1C1917, 0xFF111827]
                : [0xFFF2F5FC, 0xFFFFFFFF, 0xFFFFF7F5, 0xFFF0FAF7, 0xFFF6F4FE, 0xFFFEFCE8, 0xFFF1F5F9, 0xFFFDF2F8]
        case .surface, .chromeBar:
            return baseConfig.isDarkMode
                ? [0xFF161E31, 0xFF1E1E24, 0xFF152623, 0xFF211A2E, 0xFF1C1936, 0xFF13233A, 0xFF262320, 0xFF1F2937]
                : [0xFFFFFFFF, 0xFFF8FAFC, 0xFFFFFCFB, 0xFFF5FBF9, 0xFFFAF8FF, 0xFFFFFBEB, 0xFFF1F5FD, 0xFFFFF1F2]
        case .primary, .accent, .userBubble:
            return [
                0xFF6384FF, 0xFF3B82F6, 0xFF06B6D4, 0xFF2DD4BF,
                0xFF10B981, 0xFF8B5CF6, 0xFFA855F7, 0xFFEC4899,
                0xFFF43F5E, 0xFFF97316, 0xFFF59E0B, 0xFF234177,
            ]
        }
    }

    private func applySwatch(_ argb: UInt32) {
        let hsv = ClawColorMath.argbToHSV(argb)
        hue = hsv.hue
        saturation = hsv.saturation
        value = hsv.value
        hexInput = ClawColorMath.formatHex(argb)
    }

    public var body: some View {
        let preview = livePreviewPalette
        let pureHueColor = Color(argb: ClawColorMath.hsvToARGB(hue: hue, saturation: 1.0, value: 1.0))

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自定义 · \(section.title)")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text(section.subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textMuted)
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }

                // Live Miniature App Preview
                VStack(spacing: 0) {
                    HStack {
                        Text("ClawBridge 实时预览")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(preview.textPrimary)
                        Spacer()
                        Text("主按钮")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(preview.onPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(preview.primary))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(preview.chromeBar)

                    Divider().overlay(preview.border)

                    VStack(spacing: 7) {
                        HStack {
                            Spacer()
                            Text("我的聊天气泡示例文字")
                                .font(.system(size: 11.5))
                                .foregroundStyle(preview.userBubbleText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(preview.userBubbleBg)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(preview.userBubbleBorder, lineWidth: 1)
                                )
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("卡片与 AI 回复面板 · 文字对比度自动保护")
                                .font(.system(size: 11.5))
                                .foregroundStyle(preview.textPrimary)

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(preview.quotaTrack)
                                    Capsule()
                                        .fill(preview.healthyQuotaGradient)
                                        .frame(width: geo.size.width * 0.76)
                                }
                            }
                            .frame(height: 6)
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(preview.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(preview.border, lineWidth: 1))
                    }
                    .padding(10)
                }
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(preview.canvas))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(preview.borderStrong, lineWidth: 1))

                // 2D Saturation-Value Canvas Pad (156pt)
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let h = max(geo.size.height, 1)
                    Canvas { context, size in
                        let rect = CGRect(origin: .zero, size: size)
                        context.fill(
                            Path(rect),
                            with: .linearGradient(
                                Gradient(colors: [.white, pureHueColor]),
                                startPoint: .zero,
                                endPoint: CGPoint(x: size.width, y: 0)
                            )
                        )
                        context.fill(
                            Path(rect),
                            with: .linearGradient(
                                Gradient(colors: [.clear, .black]),
                                startPoint: .zero,
                                endPoint: CGPoint(x: 0, y: size.height)
                            )
                        )
                        let cx = CGFloat(saturation) * size.width
                        let cy = CGFloat(1.0 - value) * size.height
                        let outer = Path(ellipseIn: CGRect(x: cx - 10, y: cy - 10, width: 20, height: 20))
                        let inner = Path(ellipseIn: CGRect(x: cx - 8.5, y: cy - 8.5, width: 17, height: 17))
                        context.stroke(outer, with: .color(.black.opacity(0.55)), lineWidth: 3)
                        context.stroke(inner, with: .color(.white), lineWidth: 2)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                saturation = min(max(Double(drag.location.x / w), 0.0), 1.0)
                                value = min(max(Double(1.0 - drag.location.y / h), 0.0), 1.0)
                                hexInput = ClawColorMath.formatHex(pickedArgb)
                            }
                    )
                }
                .frame(height: 156)
                .clipShape(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius, style: .continuous)
                        .strokeBorder(palette.borderStrong, lineWidth: 1)
                )
                .accessibilityIdentifier("hsv_sat_val_pad")

                // 360° Rainbow Hue Slider (26pt)
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let rainbow: [Color] = [
                        Color(argb: 0xFFFF0000),
                        Color(argb: 0xFFFFFF00),
                        Color(argb: 0xFF00FF00),
                        Color(argb: 0xFF00FFFF),
                        Color(argb: 0xFF0000FF),
                        Color(argb: 0xFFFF00FF),
                        Color(argb: 0xFFFF0000),
                    ]
                    Canvas { context, size in
                        let rect = CGRect(origin: .zero, size: size)
                        context.fill(
                            Path(rect),
                            with: .linearGradient(
                                Gradient(colors: rainbow),
                                startPoint: .zero,
                                endPoint: CGPoint(x: size.width, y: 0)
                            )
                        )
                        let hx = CGFloat(hue / 360.0) * size.width
                        let thumb = Path(ellipseIn: CGRect(x: hx - 10, y: size.height / 2 - 10, width: 20, height: 20))
                        context.stroke(thumb, with: .color(.white), lineWidth: 2.5)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                hue = min(max(Double(drag.location.x / w) * 360.0, 0.0), 360.0)
                                hexInput = ClawColorMath.formatHex(pickedArgb)
                            }
                    )
                }
                .frame(height: 26)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 1))
                .accessibilityIdentifier("hsv_hue_slider")

                // Quick Swatches Strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(quickSwatches.enumerated()), id: \.offset) { idx, sw in
                            let isCurrent = (sw & 0x00FF_FFFF) == (pickedArgb & 0x00FF_FFFF)
                            Button {
                                applySwatch(sw)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(argb: sw))
                                        .frame(width: 28, height: 28)
                                        .overlay(
                                            Circle().strokeBorder(
                                                isCurrent ? palette.primary : palette.borderStrong,
                                                lineWidth: isCurrent ? 2 : 1
                                            )
                                        )
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(ClawColorMath.luminance(sw) > 0.5 ? .black : .white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("picker_swatch_\(idx)")
                        }
                    }
                }

                // Hex Input + Reset Section Default
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(argb: pickedArgb))
                        .frame(width: 38, height: 38)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.borderStrong, lineWidth: 1)
                        )

                    TextField("#RRGGBB", text: Binding(
                        get: { hexInput },
                        set: { next in
                            let filtered = String(next.uppercased().prefix(7))
                            hexInput = filtered
                            if let parsed = ClawColorMath.parseHex(filtered) {
                                let hsv = ClawColorMath.argbToHSV(parsed)
                                hue = hsv.hue
                                saturation = hsv.saturation
                                value = hsv.value
                            }
                        }
                    ))
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    .accessibilityIdentifier("picker_hex_input")

                    Button(action: onResetSection) {
                        Text("默认色 (\(ClawColorMath.formatHex(defaultArgb)))")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("picker_reset_section_btn")
                }

                // Confirm / Cancel Buttons
                HStack(spacing: 8) {
                    Button(action: onDismiss) {
                        Text("取消")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        onConfirmColor(pickedArgb)
                    } label: {
                        Text("应用该颜色")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("picker_confirm_btn")
                }
            }
            .padding(16)
        }
        .background(palette.surface.ignoresSafeArea())
        .accessibilityIdentifier("hsv_color_picker_dialog")
    }
}
