import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

/// Tab 3 — Settings, Security, Theme & iOS Platform Center (`SettingsAndThemeView`).
/// 1:1 aligned with Android `SettingsScreenContent` + Alignment Spec v1.1 §5.1 #5 & §5.2 P1–P7:
/// - `ThemeCustomizationCard` (Night/Day + 10 Presets + 6-Section 2D HSV Color Picker)
/// - `WorkspaceRootConfigCard` (Default Desktop directory + 1-tap restore)
/// - `AutoNetworkSwitchCard` (Wi-Fi -> LAN / 5G·4G -> WAN)
/// - `LanSettingsCard` (Independent Keychain `lanToken` unpair + Manual IP override)
/// - `WanRelaySettingsCard` (WSS URL / Bare VPS IPv4 auto-detection + Self-Signed TLS alert + Independent WAN unpair)
/// - `SecurityAndApprovalCard` (4–6 digit PIN setup/change, Face ID switch strictly gated on `hasPin`, `requirePinForSend`, `SanitizedLogViewerSheet`)
/// - `NotificationAndDndCard` (Master push, task-done notify, DND `23:30`–`07:00`)
/// - `IOSPlatformCapabilitiesCard` (Replaces Android battery whitelist/autostart with live iOS permission diagnostics, Siri `AppIntents`, `ShareExtension` & P1–P7 transparent guide)
public struct SettingsAndThemeView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject public var viewModel: ClawBridgeUIViewModel

    @State private var relayUrlInput: String = ""
    @State private var trustSelfSigned: Bool = false
    @State private var showSelfSignedWarning: Bool = false
    @State private var lanManualHostInput: String = ""
    @State private var projectsRootInput: String = ""
    @State private var currentPinInput: String = ""
    @State private var newPinInput: String = ""
    @State private var dndStartInput: String = "23:30"
    @State private var dndEndInput: String = "07:00"
    @State private var statusBanner: String? = nil
    @State private var isErrorBanner: Bool = false
    @State private var showSanitizedLogsSheet: Bool = false
    @State private var showPlatformGuideSheet: Bool = false

    public init(viewModel: ClawBridgeUIViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClawDimens.sectionGap) {
                if let banner = statusBanner ?? viewModel.workspaceConfig.feedbackMessage {
                    let err = statusBanner != nil ? isErrorBanner : viewModel.workspaceConfig.isError
                    Text(banner)
                        .font(.system(size: 12.5))
                        .foregroundStyle(err ? palette.error : palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(err ? palette.errorBg : palette.accentSoft))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(err ? palette.errorBorder : palette.accentBorder, lineWidth: 1))
                }

                // 1. Theme & 6-Section 2D HSV Color Picker
                ThemeCustomizationCard(
                    themeConfig: viewModel.appSettings.themeConfig,
                    onSetDarkMode: { isDark in viewModel.onSetDarkModeHandler(isDark) },
                    onUpdateSectionColor: { sec, argb in viewModel.onUpdateSectionColorHandler(sec, argb) },
                    onApplyPreset: { preset in viewModel.onApplyPresetHandler(preset) },
                    onResetCurrentMode: { viewModel.onResetModeColorsHandler() }
                )

                // 2. Default New-Project Desktop Workspace Root
                workspaceRootCard

                // 3. Smart Auto-Network Switch
                autoNetworkCard

                // 4. LAN Direct Configuration & Independent Unpair
                lanSettingsCard

                // 5. WAN WSS Relay Configuration & Independent Unpair
                wanRelaySettingsCard
                wanDevicePairingCard

                // 6. Security Approval Center (PIN Baseline + Face ID + Sanitized Logs)
                securityCenterCard

                // 7. Notifications & DND Quiet Hours
                notificationAndDndCard

                // 8. iOS Permissions, Siri AppIntents & P1–P7 Platform Alternatives Center
                iosPlatformCapabilitiesCard
            }
            .padding(.horizontal, ClawDimens.screenPadding)
            .padding(.vertical, ClawDimens.spaceLg)
        }
        .onAppear {
            syncLocalFieldsFromSettings()
            viewModel.onRefreshPermissionsHandler()
        }
        .onChange(of: viewModel.workspaceConfig.projectsRootDir) { newRoot in
            let resolved = resolvedProjectsRoot(
                workspaceRoot: newRoot,
                settingsRoot: viewModel.appSettings.projectsRootDir,
                defaultDesktop: viewModel.workspaceConfig.defaultDesktopDir
            )
            if !resolved.isEmpty {
                projectsRootInput = resolved
            }
        }
        .onChange(of: viewModel.workspaceConfig.defaultDesktopDir) { newDefault in
            if projectsRootInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let resolved = resolvedProjectsRoot(
                    workspaceRoot: viewModel.workspaceConfig.projectsRootDir,
                    settingsRoot: viewModel.appSettings.projectsRootDir,
                    defaultDesktop: newDefault
                )
                if !resolved.isEmpty {
                    projectsRootInput = resolved
                }
            }
        }
        .onChange(of: viewModel.appSettings.projectsRootDir) { newSettingsRoot in
            if viewModel.workspaceConfig.projectsRootDir.isEmpty && !newSettingsRoot.isEmpty {
                projectsRootInput = newSettingsRoot
            }
        }
        .onChange(of: viewModel.workspaceConfig.seq) { _ in
            guard !viewModel.workspaceConfig.saving, !viewModel.workspaceConfig.isError else { return }
            let resolved = resolvedProjectsRoot(
                workspaceRoot: viewModel.workspaceConfig.projectsRootDir,
                settingsRoot: viewModel.appSettings.projectsRootDir,
                defaultDesktop: viewModel.workspaceConfig.defaultDesktopDir
            )
            if !resolved.isEmpty {
                projectsRootInput = resolved
            }
        }
        .task(id: statusBanner) {
            guard statusBanner != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            statusBanner = nil
        }
        .task(id: "\(viewModel.workspaceConfig.seq):\(viewModel.workspaceConfig.feedbackMessage ?? "")") {
            guard viewModel.workspaceConfig.feedbackMessage != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            viewModel.onClearWorkspaceFeedbackHandler()
        }
        .alert("安全警告：信任自签 TLS 证书", isPresented: $showSelfSignedWarning) {
            Button("取消", role: .cancel) {}
            Button("知晓风险并开启", role: .destructive) {
                trustSelfSigned = true
            }
        } message: {
            Text("开启后将跳过标准 CA 证书链校验，存在中间人攻击风险。仅在使用免域名 VPS 公网 IPv4 自签证书时开启，生产正规域名中继建议保持关闭。")
        }
        .sheet(isPresented: $showSanitizedLogsSheet) {
            SanitizedLogViewerSheet(
                lines: viewModel.sanitizedLogLines,
                onRefresh: { viewModel.onRefreshLogsHandler() },
                exportFileProvider: { viewModel.onExportLogsURLHandler() },
                onDismiss: { showSanitizedLogsSheet = false }
            )
            .environment(\.clawPalette, palette)
        }
        .sheet(isPresented: $showPlatformGuideSheet) {
            IOSPlatformAlternativesDetailSheet(onDismiss: { showPlatformGuideSheet = false })
                .environment(\.clawPalette, palette)
        }
    }

    private func syncLocalFieldsFromSettings() {
        let s = viewModel.appSettings
        relayUrlInput = s.relayUrl
        trustSelfSigned = s.trustSelfSigned
        lanManualHostInput = viewModel.lanSnapshot.manualHostOverride.isEmpty
            ? viewModel.lanSnapshot.knownIp
            : viewModel.lanSnapshot.manualHostOverride
        let syncedRoot = resolvedProjectsRoot(
            workspaceRoot: viewModel.workspaceConfig.projectsRootDir,
            settingsRoot: s.projectsRootDir,
            defaultDesktop: viewModel.workspaceConfig.defaultDesktopDir
        )
        projectsRootInput = syncedRoot
        dndStartInput = s.dndStart
        dndEndInput = s.dndEnd
    }

    private func resolvedProjectsRoot(
        workspaceRoot: String,
        settingsRoot: String,
        defaultDesktop: String
    ) -> String {
        if !workspaceRoot.isEmpty { return workspaceRoot }
        if !settingsRoot.isEmpty { return settingsRoot }
        return defaultDesktop
    }

    private func showTransientNotice(_ msg: String, isError: Bool = false) {
        isErrorBanner = isError
        statusBanner = msg
    }

    // MARK: - Cards

    private var workspaceRootCard: some View {
        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("新建项目工作区目录")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
            Text("手机新建 Project 时，将在电脑此路径下创建自定义命名的项目文件夹。默认位于 C 盘桌面。")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            TextField(
                viewModel.workspaceConfig.defaultDesktopDir.isEmpty ? "C:\\Users\\<用户>\\Desktop" : viewModel.workspaceConfig.defaultDesktopDir,
                text: $projectsRootInput
            )
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            .accessibilityIdentifier("settings_projects_root_input")

            HStack(spacing: 8) {
                Button {
                    if !viewModel.workspaceConfig.defaultDesktopDir.isEmpty {
                        projectsRootInput = viewModel.workspaceConfig.defaultDesktopDir
                    }
                    viewModel.onSaveProjectsRootHandler("", true)
                } label: {
                    Text("恢复 C 盘桌面")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.workspaceConfig.saving)
                .accessibilityIdentifier("settings_reset_projects_root_btn")

                Button {
                    let trimmed = projectsRootInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    viewModel.onSaveProjectsRootHandler(trimmed, false)
                } label: {
                    Text(viewModel.workspaceConfig.saving ? "同步中..." : "保存默认目录")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.onPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                }
                .buttonStyle(.plain)
                .disabled(projectsRootInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.workspaceConfig.saving)
                .accessibilityIdentifier("settings_save_projects_root_btn")
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.primaryBorder, lineWidth: 1))
    }

    private var autoNetworkCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("智能网络自动切换（出门免手动切换）")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("• 连上 Wi-Fi / 有线时：自动优先尝试「内网直连」（若外部陌生 Wi-Fi 约 3s 未发现电脑且已配好中继，自动回退外网中继）\n• 变成 5G / 4G 移动网时：立即自动切换为「外网中继」")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
            }
            Toggle("", isOn: Binding(
                get: { viewModel.appSettings.autoNetworkSwitch },
                set: { want in
                    viewModel.onSetAutoNetworkEnabledHandler(want)
                    showTransientNotice(
                        want
                            ? "已开启智能网络切换：Wi-Fi 自动优先内网，5G/4G 自动走外网"
                            : "已关闭智能网络切换，将固定使用手动选择的通道"
                    )
                }
            ))
            .labelsHidden()
            .tint(palette.accent)
            .accessibilityIdentifier("switch_auto_network")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
    }

    private var lanSettingsCard: some View {
        let snap = viewModel.lanSnapshot
        return VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "wifi")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("内网直连 (LAN) 配置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
            Text("内网配对凭证（lanToken）独立加密保存在 iOS Keychain 中，解除内网绑定不会影响外网中继配对。")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            ClawMetaRow(
                label: "内网绑定状态",
                value: snap.isPaired
                    ? "已配对 · \(!snap.bridgeDeviceName.isEmpty ? snap.bridgeDeviceName : (!snap.bridgeDeviceId.isEmpty ? snap.bridgeDeviceId : "电脑桥端"))"
                    : "未配对"
            )

            if !snap.knownIp.isEmpty {
                ClawMetaRow(label: "记住的局域网地址", value: "\(snap.knownIp):\(snap.knownPort)")
            }

            TextField("例如 192.168.1.50 或 192.168.1.5:18791（留空自动发现）", text: $lanManualHostInput)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                .accessibilityIdentifier("settings_lan_ip_input")

            HStack(spacing: 8) {
                Button {
                    viewModel.onUnpairLanHandler()
                    showTransientNotice("已解除内网直连绑定（不影响外网配对）")
                } label: {
                    Text("解除内网绑定")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn_settings_unpair_lan")

                Button {
                    let clean = lanManualHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    viewModel.onConnectManualLanHandler(clean)
                    viewModel.selectedTab = 0
                } label: {
                    Text("切内网并直连 IP")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.accent))
                }
                .buttonStyle(.plain)
                .disabled(lanManualHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    private var wanRelaySettingsCard: some View {
        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primary)
                Text("外网中继服务器（VPS 公网 IP 直连 / 域名）")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
            Text("直接对接自建 WSS 中继服务（严禁第三方组网）。支持填写正规 WSS 域名或 VPS 公网 IPv4:端口（如 203.0.113.10:8443，保存时自动开启自签 TLS 兼容）。")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            TextField("例如 wss://relay.example.com 或 203.0.113.10:8443", text: $relayUrlInput)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                .accessibilityIdentifier("settings_relay_url_input")

            Divider().overlay(palette.border)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("信任自签 TLS 证书（VPS 纯 IP 直连）")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textPrimary)
                    Text("填 VPS 公网 IP 保存时将自动开启；填正规域名时建议关闭")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { trustSelfSigned },
                    set: { want in
                        if want { showSelfSignedWarning = true }
                        else { trustSelfSigned = false }
                    }
                ))
                .labelsHidden()
                .tint(palette.accent)
            }

            Button {
                let raw = relayUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = Self.normalizeRelayPreview(raw)
                if normalized.lowercased().hasPrefix("ws://")
                    && !normalized.contains("127.0.0.1")
                    && !normalized.lowercased().contains("localhost") {
                    showTransientNotice("外网中继禁止使用明文 ws://，请改用加密 wss://", isError: true)
                    return
                }
                let isBareIpv4 = Self.isBareIpv4Relay(normalized)
                let effectiveTrust = isBareIpv4 ? true : trustSelfSigned
                if isBareIpv4 { trustSelfSigned = true }
                let changed = normalized != viewModel.appSettings.relayUrl
                viewModel.onSaveRelayConfigHandler(normalized, effectiveTrust)
                showTransientNotice(
                    changed
                        ? "已保存新中继并重置外网凭证，请回首页输入 6 位配对码"
                        : "外网中继配置已保存并重连"
                )
                if changed { viewModel.selectedTab = 0 }
            } label: {
                Text("保存中继设置并重连")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.onPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_save_relay_config")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    private var wanDevicePairingCard: some View {
        VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            Text("外网配对与设备信息")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            ClawMetaRow(label: "本机设备 ID", value: viewModel.appSettings.deviceId)
            ClawMetaRow(
                label: "外网绑定状态",
                value: viewModel.appSettings.isWanPaired
                    ? "已绑定 · \(viewModel.appSettings.pairedBridgeId)"
                    : "未绑定"
            )

            Button {
                viewModel.onUnpairWanHandler()
                showTransientNotice("已解除外网中继配对，请在首页外网模式下重新输入 6 位配对码")
                viewModel.selectedTab = 0
            } label: {
                Text("重新配对外网中继 / 解除外网绑定")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_settings_unpair_wan")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    // MARK: - Security Center (PIN Baseline + Face ID + Sanitized Logs)

    private var securityCenterCard: some View {
        let s = viewModel.appSettings
        return VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("安全审批中心（PIN 底线 & Face ID）")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }

            Text(
                s.hasPin
                    ? "安全 PIN：已设置（SHA-256 + 16B 随机盐存入 Keychain，高风险命令强制底线）"
                    : "安全 PIN：未设置（高风险命令强制要求 4–6 位数字 PIN；设置 PIN 后方可启用 Face ID 辅助审批）"
            )
            .font(.system(size: 12))
            .foregroundStyle(s.hasPin ? palette.success : palette.warning)

            if s.hasPin {
                SecureField("原安全 PIN（修改 PIN 时必填）", text: Binding(
                    get: { currentPinInput },
                    set: { currentPinInput = String($0.filter(\.isNumber).prefix(6)) }
                ))
                .font(.system(size: 13.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }

            HStack(spacing: 8) {
                SecureField(s.hasPin ? "新 PIN (4–6 位纯数字)" : "设置安全 PIN (4–6 位纯数字)", text: Binding(
                    get: { newPinInput },
                    set: { newPinInput = String($0.filter(\.isNumber).prefix(6)) }
                ))
                .font(.system(size: 13.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                .accessibilityIdentifier("settings_pin_input")

                let canSavePin = (4...6).contains(newPinInput.count) && (!s.hasPin || (4...6).contains(currentPinInput.count))
                Button {
                    let result = viewModel.onSaveOrChangePinHandler(s.hasPin ? currentPinInput : nil, newPinInput)
                    switch result {
                    case .success:
                        currentPinInput = ""
                        newPinInput = ""
                        showTransientNotice("安全 PIN 已加密保存至 iOS Keychain（SHA-256）")
                    case .failure(let msg):
                        showTransientNotice(msg.message, isError: true)
                    }
                } label: {
                    Text(s.hasPin ? "修改 PIN" : "保存 PIN")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(canSavePin ? palette.onPrimary : palette.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(canSavePin ? palette.primary : palette.surfaceElevated))
                }
                .buttonStyle(.plain)
                .disabled(!canSavePin)
                .accessibilityIdentifier("btn_save_pin")
            }

            Divider().overlay(palette.border)

            // Face ID / Touch ID Toggle — STRICTLY GATED ON `hasPin == true`
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: s.biometricHardwareKind.sfSymbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(s.hasPin ? palette.accent : palette.textMuted)
                        Text("开启 \(s.biometricHardwareKind.displayName) 快捷审批")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(s.hasPin ? palette.textPrimary : palette.textMuted)
                    }
                    Text(
                        !s.hasPin
                            ? "安全底线限制：请先在上方设置 4–6 位安全 PIN 后才可开启生物识别"
                            : (s.isHardwareBiometryAvailable
                                ? "已设 PIN 底线保护；验证取消或失败时自动无缝回退 PIN 键盘"
                                : "当前设备未录入或未授权生物识别，审批将使用安全 PIN")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { s.hasPin && s.biometricUnlockEnabled },
                    set: { want in
                        guard s.hasPin else {
                            showTransientNotice("请先设置 4–6 位安全 PIN 后再启用生物识别", isError: true)
                            return
                        }
                        _ = viewModel.onSetBiometricUnlockHandler(want)
                    }
                ))
                .labelsHidden()
                .tint(palette.accent)
                .disabled(!s.hasPin)
                .accessibilityIdentifier("switch_biometric_unlock")
            }

            Divider().overlay(palette.border)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发送消息也需要 PIN 校验")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textPrimary)
                    Text("高风险命令审批始终强制需要 PIN（不可关闭）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { s.requirePinForSend },
                    set: { req in viewModel.onUpdatePrefsHandler(req, nil, nil, nil, nil, nil) }
                ))
                .labelsHidden()
                .tint(palette.accent)
            }

            Divider().overlay(palette.border)

            Button {
                viewModel.onRefreshLogsHandler()
                showSanitizedLogsSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("查看与导出本地脱敏诊断日志（自动抹除令牌）")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("btn_open_sanitized_logs")
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    // MARK: - Notifications & DND

    private var notificationAndDndCard: some View {
        let s = viewModel.appSettings
        return VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                Text("通知与免打扰时段")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }

            HStack {
                Text("启用推送通知")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { s.notificationsEnabled },
                    set: { on in viewModel.onUpdatePrefsHandler(nil, on, nil, nil, nil, nil) }
                ))
                .labelsHidden()
                .tint(palette.accent)
            }

            Divider().overlay(palette.border)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("会话任务结束通知")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textPrimary)
                    Text("会话任务执行完成时推送本地通知（15s 防重冷却），点击直达对应对话")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { s.notificationsEnabled && s.taskDoneNotifyEnabled },
                    set: { on in viewModel.onUpdatePrefsHandler(nil, nil, on, nil, nil, nil) }
                ))
                .labelsHidden()
                .tint(palette.accent)
                .disabled(!s.notificationsEnabled)
                .accessibilityIdentifier("switch_task_done_notify")
            }

            Divider().overlay(palette.border)

            HStack {
                Text("开启免打扰静音时段")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { s.dndEnabled },
                    set: { on in viewModel.onUpdatePrefsHandler(nil, nil, nil, on, nil, nil) }
                ))
                .labelsHidden()
                .tint(palette.accent)
            }

            if s.dndEnabled {
                HStack(spacing: 8) {
                    TextField("23:30", text: $dndStartInput)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))

                    Text("至")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)

                    TextField("07:00", text: $dndEndInput)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }

                Button {
                    viewModel.onUpdatePrefsHandler(
                        nil, nil, nil, nil,
                        dndStartInput.trimmingCharacters(in: .whitespacesAndNewlines),
                        dndEndInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    showTransientNotice("免打扰静音时段已保存")
                } label: {
                    Text("保存免打扰时段")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    // MARK: - iOS Permissions, Siri Shortcuts & Platform Alternatives Card (P1–P7)

    private var iosPlatformCapabilitiesCard: some View {
        let p = viewModel.permissionSnapshot
        return VStack(alignment: .leading, spacing: ClawDimens.spaceMd) {
            HStack(spacing: 8) {
                Image(systemName: "iphone.badge.play")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("iOS 权限、快捷指令与后台机制中心")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }

            Text("iOS 无安卓「忽略电池优化 / 厂商自启动」开关；ClawBridge 采用 Apple 官方 BGTask 后台刷新 + 中继 200 条离线队列 + 切回前台 <100ms 零感秒连恢复。")
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)

            VStack(spacing: 8) {
                permissionStatusRow(icon: "bell.fill", title: "通知与锁屏交互权限", status: p.notificationStatusLabel, healthy: p.notificationHealthy)
                permissionStatusRow(icon: "wifi.router", title: "本地网络 (LAN 发现)", status: p.localNetworkStatusLabel, healthy: p.localNetworkHealthy)
                permissionStatusRow(icon: "faceid", title: "生物识别辅助审批", status: p.biometricStatusLabel, healthy: p.biometricHealthy)
                permissionStatusRow(icon: "arrow.triangle.2.circlepath", title: "后台应用刷新 (BGTask)", status: p.backgroundRefreshStatusLabel, healthy: p.backgroundRefreshHealthy)
            }

            // Siri / AppIntents & ShareExtension Guide
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.primary)
                    Text("内置 Siri / 快捷指令与系统分享扩展")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                }
                Text("• 在系统「快捷指令」或 Action Button 可直接调用：「查询 ClawBridge 剩余配额」「查看待审批操作」「向最近会话发送快捷指令」\n• 在系统相册 / Safari / 文件 App 点击「分享 → 发送到 ClawBridge」可一键跨应用投递附件（≤ 64 MB）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.canvas))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))

            HStack(spacing: 8) {
                Button {
                    viewModel.onOpenSystemSettingsHandler()
                } label: {
                    Text("前往 iOS 系统权限设置")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    showPlatformGuideSheet = true
                } label: {
                    Text("平台机制透明说明 (P1–P7)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.accentSoft))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn_open_ios_platform_guide")
            }
        }
        .padding(ClawDimens.cardPadding)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }

    @ViewBuilder
    private func permissionStatusRow(icon: String, title: String, status: String, healthy: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(healthy ? palette.success : palette.warning)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textPrimary)
            Spacer()
            Text(status)
                .font(.system(size: 11.5))
                .foregroundStyle(healthy ? palette.success : palette.warning)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surfaceElevated))
    }

    // MARK: - URL Preview Helpers

    private static func normalizeRelayPreview(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.isEmpty { return ProtocolConstants.defaultRelayURL }
        if s.lowercased().hasPrefix("https://") {
            s = "wss://" + s.dropFirst("https://".count)
        } else if s.lowercased().hasPrefix("http://") {
            s = "ws://" + s.dropFirst("http://".count)
        } else if !s.lowercased().hasPrefix("wss://") && !s.lowercased().hasPrefix("ws://") {
            s = "wss://" + s
        }
        return s
    }

    private static func isBareIpv4Relay(_ normalized: String) -> Bool {
        guard let url = URL(string: normalized), let host = url.host else { return false }
        if host == "127.0.0.1" { return false }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

// MARK: - Sanitized Local Diagnostics Log Viewer Sheet

public struct SanitizedLogViewerSheet: View {
    @Environment(\.clawPalette) private var palette
    public let lines: [String]
    public let onRefresh: () -> Void
    public let exportFileProvider: () -> URL?
    public let onDismiss: () -> Void

    @State private var filterQuery: String = ""
    @State private var exportedURL: URL? = nil

    private var filteredLines: [String] {
        let q = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return lines }
        return lines.filter { $0.lowercased().contains(q) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地脱敏诊断日志")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("所有 64 位十六进制令牌、deviceToken、lanToken 与 PIN 摘要已自动正则抹除")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textMuted)
                TextField("筛选日志关键字...", text: $filterQuery)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9).fill(palette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.border, lineWidth: 1))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if filteredLines.isEmpty {
                        Text("暂无匹配的本地诊断日志")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textMuted)
                            .padding(.vertical, 20)
                    } else {
                        ForEach(Array(filteredLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceCode))
            .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))

            HStack(spacing: 10) {
                Spacer()
                if let url = exportedURL ?? exportFileProvider() {
                    ShareLink(item: url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 13, weight: .semibold))
                            Text("导出脱敏日志文件")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.primary))
                    }
                }
            }
        }
        .padding(16)
        .background(palette.surface.ignoresSafeArea())
        .onAppear {
            exportedURL = exportFileProvider()
        }
    }
}

// MARK: - Transparent P1–P7 iOS Platform Alternatives Explanation Sheet

public struct IOSPlatformAlternativesDetailSheet: View {
    @Environment(\.clawPalette) private var palette
    public let onDismiss: () -> Void

    private let items: [(code: String, title: String, detail: String)] = [
        ("P1/P2", "后台长连接、开机自启与定时唤醒替代", "iOS 禁止普通 App 无故常驻后台 Socket、无 3.5m 精确闹钟与开机自启广播。本应用采用 beginBackgroundTask(25~30s) 退后台优雅排空 + BGAppRefreshTask/BGProcessingTask 定时拉取中继 200 条 FIFO 离线队列 + 切回前台 <100ms 半开探活秒连，配合 seen_notify_ids/resolved_approval_ids 环形幂等表确保零重复执行。"),
        ("P3", "锁屏分级交互通知", "低风险审批支持通知栏直接点「批准」短连后台回执；高风险操作（含未知风险 Fail-Closed）强制 .foreground + .authenticationRequired 唤起主 App 进入安全 PIN / Face ID 验证弹窗，绝不免 PIN 放行。"),
        ("P4", "跨应用图片与文件投递", "App 内集成 PhotosPicker 与安全域 .fileImporter（256KB Base64 分片，上限 64MB），并额外提供系统级「分享 → 发送到 ClawBridge」ShareExtension。"),
        ("P5", "产物打开与可执行包安全限制", "iOS 系统严禁第三方应用直接安装 .apk / .ipa 可执行包。下载任意产物后完整保留在本地沙盒，原生支持 QuickLook 预览与系统分享面板存储到「文件」或 AirDrop 导出。"),
        ("P6", "系统级权限自检与 Siri 快捷指令", "替代安卓电池白名单与厂商自启动页，提供实时权限自检与 3 个 AppIntents 快捷指令（查询配额、查看待审批、发送快捷指令）。"),
        ("P7", "局域网直连与本地网络权限", "使用 NWConnection 绑定物理 Wi-Fi/有线网卡旁路 VPN/5G 抢路由；支持已知 IP /healthz 快连、UDP 18792 子网广播发现，以及无权限时的手动 IP 单播直连兜底。"),
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("iOS 平台机制与替代方案说明 (P1–P7)")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(palette.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items, id: \.code) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(row.code)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(palette.accentSoft))
                                Text(row.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                            }
                            Text(row.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                    }
                }
            }
        }
        .padding(16)
        .background(palette.surface.ignoresSafeArea())
    }
}
