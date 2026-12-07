import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

/// Mode Mismatch & LAN Discovery Failure Card (1:1 with Android `LanMismatchAndDiscoveryCard`, P4.2 & P4.5).
public struct LanMismatchAndDiscoveryCard: View {
    @Environment(\.clawPalette) private var palette
    public let connState: ConnectionUiState
    public let onRetryDiscover: () -> Void
    public let onManualConnect: (String) -> Void
    public let onSwitchToWan: () -> Void

    @State private var manualIpInput: String = ""

    public init(
        connState: ConnectionUiState,
        onRetryDiscover: @escaping () -> Void,
        onManualConnect: @escaping (String) -> Void,
        onSwitchToWan: @escaping () -> Void
    ) {
        self.connState = connState
        self.onRetryDiscover = onRetryDiscover
        self.onManualConnect = onManualConnect
        self.onSwitchToWan = onSwitchToWan
        let seed = connState.lanManualHost.isEmpty ? connState.lanKnownIp : connState.lanManualHost
        _manualIpInput = State(initialValue: seed)
    }

    private var ipSeed: String {
        connState.lanManualHost.isEmpty ? connState.lanKnownIp : connState.lanManualHost
    }

    public var body: some View {
        let trimmedIp = manualIpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let canConnect = !trimmedIp.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.warning)
                Text("电脑端未开启内网模式，请在电脑端切换")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
            }

            Text("未发现电脑，请确认同一 Wi-Fi（或已授权本地网络）或直接手动输入电脑局域网 IP。")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            if let err = connState.lastError, !err.isEmpty, !err.hasPrefix("未发现电脑") {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.error)
            }

            // Explicit one-tap switch back to WAN Relay (never silent auto-fallback on manual mode!)
            Button(action: onSwitchToWan) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 13, weight: .bold))
                    Text("一键切回外网")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(palette.onPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_switch_back_wan")

            Divider().overlay(palette.border)

            Text("手动输入电脑局域网 IP 直连（发现被路由器隔离或拒绝本地网络权限时使用）")
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted)

            HStack(spacing: 8) {
                TextField("例如 192.168.1.50", text: $manualIpInput)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .autocorrectionDisabled(true)
                    .clawHostInputModifiers()
                    .submitLabel(.go)
                    .onSubmit {
                        guard canConnect else { return }
                        onManualConnect(trimmedIp)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    .accessibilityIdentifier("lan_manual_ip_input")

                Button {
                    guard canConnect else { return }
                    onManualConnect(trimmedIp)
                } label: {
                    Text("直连")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(canConnect ? palette.accent : palette.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                .fill(canConnect ? palette.accentSoft : palette.surfaceElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                .strokeBorder(canConnect ? palette.accentBorder : palette.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canConnect)
                .accessibilityIdentifier("btn_lan_manual_connect")
            }

            Button(action: onRetryDiscover) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                    Text("重新广播扫描电脑")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_lan_retry_scan")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.errorBorder, lineWidth: 1))
        .accessibilityIdentifier("lan_mismatch_card")
        .onChange(of: ipSeed) { newSeed in
            if manualIpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !newSeed.isEmpty {
                manualIpInput = newSeed
            }
        }
    }
}

/// Unpaired LAN 6-Digit Pairing Guide Card (stores `lanToken` independently in Keychain).
public struct LanPairingGuideCard: View {
    @Environment(\.clawPalette) private var palette
    public let connState: ConnectionUiState
    public let onSubmitLanPairCode: (String) -> Void
    public let onManualConnect: (String) -> Void

    @State private var codeInput: String = ""
    @State private var showManualIp: Bool = false
    @State private var manualIpInput: String = ""

    public init(
        connState: ConnectionUiState,
        onSubmitLanPairCode: @escaping (String) -> Void,
        onManualConnect: @escaping (String) -> Void
    ) {
        self.connState = connState
        self.onSubmitLanPairCode = onSubmitLanPairCode
        self.onManualConnect = onManualConnect
        let seed = connState.lanManualHost.isEmpty ? connState.lanKnownIp : connState.lanManualHost
        _manualIpInput = State(initialValue: seed)
    }

    private var ipSeed: String {
        connState.lanManualHost.isEmpty ? connState.lanKnownIp : connState.lanManualHost
    }

    public var body: some View {
        let canSubmitCode = codeInput.count == 6 && !connState.pairingBusy
        let trimmedIp = manualIpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let canLocateIp = !trimmedIp.isEmpty

        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("内网直连配对引导")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }

            if connState.socketStatus == .connecting && connState.lanConnectedHost.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(palette.accent)
                    Text(connState.modeSwitchingHint ?? "正在局域网自动发现电脑...")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
            } else if !connState.lanConnectedHost.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.router")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text(
                        connState.lanDiscoveredDeviceName.isEmpty
                            ? "已发现电脑：\(connState.lanConnectedHost)"
                            : "已发现电脑：\(connState.lanDiscoveredDeviceName) · \(connState.lanConnectedHost)"
                    )
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.accentSoft))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
            }

            Text("请输入电脑桌面端「内网直连」面板显示的 6 位内网配对码（配对凭证加密存入 iOS Keychain，与外网配对完全独立）：")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            TextField("例如 805377", text: Binding(
                get: { codeInput },
                set: { next in codeInput = String(next.filter(\.isNumber).prefix(6)) }
            ))
            .font(.system(size: 15, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.textPrimary)
            .autocorrectionDisabled(true)
            .clawPairCodeInputModifiers()
            .submitLabel(.done)
            .onSubmit {
                guard canSubmitCode else { return }
                onSubmitLanPairCode(codeInput)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.borderStrong, lineWidth: 1))
            .accessibilityIdentifier("lan_pair_code_input")

            if let pairErr = connState.pairingError, !pairErr.isEmpty {
                Text(pairErr)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.error)
                    .accessibilityIdentifier("lan_pair_error_text")
            }

            Button {
                onSubmitLanPairCode(codeInput)
            } label: {
                HStack(spacing: 8) {
                    if connState.pairingBusy {
                        ProgressView().tint(palette.onAccent)
                        Text("正在完成内网配对...")
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Text("完成内网配对")
                            .font(.system(size: 13, weight: .bold))
                    }
                }
                .foregroundStyle(canSubmitCode ? palette.onAccent : palette.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                        .fill(canSubmitCode ? palette.accent : palette.surfaceElevated)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitCode)
            .accessibilityIdentifier("btn_lan_pair_submit")

            HStack {
                Spacer()
                Button {
                    showManualIp.toggle()
                } label: {
                    Text(showManualIp ? "收起手动 IP 输入" : "手动指定电脑局域网 IP")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.accent)
                }
                .buttonStyle(.plain)
            }

            if showManualIp {
                HStack(spacing: 8) {
                    TextField("例如 192.168.1.50:18791", text: $manualIpInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .autocorrectionDisabled(true)
                        .clawHostInputModifiers()
                        .submitLabel(.go)
                        .onSubmit {
                            guard canLocateIp else { return }
                            onManualConnect(trimmedIp)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))

                    Button {
                        guard canLocateIp else { return }
                        onManualConnect(trimmedIp)
                    } label: {
                        Text("定位电脑")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(canLocateIp ? palette.textPrimary : palette.textMuted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(
                                RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                                    .strokeBorder(canLocateIp ? palette.borderStrong : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canLocateIp)
                }
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
        .accessibilityIdentifier("lan_pairing_guide_card")
        .onChange(of: ipSeed) { newSeed in
            if manualIpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !newSeed.isEmpty {
                manualIpInput = newSeed
            }
        }
    }
}

/// Unpaired WAN 6-Digit Pairing Card (`pair.request` over WSS Relay).
public struct WanPairingGuideCard: View {
    @Environment(\.clawPalette) private var palette
    public let connState: ConnectionUiState
    public let onSubmitPairCode: (String) -> Void

    @State private var pairCodeInput: String = ""

    public init(connState: ConnectionUiState, onSubmitPairCode: @escaping (String) -> Void) {
        self.connState = connState
        self.onSubmitPairCode = onSubmitPairCode
    }

    public var body: some View {
        let canSubmit = pairCodeInput.count == 6 && !connState.pairingBusy

        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("配对绑定桌面桥")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }

            Text("请输入桌面端 ClawBridge 生成的 6 位一次性配对码（10 分钟内有效）：")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            TextField("例如 479494", text: Binding(
                get: { pairCodeInput },
                set: { next in pairCodeInput = String(next.filter(\.isNumber).prefix(6)) }
            ))
            .font(.system(size: 15, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.textPrimary)
            .autocorrectionDisabled(true)
            .clawPairCodeInputModifiers()
            .submitLabel(.done)
            .onSubmit {
                guard canSubmit else { return }
                onSubmitPairCode(pairCodeInput)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.borderStrong, lineWidth: 1))
            .accessibilityIdentifier("wan_pair_code_input")

            if let err = connState.pairingError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.error)
                    .accessibilityIdentifier("wan_pair_error_text")
            }

            Button {
                onSubmitPairCode(pairCodeInput)
            } label: {
                HStack(spacing: 8) {
                    if connState.pairingBusy {
                        ProgressView().tint(palette.onPrimary)
                        Text("正在验证配对...")
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Text("立即配对")
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
                .foregroundStyle(canSubmit ? palette.onPrimary : palette.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                        .fill(canSubmit ? palette.primary : palette.surfaceElevated)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .accessibilityIdentifier("btn_wan_pair_submit")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.borderStrong, lineWidth: 1))
        .accessibilityIdentifier("wan_pairing_guide_card")
    }
}

/// Primary Connection Hero Card (Latency RTT ms, Full Endpoint URL, Network Status & Quick Actions).
public struct ConnectionHeroCard: View {
    @Environment(\.clawPalette) private var palette
    public let state: ConnectionUiState
    public let planName: String
    public let onPingOrReconnect: () -> Void
    public let onOpenSettings: () -> Void

    public init(
        state: ConnectionUiState,
        planName: String,
        onPingOrReconnect: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.state = state
        self.planName = planName
        self.onPingOrReconnect = onPingOrReconnect
        self.onOpenSettings = onOpenSettings
    }

    private var isLan: Bool { state.connectionMode == .lan }

    private var presentation: (headline: String, subtitle: String, badgeColor: Color) {
        if isLan {
            switch state.socketStatus {
            case .connected where state.paired && state.desktopOnline:
                let pc = state.lanPairedDeviceName.isEmpty ? state.lanConnectedHost : state.lanPairedDeviceName
                return ("内网已直连 · 桌面在线", "电脑：\(pc) · 套餐：\(planName)", palette.success)
            case .connected where state.paired && !state.desktopOnline:
                let pc = state.lanPairedDeviceName.isEmpty ? state.lanConnectedHost : state.lanPairedDeviceName
                return ("内网已连接 · 桌面同步中", "电脑：\(pc) · 等待桌面状态就绪", palette.warning)
            case .connected:
                let pc = state.lanDiscoveredDeviceName.isEmpty ? state.lanConnectedHost : state.lanDiscoveredDeviceName
                return ("已发现电脑 · 待内网配对", "电脑：\(pc) · 请在下方输入 6 位内网配对码", palette.info)
            case .connecting:
                return ("正在扫描局域网电脑...", state.modeSwitchingHint ?? "正在广播发现并直连电脑 (UDP 18792)", palette.warning)
            case .disconnected, .error:
                return ("内网直连未连接", state.lastError ?? "电脑端未开启内网模式或不在同一 Wi-Fi", palette.error)
            }
        } else {
            switch state.socketStatus {
            case .connected where state.paired && state.desktopOnline:
                return ("已直连 · 桌面在线", "套餐：\(planName) · 实时监控就绪", palette.success)
            case .connected where state.paired && !state.desktopOnline:
                return ("桌面离线", "已连接中继服务器，等待电脑桌面桥上线", palette.warning)
            case .connected:
                return ("中继已连通 · 待配对", "请在下方输入桌面端 6 位配对码", palette.info)
            case .connecting:
                return ("正在连接中继...", "正在建立安全 WSS 通道", palette.warning)
            case .disconnected, .error:
                return ("中继未连接", state.lastError ?? "断线指数退避重连中...", palette.error)
            }
        }
    }

    private var endpointDisplayText: String {
        if isLan {
            let fallback = state.socketStatus == .connecting ? "自动发现中..." : "未发现局域网主机"
            let raw: String
            if !state.lanConnectedHost.isEmpty {
                raw = state.lanConnectedHost
            } else if !state.lanKnownIp.isEmpty {
                raw = "\(state.lanKnownIp):18791"
            } else {
                raw = fallback
            }
            if raw.hasPrefix("ws://") || raw == fallback { return raw }
            return "ws://\(raw)"
        }
        return state.relayUrl
    }

    public var body: some View {
        let info = presentation
        let isHealthy = state.socketStatus == .connected && state.paired && state.desktopOnline

        VStack(spacing: 0) {
            Rectangle()
                .fill(
                    isHealthy
                        ? AnyShapeStyle(palette.primaryGradient)
                        : AnyShapeStyle(LinearGradient(colors: [info.badgeColor, info.badgeColor.opacity(0.5)], startPoint: .leading, endPoint: .trailing))
                )
                .frame(height: 3)

            VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(info.badgeColor)
                        .frame(width: 10, height: 10)
                    Text(info.headline)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)

                    Spacer()

                    if let rtt = state.latencyMs, state.socketStatus == .connected {
                        Text("\(rtt) ms")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                }

                Text(info.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textSecondary)

                Divider().overlay(palette.border)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isLan ? "电脑局域网直连地址" : "中继服务器地址")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                        Text(endpointDisplayText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Text("网络状态")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                        Text(state.networkTypeLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                    }
                }

                HStack(spacing: 8) {
                    Button(action: onOpenSettings) {
                        Text(isLan ? "连接设置" : "中继设置")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button(action: onPingOrReconnect) {
                        Text(
                            (state.socketStatus == .connected && state.paired)
                                ? "刷新状态"
                                : (isLan ? "重新扫描" : "立即重连")
                        )
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primarySoft))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.primaryBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(ClawDimens.cardPadding)
        }
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .clipShape(RoundedRectangle(cornerRadius: ClawDimens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClawDimens.cardRadius, style: .continuous)
                .strokeBorder(isHealthy ? palette.primaryBorder : palette.border, lineWidth: 1)
        )
        .accessibilityIdentifier("connection_hero_card")
    }
}

/// Shared Pending Approval Card (used on Home Dashboard & Session Detail).
public struct PendingApprovalCard: View {
    @Environment(\.clawPalette) private var palette
    public let item: UIPendingApprovalItem
    public let desktopOnline: Bool
    public let canUseBiometricShortcut: Bool
    public let onApproveClick: () -> Void
    public let onRejectClick: () -> Void

    public init(
        item: UIPendingApprovalItem,
        desktopOnline: Bool,
        canUseBiometricShortcut: Bool = false,
        onApproveClick: @escaping () -> Void,
        onRejectClick: @escaping () -> Void
    ) {
        self.item = item
        self.desktopOnline = desktopOnline
        self.canUseBiometricShortcut = canUseBiometricShortcut
        self.onApproveClick = onApproveClick
        self.onRejectClick = onRejectClick
    }

    private var isHighRisk: Bool { item.riskLevel == .high }

    public var body: some View {
        let borderColor = isHighRisk ? palette.errorBorder : palette.warningBorder
        let badgeBg = isHighRisk ? palette.errorBg : palette.warningBg
        let badgeFg = isHighRisk ? palette.error : palette.warning

        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                ClawSourceBadge(source: item.source)
                Text(item.project)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(isHighRisk ? "高风险 · 需 PIN" : "低风险操作")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(badgeFg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(badgeBg))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(borderColor, lineWidth: 1))
            }

            if !item.title.isEmpty {
                Text(item.title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textSecondary)
            }

            if !item.commandPreview.isEmpty {
                Text(item.commandPreview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceCode))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }

            HStack(spacing: 8) {
                Spacer()
                Button(action: onRejectClick) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                        Text("拒绝")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(desktopOnline ? palette.textPrimary : palette.textMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!desktopOnline)

                Button(action: onApproveClick) {
                    HStack(spacing: 5) {
                        Image(systemName: isHighRisk ? (canUseBiometricShortcut ? "faceid" : "lock.shield.fill") : "checkmark")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(isHighRisk ? (canUseBiometricShortcut ? "验证并批准" : "输 PIN 批准") : "批准执行")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(desktopOnline ? palette.onPrimary : palette.textMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: ClawDimens.nestedRadius)
                            .fill(desktopOnline ? (isHighRisk ? palette.error : palette.accent) : palette.surfaceElevated)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!desktopOnline)
                .accessibilityIdentifier("btn_approve_\(item.approvalId)")
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(borderColor, lineWidth: 1))
    }
}

private extension View {
    @ViewBuilder
    func clawHostInputModifiers() -> some View {
        #if os(iOS)
        self
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func clawPairCodeInputModifiers() -> some View {
        #if os(iOS)
        self
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
        #else
        self
        #endif
    }
}
