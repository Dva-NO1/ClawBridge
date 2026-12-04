import Foundation
import SwiftUI
import ClawBridgeProtocol
import ClawBridgeSecurity

/// Security Approval & PIN/Biometric Gate Sheet (`ApprovalGateSheet`).
///
/// Enforces the Non-Negotiable Security Iron Rules (Alignment Spec v1.1 §1.3 & §3.6):
/// 1. High-risk commands (`riskLevel == .high`) MUST be verified inside the App.
/// 2. 4–6 digit Security PIN (`SHA-256(saltHex:pin)`) is the mandatory baseline.
/// 3. When `hasPinConfigured == false`: Face ID / Touch ID is strictly hidden & disabled; user MUST set a 4–6 digit PIN first.
/// 4. When `hasPinConfigured == true`: Face ID / Touch ID is offered as an assisted shortcut (if enabled); on cancel/failure/lockout,
///    the sheet stays open and seamlessly falls back to the 4–6 digit numeric PIN keypad!
public struct ApprovalGateSheet: View {
    @Environment(\.clawPalette) private var palette
    public let gateState: UISecurityGateState
    public let onTriggerBiometric: () async -> Void
    public let onSubmitPin: (String) -> Void
    public let onConfirmSecondaryReject: () -> Void
    public let onDismiss: () -> Void

    @State private var pinInput: String = ""
    @State private var isEvaluatingBiometric: Bool = false
    @State private var didAutoPromptBiometric: Bool = false

    public init(
        gateState: UISecurityGateState,
        onTriggerBiometric: @escaping () async -> Void,
        onSubmitPin: @escaping (String) -> Void,
        onConfirmSecondaryReject: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.gateState = gateState
        self.onTriggerBiometric = onTriggerBiometric
        self.onSubmitPin = onSubmitPin
        self.onConfirmSecondaryReject = onConfirmSecondaryReject
        self.onDismiss = onDismiss
    }

    private var headerTitle: String {
        if case .confirmRejectSecondaryWithoutPin = gateState.purpose {
            return "二次确认：拒绝执行该操作"
        }
        if !gateState.hasPinConfigured {
            return "首次安全校验：请先设置安全 PIN"
        }
        switch gateState.purpose {
        case .highRiskApprove:
            return "高风险操作审批确认"
        case .confirmRejectWithPin:
            return "确认拒绝该操作"
        case .confirmRejectSecondaryWithoutPin:
            return "确认拒绝该操作"
        case .outgoingWriteGate(let title, _):
            return title
        }
    }

    private var headerSubtitle: String {
        switch gateState.purpose {
        case .highRiskApprove(_, let forcedByPinRequired):
            if !gateState.hasPinConfigured {
                return "高风险命令必须设置 4–6 位数字安全 PIN 作为强制底线（设置完成后方可启用 Face ID 快捷审批）："
            }
            if forcedByPinRequired {
                return "桌面桥返回 pin_required：请验证安全 PIN（或使用 Face ID）后批准执行："
            }
            return "请仔细核对下方即将执行的命令预览，完成身份验证后放行："
        case .confirmRejectWithPin:
            return "请输入 4–6 位安全 PIN（或使用生物识别）确认拒绝执行该操作："
        case .confirmRejectSecondaryWithoutPin:
            return "确认拒绝后桌面端将终止本次待执行请求："
        case .outgoingWriteGate(_, let subtitle):
            return gateState.hasPinConfigured
                ? subtitle
                : "您已开启发送前校验，请先设置 4–6 位数字安全 PIN："
        }
    }

    private var approvalContextItem: UIPendingApprovalItem? {
        switch gateState.purpose {
        case .highRiskApprove(let item, _),
             .confirmRejectWithPin(let item),
             .confirmRejectSecondaryWithoutPin(let item):
            return item
        case .outgoingWriteGate:
            return nil
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.error)
                    Text(headerTitle)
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

                Text(headerSubtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textSecondary)

                // Command Preview Box (when gating an approval item)
                if let item = approvalContextItem {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            ClawSourceBadge(source: item.source)
                            Text(item.project)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text(item.riskLevel == .high ? "高风险命令" : "待确认命令")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.error)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: ClawDimens.badgeRadius).fill(palette.errorBg))
                        }

                        if !item.title.isEmpty {
                            Text(item.title)
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.textSecondary)
                        }

                        if !item.commandPreview.isEmpty {
                            ScrollView(.vertical, showsIndicators: true) {
                                Text(item.commandPreview)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 110)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.surfaceCode))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border, lineWidth: 1))
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.errorBorder, lineWidth: 1))
                }

                // Secondary Reject Confirmation Mode (ONLY when hasPin == false & action == reject)
                if case .confirmRejectSecondaryWithoutPin = gateState.purpose {
                    HStack(spacing: 10) {
                        Button(action: onDismiss) {
                            Text("取消")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                                .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button(action: onConfirmSecondaryReject) {
                            Text("确认拒绝执行")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.error))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("btn_confirm_secondary_reject")
                    }
                } else {
                    // Biometric Shortcut Button — STRICTLY ONLY WHEN `hasPinConfigured && canUseBiometricsNow`!
                    if gateState.hasPinConfigured && gateState.canUseBiometricsNow {
                        Button {
                            Task {
                                isEvaluatingBiometric = true
                                await onTriggerBiometric()
                                isEvaluatingBiometric = false
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isEvaluatingBiometric {
                                    ProgressView().tint(palette.onAccent)
                                } else {
                                    Image(systemName: gateState.biometricKind.sfSymbolName)
                                        .font(.system(size: 17, weight: .semibold))
                                }
                                Text("使用 \(gateState.biometricKind.displayName) 快捷验证")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.accent))
                        }
                        .buttonStyle(.plain)
                        .disabled(isEvaluatingBiometric)
                        .accessibilityIdentifier("btn_biometric_unlock_gate")
                    }

                    if let hint = gateState.biometricFallbackHint, !hint.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.warning)
                            Text(hint)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.warning)
                        }
                    }

                    // Mandatory 4–6 Digit PIN Baseline Input & Tactile Numeric Keypad
                    VStack(spacing: 10) {
                        HStack {
                            Text(gateState.hasPinConfigured ? "输入 4–6 位安全 PIN" : "设置 4–6 位数字安全 PIN")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Text("\(pinInput.count) / 6 位")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textMuted)
                        }

                        // Masked PIN Indicator Dots
                        HStack(spacing: 12) {
                            ForEach(0..<6, id: \.self) { idx in
                                let filled = idx < pinInput.count
                                Circle()
                                    .fill(filled ? palette.primary : palette.surfaceElevated)
                                    .frame(width: 14, height: 14)
                                    .overlay(
                                        Circle().strokeBorder(
                                            filled ? palette.primary : palette.borderStrong,
                                            lineWidth: 1.5
                                        )
                                    )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.canvas))
                        .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                        .accessibilityIdentifier("pin_dots_display")

                        if gateState.lockoutRemainingSeconds > 0 {
                            Text("连续输错次数过多，请等待 \(gateState.lockoutRemainingSeconds) 秒后再试")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.error)
                        } else if let err = gateState.pinErrorMessage, !err.isEmpty {
                            Text(err)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.error)
                        }

                        // Built-in 4x3 Numeric PIN Pad
                        numericPinKeypad

                        HStack(spacing: 10) {
                            Button(action: onDismiss) {
                                Text("取消")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).fill(palette.surfaceElevated))
                                    .overlay(RoundedRectangle(cornerRadius: ClawDimens.nestedRadius).strokeBorder(palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            let canSubmit = (4...6).contains(pinInput.count) && gateState.lockoutRemainingSeconds <= 0
                            Button {
                                let submitted = pinInput
                                pinInput = ""
                                onSubmitPin(submitted)
                            } label: {
                                Text(gateState.hasPinConfigured ? "校验 PIN 并执行" : "保存 PIN 并执行")
                                    .font(.system(size: 13.5, weight: .semibold))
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
                            .accessibilityIdentifier("btn_submit_pin_gate")
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(palette.surface.ignoresSafeArea())
        .accessibilityIdentifier("approval_gate_sheet")
        .task(id: gateState.id) {
            if !didAutoPromptBiometric,
               gateState.hasPinConfigured,
               gateState.canUseBiometricsNow,
               gateState.biometricFallbackHint == nil {
                didAutoPromptBiometric = true
                isEvaluatingBiometric = true
                await onTriggerBiometric()
                isEvaluatingBiometric = false
            }
        }
    }

    private var numericPinKeypad: some View {
        let rows: [[String]] = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
            ["CLEAR", "0", "DEL"],
        ]
        return VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        Button {
                            handleKeypadTap(key)
                        } label: {
                            Group {
                                if key == "DEL" {
                                    Image(systemName: "delete.left.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                } else if key == "CLEAR" {
                                    Text("清空")
                                        .font(.system(size: 12, weight: .medium))
                                } else {
                                    Text(key)
                                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                }
                            }
                            .foregroundStyle(key == "CLEAR" ? palette.textMuted : palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(gateState.lockoutRemainingSeconds > 0)
                        .accessibilityIdentifier("pin_key_\(key)")
                    }
                }
            }
        }
    }

    private func handleKeypadTap(_ key: String) {
        switch key {
        case "CLEAR":
            pinInput = ""
        case "DEL":
            if !pinInput.isEmpty { pinInput.removeLast() }
        default:
            if pinInput.count < 6 {
                pinInput.append(key)
            }
        }
    }
}
