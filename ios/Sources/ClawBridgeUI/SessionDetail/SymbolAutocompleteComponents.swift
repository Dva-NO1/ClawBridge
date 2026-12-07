import Foundation
import SwiftUI
import ClawBridgeCore

// MARK: - Symbol Trigger Styling & Display Helpers (1:1 Aligned with Android SymbolAutocompleteComponents.kt)

public extension SymbolTriggerKind {
    /// SF Symbol icon matching Android's Material icons (`Terminal` / `AutoAwesome` / `Description`).
    var sfSymbolName: String {
        switch self {
        case .command: return "terminal"
        case .skill: return "sparkles"
        case .file: return "doc.text"
        }
    }

    /// Contrast-safe accent color for candidate tokens and active query text against `palette.surfaceElevated`.
    func accentColor(in palette: ClawPalette) -> Color {
        switch self {
        case .command:
            return palette.accent
        case .skill:
            let surfaceIsLight = ClawColorMath.luminance(palette.surfaceElevatedArgb) > 0.48
            let tokenIsLight = ClawColorMath.luminance(palette.badgeCodexTextArgb) > 0.48
            if surfaceIsLight == tokenIsLight {
                return Color(argb: surfaceIsLight ? 0xFF4338CA : 0xFFC7D2FE)
            }
            return palette.badgeCodexText
        case .file:
            let surfaceIsLight = ClawColorMath.luminance(palette.surfaceElevatedArgb) > 0.48
            let tokenIsLight = ClawColorMath.luminance(palette.badgeDshTextArgb) > 0.48
            if surfaceIsLight == tokenIsLight {
                return Color(argb: surfaceIsLight ? 0xFF1D4ED8 : 0xFF93C5FD)
            }
            return palette.badgeDshText
        }
    }

    /// Pill fill color for the header trigger badge (`/ 命令`, `$ Skill`, `@ 文件`).
    func badgeBackground(in palette: ClawPalette) -> Color {
        switch self {
        case .command: return palette.accentSoft
        case .skill: return palette.badgeCodexBg
        case .file: return palette.badgeDshBg
        }
    }

    /// Pill border color for the header trigger badge.
    func badgeBorder(in palette: ClawPalette) -> Color {
        switch self {
        case .command: return palette.accentBorder
        case .skill: return palette.badgeCodexBorder
        case .file: return palette.badgeDshBorder
        }
    }

    /// Foreground text/icon color inside the header trigger badge pill.
    func badgeTextColor(in palette: ClawPalette) -> Color {
        switch self {
        case .command: return palette.accent
        case .skill: return palette.badgeCodexText
        case .file: return palette.badgeDshText
        }
    }
}

/// Pure formatting and provenance helpers for `SymbolAutocompletePopupView`.
public enum SymbolAutocompleteDisplayHelper {
    /// Exact empty-state label matching Android `SymbolAutocompleteComponents.kt` (`"无匹配"`).
    public static let emptyMatchText: String = "无匹配"

    /// Default vertical cap for the scrollable candidate list above the composer.
    public static let defaultMaxListHeight: CGFloat = 220

    /// Provenance hint mirroring Android `SymbolAutocompletePopupBar`:
    /// - `isDefaultFallback` -> `"默认兜底"`
    /// - `!desktopOnline` -> `"离线缓存"`
    /// - `fromCache` -> `"本地缓存"`
    /// - live online manifest -> `nil`
    public static func sourceStatusHint(
        fromCache: Bool,
        isDefaultFallback: Bool,
        desktopOnline: Bool
    ) -> String? {
        if isDefaultFallback { return "默认兜底" }
        if !desktopOnline { return "离线缓存" }
        if fromCache { return "本地缓存" }
        return nil
    }

    /// Compact Chinese match counter shown in the popup header (e.g. `"15 项"`).
    public static func matchCountLabel(_ count: Int) -> String {
        "\(max(0, count)) 项"
    }

    /// Returns a clean workspace-relative file path without any redundant leading `@`.
    public static func cleanFileDisplayPath(for candidate: SymbolCandidate) -> String {
        let rawDisplay = candidate.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawDisplay.isEmpty {
            return rawDisplay.hasPrefix("@") ? String(rawDisplay.dropFirst()) : rawDisplay
        }
        let rawToken = candidate.token.trimmingCharacters(in: .whitespacesAndNewlines)
        return rawToken.hasPrefix("@") ? String(rawToken.dropFirst()) : rawToken
    }

    /// Stable accessibility identifier matching Android `testTag("symbol_candidate_<insertToken>")`.
    public static func accessibilityTokenIdentifier(for candidate: SymbolCandidate) -> String {
        "symbol_candidate_\(candidate.insertText)"
    }
}

// MARK: - Floating Candidate Bar (`SymbolAutocompletePopupView`)

/// Floating symbol autocomplete candidate bar rendered directly above the chat composer
/// whenever an active `/`, `$`, or `@` token is detected before the cursor.
///
/// - Displays trigger badge (`/ 命令`, `$ Skill`, `@ 文件`), active query snippet,
///   cache/offline provenance hint, match count, refresh action, and dismiss (`×`) button.
/// - Renders a scrollable candidate list capped at `maxListHeight` (default 220pt) that hugs
///   short result sets tightly and never dismisses the software keyboard while scrolling.
/// - Always renders `"无匹配"` when `candidates` is empty so active triggers never silently vanish.
/// - Adapts automatically to dark, light, and 6-section custom `ClawPalette` overrides.
public struct SymbolAutocompletePopupView: View {
    @Environment(\.clawPalette) private var palette

    public let activeQuery: ActiveSymbolQuery
    public let candidates: [SymbolCandidate]
    public let fromCache: Bool
    public let isDefaultFallback: Bool
    public let desktopOnline: Bool
    public let isRefreshing: Bool
    public let maxListHeight: CGFloat
    public let onSelect: (SymbolCandidate) -> Void
    public let onRefresh: () -> Void
    public let onDismiss: () -> Void

    public init(
        activeQuery: ActiveSymbolQuery,
        candidates: [SymbolCandidate],
        fromCache: Bool = false,
        isDefaultFallback: Bool = false,
        desktopOnline: Bool = true,
        isRefreshing: Bool = false,
        maxListHeight: CGFloat = SymbolAutocompleteDisplayHelper.defaultMaxListHeight,
        onSelect: @escaping (SymbolCandidate) -> Void,
        onRefresh: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.activeQuery = activeQuery
        self.candidates = candidates
        self.fromCache = fromCache
        self.isDefaultFallback = isDefaultFallback
        self.desktopOnline = desktopOnline
        self.isRefreshing = isRefreshing
        self.maxListHeight = max(88, maxListHeight)
        self.onSelect = onSelect
        self.onRefresh = onRefresh
        self.onDismiss = onDismiss
    }

    public init(
        activeQuery: ActiveSymbolQuery,
        candidates: [SymbolCandidate],
        manifest: SymbolManifestState,
        desktopOnline: Bool = true,
        isRefreshing: Bool = false,
        maxListHeight: CGFloat = SymbolAutocompleteDisplayHelper.defaultMaxListHeight,
        onSelect: @escaping (SymbolCandidate) -> Void,
        onRefresh: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            activeQuery: activeQuery,
            candidates: candidates,
            fromCache: manifest.fromCache,
            isDefaultFallback: manifest.isDefaultFallback,
            desktopOnline: desktopOnline,
            isRefreshing: isRefreshing,
            maxListHeight: maxListHeight,
            onSelect: onSelect,
            onRefresh: onRefresh,
            onDismiss: onDismiss
        )
    }

    private var accentColor: Color {
        activeQuery.kind.accentColor(in: palette)
    }

    private var trimmedQuery: String {
        activeQuery.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sourceHint: String? {
        SymbolAutocompleteDisplayHelper.sourceStatusHint(
            fromCache: fromCache,
            isDefaultFallback: isDefaultFallback,
            desktopOnline: desktopOnline
        )
    }

    public var body: some View {
        let popupShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(palette.border)
                .frame(height: 1)

            if candidates.isEmpty {
                emptyStateView
            } else {
                candidateListBody
            }
        }
        .background(popupShape.fill(palette.surfaceElevated))
        .clipShape(popupShape)
        .overlay(
            popupShape.strokeBorder(palette.accentBorder, lineWidth: 1)
        )
        .shadow(
            color: palette.isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.10),
            radius: 8,
            x: 0,
            y: -2
        )
        .accessibilityIdentifier("symbol_autocomplete_popup")
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                triggerBadgePill

                if !trimmedQuery.isEmpty {
                    Text("· \"\(trimmedQuery)\"")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let hint = sourceHint {
                    Text("(\(hint))")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 3) {
                Text(SymbolAutocompleteDisplayHelper.matchCountLabel(candidates.count))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .accessibilityIdentifier("symbol_autocomplete_count")

                Button(action: onRefresh) {
                    Group {
                        if isRefreshing {
                            ProgressView()
                                .scaleEffect(0.65)
                                .tint(palette.textSecondary)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(
                                    desktopOnline
                                        ? palette.textSecondary
                                        : palette.textMuted.opacity(0.50)
                                )
                        }
                    }
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!desktopOnline || isRefreshing)
                .accessibilityLabel("刷新符号清单")
                .accessibilityIdentifier("symbol_autocomplete_refresh")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭候选栏")
                .accessibilityIdentifier("symbol_autocomplete_close")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(palette.surface)
    }

    private var triggerBadgePill: some View {
        let badgeShape = RoundedRectangle(cornerRadius: ClawDimens.badgeRadius, style: .continuous)
        let fg = activeQuery.kind.badgeTextColor(in: palette)

        return HStack(spacing: 4) {
            Image(systemName: activeQuery.kind.sfSymbolName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(fg)
            Text(activeQuery.kind.badgeLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(badgeShape.fill(activeQuery.kind.badgeBackground(in: palette)))
        .overlay(badgeShape.strokeBorder(activeQuery.kind.badgeBorder(in: palette), lineWidth: 0.75))
        .accessibilityIdentifier("symbol_autocomplete_trigger_badge")
    }

    // MARK: - Empty State ("无匹配")

    private var emptyStateView: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textMuted)
            Text(SymbolAutocompleteDisplayHelper.emptyMatchText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textMuted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("symbol_autocomplete_empty")
    }

    // MARK: - Scrollable Candidate List

    @ViewBuilder
    private var candidateListBody: some View {
        if candidates.count <= 6 {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 0) {
                    candidateRows
                }
                .padding(.vertical, 2)

                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 0) {
                        candidateRows
                    }
                    .padding(.vertical, 2)
                }
                .scrollDismissesKeyboard(.never)
                .frame(maxHeight: maxListHeight)
            }
            .frame(maxHeight: maxListHeight)
            .accessibilityIdentifier("symbol_autocomplete_list")
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    candidateRows
                }
                .padding(.vertical, 2)
            }
            .scrollDismissesKeyboard(.never)
            .frame(idealHeight: maxListHeight, maxHeight: maxListHeight)
            .accessibilityIdentifier("symbol_autocomplete_list")
        }
    }

    @ViewBuilder
    private var candidateRows: some View {
        ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
            SymbolCandidateRowView(
                candidate: candidate,
                accentColor: accentColor,
                onSelect: { onSelect(candidate) }
            )

            if index < candidates.count - 1 {
                Rectangle()
                    .fill(palette.border.opacity(0.45))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
            }
        }
    }
}

// MARK: - Candidate Row (`SymbolCandidateRowView`)

/// Individual symbol candidate row rendered inside `SymbolAutocompletePopupView`.
/// - `.file`: displays accented monospace `@` + clean relative path with middle truncation.
/// - `.command` / `.skill`: displays accented monospace token (`/swarm`, `$ui-ux-pro-max`) + 1-line description.
public struct SymbolCandidateRowView: View {
    @Environment(\.clawPalette) private var palette

    public let candidate: SymbolCandidate
    public let accentColor: Color
    public let onSelect: () -> Void

    public init(
        candidate: SymbolCandidate,
        accentColor: Color,
        onSelect: @escaping () -> Void
    ) {
        self.candidate = candidate
        self.accentColor = accentColor
        self.onSelect = onSelect
    }

    public var body: some View {
        Button(action: onSelect) {
            rowContent
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(SymbolCandidateRowButtonStyle(pressedBackground: palette.primarySoft.opacity(0.55)))
        .accessibilityIdentifier(SymbolAutocompleteDisplayHelper.accessibilityTokenIdentifier(for: candidate))
    }

    @ViewBuilder
    private var rowContent: some View {
        if candidate.kind == .file {
            let relPath = SymbolAutocompleteDisplayHelper.cleanFileDisplayPath(for: candidate)
            let desc = candidate.description.trimmingCharacters(in: .whitespacesAndNewlines)

            HStack(spacing: 8) {
                HStack(spacing: 1.5) {
                    Text("@")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(accentColor)
                    Text(relPath)
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)

                if !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    Spacer(minLength: 0)
                }
            }
        } else {
            let primaryToken = candidate.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? candidate.token
                : candidate.displayName
            let desc = candidate.description.trimmingCharacters(in: .whitespacesAndNewlines)

            HStack(spacing: 10) {
                Text(primaryToken)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

private struct SymbolCandidateRowButtonStyle: ButtonStyle {
    let pressedBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? pressedBackground : Color.clear)
            )
            .padding(.horizontal, 2)
    }
}
