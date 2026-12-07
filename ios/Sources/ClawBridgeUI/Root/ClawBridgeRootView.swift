import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

/// Root Navigation Shell (`ClawBridgeRootView`), 1:1 aligned with Android `ClawBridgeMainApp` & `ClawBridgeRootShell`:
/// - Top ChromeBar (Title + StatusDot + Tier Badge + 1-Tap Night/Day Toggle + Refresh)
/// - `>= 56pt` `DualModeTopSwitchBar` on Home & Sessions tabs
/// - Explicit `protocolError` red alert banner (never silently drops `v != 1` or `binary_not_supported`)
/// - 3-Tab Bottom Bar (`首页`, `会话 (N)`, `设置`)
/// - Full-screen `SessionDetailView` presentation + Global `ApprovalGateSheet` (PIN baseline + Face ID)
public struct ClawBridgeRootView: View {
    @ObservedObject public var viewModel: ClawBridgeUIViewModel

    public init(viewModel: ClawBridgeUIViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ClawBridgeThemeContainer(config: viewModel.appSettings.themeConfig) {
            ClawBridgeRootInnerView(viewModel: viewModel)
        }
    }
}

private struct ClawBridgeRootInnerView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject var viewModel: ClawBridgeUIViewModel

    private var statusDotColor: Color {
        let s = viewModel.connState
        switch s.socketStatus {
        case .connected where s.paired && s.desktopOnline:
            return palette.success
        case .connected where s.paired && !s.desktopOnline:
            return palette.warning
        case .connected:
            return palette.info
        case .connecting:
            return palette.warning
        case .disconnected, .error:
            return palette.error
        }
    }

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()

            if let detail = viewModel.activeDetail {
                SessionDetailView(viewModel: viewModel, detail: detail)
                    .id("\(detail.session.source):\(detail.session.id)")
                    .transition(.move(edge: .trailing))
            } else {
                VStack(spacing: 0) {
                    // Top Chrome Bar
                    topChromeBar

                    Divider().overlay(palette.border)

                    // Prominent Dual-Mode Top Switch Bar on Tab 0 (Home) & Tab 1 (Sessions)
                    if viewModel.selectedTab == 0 || viewModel.selectedTab == 1 {
                        DualModeTopSwitchBar(
                            connState: viewModel.connState,
                            onSwitchMode: { mode in viewModel.onSwitchModeHandler(mode) },
                            onToggleAutoNetworkSwitch: { viewModel.onToggleAutoNetworkHandler() }
                        )
                    }

                    // Explicit Protocol Version / Binary Frame Error Banner
                    if let protoErr = viewModel.connState.protocolError, !protoErr.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.error)
                            Text(protoErr)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.error)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.errorBg)
                        Divider().overlay(palette.errorBorder)
                    }

                    // Main Tab Content
                    Group {
                        switch viewModel.selectedTab {
                        case 0:
                            HomeDashboardView(viewModel: viewModel)
                        case 1:
                            SessionsCenterView(viewModel: viewModel)
                        default:
                            SettingsAndThemeView(viewModel: viewModel)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Custom Aurora Chrome Bottom Tab Bar (Zero Emojis, SF Symbols)
                    bottomTabBar
                }
            }
        }
        .sheet(item: $viewModel.activeSecurityGate) { gateState in
            ApprovalGateSheet(
                gateState: gateState,
                onTriggerBiometric: { await viewModel.onTriggerBiometricInGateHandler() },
                onSubmitPin: { pin in viewModel.onSubmitPinInGateHandler(pin) },
                onConfirmSecondaryReject: { viewModel.onConfirmSecondaryRejectHandler() },
                onDismiss: { viewModel.onDismissSecurityGateHandler() }
            )
            .environment(\.clawPalette, palette)
        }
    }

    private var topChromeBar: some View {
        HStack(spacing: 8) {
            Text("ClawBridge")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            Circle()
                .fill(statusDotColor)
                .frame(width: 8, height: 8)

            if !viewModel.quotaState.tierCode.isEmpty {
                Text(viewModel.quotaState.tierCode)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: ClawDimens.badgeRadius, style: .continuous)
                            .fill(palette.primarySoft)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClawDimens.badgeRadius, style: .continuous)
                            .strokeBorder(palette.primaryBorder, lineWidth: 1)
                    )
            }

            Spacer()

            Button {
                viewModel.onToggleDarkModeHandler()
            } label: {
                Image(systemName: viewModel.appSettings.themeConfig.isDarkMode ? "sun.max.fill" : "moon.stars.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(viewModel.appSettings.themeConfig.isDarkMode ? palette.warning : palette.primary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_quick_theme_toggle")

            Button {
                viewModel.onTopRefreshHandler()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_top_refresh")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.chromeBar)
    }

    private var bottomTabBar: some View {
        VStack(spacing: 0) {
            Divider().overlay(palette.border)
            HStack(spacing: 0) {
                tabBarItem(
                    index: 0,
                    title: "首页",
                    sfSymbol: "square.grid.2x2.fill",
                    badgeCount: viewModel.pendingApprovals.count,
                    identifier: "tab_home"
                )
                tabBarItem(
                    index: 1,
                    title: "会话 (\(viewModel.sessions.count))",
                    sfSymbol: "bubble.left.and.bubble.right.fill",
                    badgeCount: 0,
                    identifier: "tab_sessions"
                )
                tabBarItem(
                    index: 2,
                    title: "设置",
                    sfSymbol: "gearshape.fill",
                    badgeCount: 0,
                    identifier: "tab_settings"
                )
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .background(palette.chromeBar)
        }
    }

    @ViewBuilder
    private func tabBarItem(
        index: Int,
        title: String,
        sfSymbol: String,
        badgeCount: Int,
        identifier: String
    ) -> some View {
        let selected = viewModel.selectedTab == index
        Button {
            viewModel.selectedTab = index
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: sfSymbol)
                        .font(.system(size: 17, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? palette.accent : palette.textMuted)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(selected ? palette.primarySoft : Color.clear)
                        )

                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.error))
                            .offset(x: 4, y: -3)
                    }
                }
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? palette.textPrimary : palette.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
