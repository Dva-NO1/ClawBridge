import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

/// Prominent Top Dual-Mode Segmented Switch (`minHeight >= 58pt` >= `56pt`, Alignment Spec §5.1).
/// Zero Emojis — 100% Apple SF Symbols (`wifi`, `globe`, `cable.connector`, `antenna.radiowaves.left.and.right`, `sparkles`).
public struct DualModeTopSwitchBar: View {
    @Environment(\.clawPalette) private var palette
    public let connState: ConnectionUiState
    public let onSwitchMode: (ConnectionMode) -> Void
    public let onToggleAutoNetworkSwitch: () -> Void

    public init(
        connState: ConnectionUiState,
        onSwitchMode: @escaping (ConnectionMode) -> Void,
        onToggleAutoNetworkSwitch: @escaping () -> Void
    ) {
        self.connState = connState
        self.onSwitchMode = onSwitchMode
        self.onToggleAutoNetworkSwitch = onToggleAutoNetworkSwitch
    }

    private var isLan: Bool {
        connState.connectionMode == .lan
    }

    private var activeBadgeStatus: (text: String, dotColor: Color) {
        let rttSuffix = connState.latencyMs.map { " · \($0)ms" } ?? ""
        switch connState.socketStatus {
        case .connected where connState.paired && connState.desktopOnline:
            return ("已连接\(rttSuffix)", palette.success)
        case .connected where connState.paired && !connState.desktopOnline:
            return ("桌面离线", palette.warning)
        case .connected:
            return ("待配对", palette.info)
        case .connecting:
            return ("连接中...", palette.warning)
        case .disconnected, .error:
            return ("未连接", palette.error)
        }
    }

    private var networkBearerSymbol: String {
        switch connState.physicalNetworkKind {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .none: return "wifi.slash"
        case .other: return "globe"
        }
    }

    private var networkShortName: String {
        switch connState.physicalNetworkKind {
        case .wifi: return "Wi-Fi"
        case .ethernet: return "有线网"
        case .cellular: return "5G/4G"
        case .none: return "无网络"
        case .other:
            return connState.networkTypeLabel.isEmpty ? "在线" : connState.networkTypeLabel
        }
    }

    private var roamingSummary: String {
        if let hint = connState.modeSwitchingHint, !hint.isEmpty {
            return hint
        }
        if connState.autoNetworkSwitch && connState.autoSwitchPausedOnCurrentNet {
            return "当前 \(networkShortName) · 已临时手动固定（换网自动恢复）"
        }
        if connState.autoNetworkSwitch && connState.physicalNetworkKind.isLocalLanCapable {
            return "当前 \(networkShortName) · 自动优先内网直连"
        }
        if connState.autoNetworkSwitch && connState.physicalNetworkKind == .cellular {
            return "当前 \(networkShortName) · 自动走外网中继"
        }
        if connState.autoNetworkSwitch {
            return "当前 \(networkShortName) · 智能随网切换已开启"
        }
        return "当前 \(networkShortName) · 智能随网已关闭（手动模式）"
    }

    private var autoPillText: String {
        if connState.autoNetworkSwitch && connState.autoSwitchPausedOnCurrentNet {
            return "恢复自动"
        }
        return connState.autoNetworkSwitch ? "智能随网: 开" : "智能随网: 关"
    }

    public var body: some View {
        let status = activeBadgeStatus
        let autoActive = connState.autoNetworkSwitch && !connState.autoSwitchPausedOnCurrentNet
        let hasHint = !(connState.modeSwitchingHint ?? "").isEmpty

        VStack(spacing: 0) {
            // Segmented Switch >= 58pt height
            HStack(spacing: 6) {
                modeSegmentButton(
                    title: "内网直连",
                    subtitle: isLan ? status.text : "Wi-Fi 自动优先",
                    sfSymbol: "wifi",
                    selected: isLan,
                    dotColor: isLan ? status.dotColor : palette.textMuted.opacity(0.55),
                    activeTint: palette.accent,
                    identifier: "mode_switch_lan"
                ) {
                    if !isLan { onSwitchMode(.lan) }
                }

                modeSegmentButton(
                    title: "外网中继",
                    subtitle: !isLan ? status.text : "5G/4G 自动切换",
                    sfSymbol: "globe",
                    selected: !isLan,
                    dotColor: !isLan ? status.dotColor : palette.textMuted.opacity(0.55),
                    activeTint: palette.primary,
                    identifier: "mode_switch_wan"
                ) {
                    if isLan { onSwitchMode(.wan) }
                }
            }
            .padding(4)
            .frame(minHeight: 58)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.canvas)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.borderStrong, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 5)

            // Compact Smart Network Auto-Roaming Strip
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: networkBearerSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hasHint ? palette.accent : palette.textSecondary)
                    Text(roamingSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(hasHint ? palette.accent : palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: onToggleAutoNetworkSwitch) {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text(autoPillText)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(
                        autoActive ? palette.accent : (connState.autoSwitchPausedOnCurrentNet ? palette.warning : palette.textMuted)
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule().fill(
                            autoActive ? palette.accentSoft : (connState.autoSwitchPausedOnCurrentNet ? palette.warningBg : palette.surfaceElevated)
                        )
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            autoActive ? palette.accentBorder : (connState.autoSwitchPausedOnCurrentNet ? palette.warningBorder : palette.border),
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn_toggle_auto_network")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            Divider().overlay(palette.border)
        }
        .background(palette.chromeBar)
        .accessibilityIdentifier("dual_mode_top_bar")
    }

    @ViewBuilder
    private func modeSegmentButton(
        title: String,
        subtitle: String,
        sfSymbol: String,
        selected: Bool,
        dotColor: Color,
        activeTint: Color,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        let bg = selected ? activeTint.opacity(palette.isDark ? 0.22 : 0.16) : Color.clear
        let isMonospaceRtt = subtitle.hasSuffix("ms")

        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: sfSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selected ? activeTint : palette.textMuted)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 14, weight: selected ? .bold : .semibold))
                            .foregroundStyle(selected ? palette.textPrimary : palette.textSecondary)
                            .lineLimit(1)
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                    }
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .medium, design: isMonospaceRtt ? .monospaced : .default))
                        .foregroundStyle(selected ? palette.textPrimary.opacity(0.88) : palette.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bg))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? activeTint : Color.clear, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
