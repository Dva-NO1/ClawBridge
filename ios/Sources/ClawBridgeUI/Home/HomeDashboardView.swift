import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeNet

/// Tab 1 — Home Dashboard (`HomeDashboardView`), 1:1 aligned with Android `HomeScreen`:
/// - LAN Mismatch / Manual IP Fallback Card
/// - Connection Hero Card + WAN/LAN 6-Digit Pairing Guide Card
/// - Pending Approvals Summary + Inline PendingApprovalCard List
/// - Quota Sync Timestamp & `>15m` Stale Amber Banner
/// - Four Client Remaining-Quota Fuel-Gauge Cards (Codex OpenAI, DSH Account, Antigravity Gemini 5h/7d, Claude/GPT 5h/7d)
public struct HomeDashboardView: View {
    @Environment(\.clawPalette) private var palette
    @ObservedObject public var viewModel: ClawBridgeUIViewModel
    @State private var nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)

    private let refreshTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    public init(viewModel: ClawBridgeUIViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let conn = viewModel.connState
        let isLanMode = conn.connectionMode == .lan
        let canBio = viewModel.appSettings.hasPin
            && viewModel.appSettings.biometricUnlockEnabled
            && viewModel.appSettings.isHardwareBiometryAvailable

        ScrollView {
            VStack(alignment: .leading, spacing: ClawDimens.sectionGap) {
                // 0. LAN discovery failure / PC LAN off explicit notice + 1-tap switch back to WAN
                if isLanMode && conn.socketStatus == .error {
                    LanMismatchAndDiscoveryCard(
                        connState: conn,
                        onRetryDiscover: { viewModel.onPingOrReconnectHandler() },
                        onManualConnect: { host in viewModel.onConnectManualLanHandler(host) },
                        onSwitchToWan: { viewModel.onSwitchModeHandler(.wan) }
                    )
                }

                // 1. Primary Connection Hero Card
                ConnectionHeroCard(
                    state: conn,
                    planName: viewModel.quotaState.planName,
                    onPingOrReconnect: { viewModel.onPingOrReconnectHandler() },
                    onOpenSettings: { viewModel.selectedTab = 2 }
                )

                // 2. Unpaired 6-Digit Pairing Guide Card (LAN vs WAN)
                if !conn.paired {
                    if isLanMode && conn.socketStatus != .error {
                        LanPairingGuideCard(
                            connState: conn,
                            onSubmitLanPairCode: { code in viewModel.onSubmitPairCodeHandler(code) },
                            onManualConnect: { host in viewModel.onConnectManualLanHandler(host) }
                        )
                    } else if !isLanMode {
                        WanPairingGuideCard(
                            connState: conn,
                            onSubmitPairCode: { code in viewModel.onSubmitPairCodeHandler(code) }
                        )
                    }
                }

                // 3. Pending Approvals Entry Summary Card
                pendingApprovalsSummaryCard

                // Inline Pending Approval Cards
                ForEach(viewModel.pendingApprovals) { appr in
                    PendingApprovalCard(
                        item: appr,
                        desktopOnline: viewModel.desktopOnline,
                        canUseBiometricShortcut: canBio,
                        onApproveClick: { viewModel.onRequestApproveItemHandler(appr) },
                        onRejectClick: { viewModel.onRequestRejectItemHandler(appr) }
                    )
                }

                // 4. Quota Sync Timestamp & >15m Stale Warning Strip
                quotaSyncBanner

                // 5A. Codex OpenAI Independent Quota Card
                clientSectionHeader(
                    source: "codex",
                    title: "Codex 桌面端额度",
                    trailing: viewModel.quotaState.codexOpenAi?.planName ?? "OpenAI"
                )
                CodexOpenAiQuotaCard(codexQuota: viewModel.quotaState.codexOpenAi, nowMs: nowMs)

                // 5B. DSH Desktop Account & Balance Card
                clientSectionHeader(
                    source: "dsh",
                    title: "DSH 桌面端账户",
                    trailing: viewModel.quotaState.dshQuota?.planName ?? "DeepSeek"
                )
                DshAccountQuotaCard(dshQuota: viewModel.quotaState.dshQuota)

                // 5C. Antigravity Client Dual-Pool Cards (Gemini + Claude/GPT)
                clientSectionHeader(
                    source: "antigravity",
                    title: "Antigravity 客户端额度",
                    trailing: viewModel.quotaState.planName
                )
                QuotaDualWindowCard(
                    title: "Gemini 模型配额",
                    subtitle: "反重力 Gemini 4 / 3.8 系列共享池",
                    group: viewModel.quotaState.gemini,
                    nowMs: nowMs,
                    source: "antigravity"
                )
                .accessibilityIdentifier("antigravity_gemini_quota_card")
                QuotaDualWindowCard(
                    title: "Claude / GPT 附赠池",
                    subtitle: "反重力内置 Opus / Sonnet 池，与 Codex 额度独立",
                    group: viewModel.quotaState.claudeGpt,
                    nowMs: nowMs,
                    source: "antigravity"
                )
                .accessibilityIdentifier("antigravity_claude_quota_card")
            }
            .padding(.horizontal, ClawDimens.screenPadding)
            .padding(.vertical, ClawDimens.spaceLg)
        }
        .refreshable {
            await MainActor.run {
                viewModel.onTopRefreshHandler()
            }
        }
        .onReceive(refreshTimer) { _ in
            nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
    }

    private var pendingApprovalsSummaryCard: some View {
        let count = viewModel.pendingApprovalBadgeCount
        return Button {
            viewModel.selectedTab = 1
        } label: {
            HStack(spacing: ClawDimens.spaceMd) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("待确认事项")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(
                        !viewModel.desktopOnline
                            ? "桌面离线，所有写操作已安全锁定"
                            : (count > 0 ? "有 \(count) 个操作等待确认，点击查看" : "当前暂无待审批操作，点击进入会话列表")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text("\(count)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(count > 0 ? palette.error : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(count > 0 ? palette.errorBg : palette.surfaceElevated))
                        .overlay(Capsule().strokeBorder(count > 0 ? palette.errorBorder : palette.border, lineWidth: 1))

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                }
            }
            .padding(ClawDimens.cardPadding)
            .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
            .overlay(
                RoundedRectangle(cornerRadius: ClawDimens.cardRadius)
                    .strokeBorder(count > 0 ? palette.errorBorder : palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pending_approvals_summary_card")
    }

    @ViewBuilder
    private var quotaSyncBanner: some View {
        if let fetchedAt = viewModel.quotaState.fetchedAt {
            let isStale = viewModel.quotaState.isStale(nowMs: nowMs)
            let timeStr = ClawDisplayHelpers.formatSyncTimestamp(fetchedAt)
            if isStale || viewModel.quotaState.fromCache {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.warning)
                    Text(
                        isStale
                            ? "非实时数据（超过 15 分钟未刷新）· 数据时间：\(timeStr)"
                            : "本地缓存数据 · 数据时间：\(timeStr)"
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(palette.warning)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.warningBg))
                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.warningBorder, lineWidth: 1))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                    Text("配额同步于 \(timeStr) · \(viewModel.quotaState.planName)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder
    private func clientSectionHeader(source: String, title: String, trailing: String) -> some View {
        HStack(spacing: 8) {
            ClawSourceBadge(source: source)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
            Spacer()
            if !trailing.isEmpty {
                Text(trailing)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(.top, 4)
        .padding(.horizontal, 2)
    }
}

// MARK: - Four Remaining-Quota Fuel-Gauge Cards

public struct CodexOpenAiQuotaCard: View {
    @Environment(\.clawPalette) private var palette
    public let codexQuota: UICodexQuotaSnapshot?
    public let nowMs: Int64

    public init(codexQuota: UICodexQuotaSnapshot?, nowMs: Int64) {
        self.codexQuota = codexQuota
        self.nowMs = nowMs
    }

    public var body: some View {
        let subtitlePlan: String = {
            if let plan = codexQuota?.planName, !plan.isEmpty {
                return plan
            }
            return "OpenAI"
        }()

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                ClientBrandIconView(kind: .codex, size: 18, showContainer: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenAI 独立额度池")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text("\(subtitlePlan) · Codex 桌面端配额")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let codexQuota, codexQuota.available, codexQuota.resetCreditsCount > 0 {
                    Text("免费重置券 \(codexQuota.resetCreditsCount) 张")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.accentSoft))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
                }
            }

            Divider().overlay(palette.border.opacity(0.7))

            if let codexQuota, codexQuota.available,
               codexQuota.window5h != nil || codexQuota.window7d != nil {
                if let w5h = codexQuota.window5h {
                    QuotaFuelGaugeBarRow(label: "5 小时额度", bucket: w5h, nowMs: nowMs)
                }
                if codexQuota.window5h != nil && codexQuota.window7d != nil {
                    Divider().overlay(palette.border.opacity(0.55))
                }
                if let w7d = codexQuota.window7d {
                    QuotaFuelGaugeBarRow(label: "7 天周额度", bucket: w7d, nowMs: nowMs)
                }
            } else {
                Text("等待桌面端 Codex 返回 OpenAI 额度数据...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textMuted)
            }
        }
        .padding(ClawDimens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
        .accessibilityIdentifier("codex_quota_card")
    }
}

public struct DshAccountQuotaCard: View {
    @Environment(\.clawPalette) private var palette
    public let dshQuota: UIDshQuotaSnapshot?

    public init(dshQuota: UIDshQuotaSnapshot?) {
        self.dshQuota = dshQuota
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dshQuota?.pausedBySafetyGate == true {
                HStack(alignment: .center, spacing: 10) {
                    ClientBrandIconView(kind: .dsh, size: 18, showContainer: true)
                    Text("DeepSeek Harness 安全隔离")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("待批准启用")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.warning)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.warningBg))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(palette.warningBorder, lineWidth: 1))
                }
                Text("当前处于零接触安全隔离保护中，不触碰电脑正在运行的 DSH 任务；批准开启后将实时同步会话与余额。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
            } else if let dsh = dshQuota, dsh.available {
                HStack(alignment: .center, spacing: 10) {
                    ClientBrandIconView(kind: .dsh, size: 20, showContainer: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dsh.accountLabel.isEmpty ? "DeepSeek 官方账户" : dsh.accountLabel)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text("支持 DeepSeek-V4-Pro / V4.1-Flash · 1M 上下文")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let bonus = dsh.bonusBalance, !bonus.isEmpty {
                        Text("赠金 \(bonus)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.accentSoft))
                            .overlay(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).strokeBorder(palette.accentBorder, lineWidth: 1))
                    }
                }

                if !(dsh.cnyBalance ?? "").isEmpty || !(dsh.usdBalance ?? "").isEmpty {
                    Divider().overlay(palette.border.opacity(0.65))
                    HStack {
                        Text("可用充值余额")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text(formattedDshBalance(dsh))
                            .font(.system(size: 17, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    ClientBrandIconView(kind: .dsh, size: 18, showContainer: true)
                    Text("等待桌面端同步 DeepSeek Harness 账户与状态...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textMuted)
                }
            }
        }
        .padding(ClawDimens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
        .accessibilityIdentifier("dsh_quota_card")
    }

    private func formattedDshBalance(_ dsh: UIDshQuotaSnapshot) -> String {
        var parts: [String] = []
        if let cny = dsh.cnyBalance, !cny.isEmpty {
            parts.append(cny.hasPrefix("¥") ? cny : "¥\(cny)")
        }
        if let usd = dsh.usdBalance, !usd.isEmpty, usd != "0.00", usd != "$0.00" {
            parts.append(usd.hasPrefix("$") ? usd : "$\(usd)")
        }
        return parts.isEmpty ? "¥0.00" : parts.joined(separator: " · ")
    }
}

public struct QuotaDualWindowCard: View {
    @Environment(\.clawPalette) private var palette
    public let title: String
    public let subtitle: String
    public let group: UIQuotaGroupSnapshot?
    public let nowMs: Int64
    public let source: String

    public init(
        title: String,
        subtitle: String,
        group: UIQuotaGroupSnapshot?,
        nowMs: Int64,
        source: String = "antigravity"
    ) {
        self.title = title
        self.subtitle = subtitle
        self.group = group
        self.nowMs = nowMs
        self.source = source
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                ClientBrandIconView(source: source, size: 18, showContainer: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                }
            }

            Divider().overlay(palette.border.opacity(0.7))

            if let group, group.window5h != nil || group.window7d != nil {
                if let w5h = group.window5h {
                    QuotaFuelGaugeBarRow(label: "5 小时窗口", bucket: w5h, nowMs: nowMs)
                }
                if group.window5h != nil && group.window7d != nil {
                    Divider().overlay(palette.border.opacity(0.55))
                }
                if let w7d = group.window7d {
                    QuotaFuelGaugeBarRow(label: "7 天周限额", bucket: w7d, nowMs: nowMs)
                }
            } else {
                Text("等待桌面桥返回配额数据...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textMuted)
            }
        }
        .padding(ClawDimens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: ClawDimens.cardRadius).strokeBorder(palette.border, lineWidth: 1))
    }
}

public struct QuotaFuelGaugeBarRow: View {
    @Environment(\.clawPalette) private var palette
    public let label: String
    public let bucket: UIQuotaBucketSnapshot
    public let nowMs: Int64

    public init(label: String, bucket: UIQuotaBucketSnapshot, nowMs: Int64) {
        self.label = label
        self.bucket = bucket
        self.nowMs = nowMs
    }

    public var body: some View {
        let remainingPct = min(max(bucket.remainingPercent, 0), 100)
        let remainingFrac = CGFloat(remainingPct) / 100.0
        let isHealthy = remainingPct > 35
        let barColor: Color = {
            if remainingPct <= 15 { return palette.error }
            if remainingPct <= 35 { return palette.warning }
            return palette.accent
        }()

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("剩余 ")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textMuted)
                    Text("\(remainingPct)%")
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .foregroundStyle(barColor)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.quotaTrack)
                    if remainingFrac > 0 {
                        Capsule()
                            .fill(
                                isHealthy
                                    ? AnyShapeStyle(palette.healthyQuotaGradient)
                                    : AnyShapeStyle(barColor)
                            )
                            .frame(width: max(6, geo.size.width * remainingFrac))
                    }
                }
            }
            .frame(height: 9)

            HStack {
                Text(ClawDisplayHelpers.formatResetCountdown(resetAt: bucket.resetAt, nowMs: nowMs))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                Spacer()
                Text("已用 \(bucket.usedPercent)%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
            }
        }
    }
}
