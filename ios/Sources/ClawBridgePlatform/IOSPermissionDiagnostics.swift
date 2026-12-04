import Foundation
import Combine

#if canImport(UserNotifications)
import UserNotifications
#endif

#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// MARK: - iOS System Permission States (P6 & P7)

public enum NotificationPermissionState: String, Codable, Sendable, Equatable {
    case authorized
    case provisional
    case denied
    case notDetermined

    public var displayLabel: String {
        switch self {
        case .authorized: return "已开启（允许锁屏与横幅提醒）"
        case .provisional: return "静默临时授权（建议在设置中开启横幅提醒）"
        case .denied: return "已关闭（无法接收审批与任务完成锁屏推送）"
        case .notDetermined: return "尚未授权（点击请求通知权限）"
        }
    }

    public var isHealthy: Bool {
        self == .authorized
    }
}

public enum LocalNetworkPermissionState: String, Codable, Sendable, Equatable {
    case granted
    case deniedOrRestricted
    case notTriggeredYet

    public var displayLabel: String {
        switch self {
        case .granted:
            return "已允许（支持同一 Wi-Fi 局域网广播发现与直连）"
        case .deniedOrRestricted:
            return "已拒绝或受限（请在系统设置开启「本地网络」，或在首页手动输入电脑 IP 直连）"
        case .notTriggeredYet:
            return "待首次内网扫描触发授权（亦支持免组播权限直接输入电脑局域网 IP 直连）"
        }
    }
}

public enum BiometricCapabilityState: Codable, Sendable, Equatable {
    case readyWithPinBaseline(biometryLabel: String)
    case blockedMissingPinBaseline
    case disabledByUserPreference
    case deniedOrNotEnrolled(reason: String)

    public var displayLabel: String {
        switch self {
        case let .readyWithPinBaseline(label):
            return "\(label) 已就绪（建立在已配置安全 PIN 底线之上）"
        case .blockedMissingPinBaseline:
            return "需先设置 4–6 位安全 PIN（未设 PIN 时严禁仅凭生物识别放行高风险审批）"
        case .disabledByUserPreference:
            return "已在应用内关闭（当前使用安全 PIN 键盘审批）"
        case let .deniedOrNotEnrolled(reason):
            return "不可用：\(reason)（自动回退至安全 PIN 键盘验证）"
        }
    }

    public var canPerformBiometricUnlock: Bool {
        if case .readyWithPinBaseline = self { return true }
        return false
    }
}

public enum BackgroundRefreshState: String, Codable, Sendable, Equatable {
    case available
    case denied
    case restricted

    public var displayLabel: String {
        switch self {
        case .available:
            return "已开启（支持 BGTask 后台拉取中继 200 条离线通知队列）"
        case .denied:
            return "已关闭（后台静默期间无法定时拉取通知，切回前台将在 <100ms 内全量同步）"
        case .restricted:
            return "受系统低电量模式或家长控制限制（切回前台自动秒连同步）"
        }
    }
}

public struct IOSPermissionSnapshot: Codable, Sendable, Equatable {
    public let notificationState: NotificationPermissionState
    public let lockScreenNotificationEnabled: Bool
    public let timeSensitiveNotificationEnabled: Bool
    public let localNetworkState: LocalNetworkPermissionState
    public let biometricState: BiometricCapabilityState
    public let backgroundRefreshState: BackgroundRefreshState
    public let checkedAtMs: Int64

    public init(
        notificationState: NotificationPermissionState = .notDetermined,
        lockScreenNotificationEnabled: Bool = false,
        timeSensitiveNotificationEnabled: Bool = false,
        localNetworkState: LocalNetworkPermissionState = .notTriggeredYet,
        biometricState: BiometricCapabilityState = .blockedMissingPinBaseline,
        backgroundRefreshState: BackgroundRefreshState = .available,
        checkedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.notificationState = notificationState
        self.lockScreenNotificationEnabled = lockScreenNotificationEnabled
        self.timeSensitiveNotificationEnabled = timeSensitiveNotificationEnabled
        self.localNetworkState = localNetworkState
        self.biometricState = biometricState
        self.backgroundRefreshState = backgroundRefreshState
        self.checkedAtMs = checkedAtMs
    }

    public var notificationHealthy: Bool { notificationState.isHealthy }
    public var localNetworkHealthy: Bool { localNetworkState != .deniedOrRestricted }
    public var biometricHealthy: Bool { biometricState.canPerformBiometricUnlock }
    public var backgroundRefreshHealthy: Bool { backgroundRefreshState == .available }
}

// MARK: - P1~P7 Platform Restriction Transparency Catalog (Zero Silent Skipping!)

public enum PlatformFeasibilityTier: String, Codable, Sendable, Equatable {
    case nativeAndEnhanced = "原生可行 + iOS 增强替代"
    case requiresOfficialAlternative = "需正规替代方案"
    case platformProhibitedWithAlternative = "平台禁止 → 已提供合规替代"
}

public struct PlatformRestrictionItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let androidOriginalMechanism: String
    public let feasibilityTier: PlatformFeasibilityTier
    public let restrictionReason: String
    public let iosReplacementSummary: String

    public init(
        id: String,
        androidOriginalMechanism: String,
        feasibilityTier: PlatformFeasibilityTier,
        restrictionReason: String,
        iosReplacementSummary: String
    ) {
        self.id = id
        self.androidOriginalMechanism = androidOriginalMechanism
        self.feasibilityTier = feasibilityTier
        self.restrictionReason = restrictionReason
        self.iosReplacementSummary = iosReplacementSummary
    }
}

public enum PlatformRestrictionCatalog {
    public static let allItems: [PlatformRestrictionItem] = [
        PlatformRestrictionItem(
            id: "P1",
            androidOriginalMechanism: "RelayForegroundService 常驻前台服务维持数小时后台长连接与常驻状态栏通知",
            feasibilityTier: .requiresOfficialAlternative,
            restrictionReason: "iOS 禁止普通工具类 App 常驻无限后台 Socket 与不可划除前台通知（滥用无声音乐/后台定位违反 App Store 审核指南 2.5.4）。",
            iosReplacementSummary: "退后台申请 beginBackgroundTask(~25–30s) 排空在途分片/审批回执 + BGAppRefreshTask / BGProcessingTask 定时拉取中继 200 条 FIFO 离线队列 + 切回前台 <100ms 探活秒连与只读同步 + ClawBridgeWidgetExtension（accessoryRectangular 锁屏小组件与 systemSmall/systemMedium 桌面小组件只读展示连接态、待审批角标及四池配额，点击跳 clawbridge://approvals 进 App 验 PIN）。"
        ),
        PlatformRestrictionItem(
            id: "P2",
            androidOriginalMechanism: "AlarmManager.setAndAllowWhileIdle 每 3.5 分钟精确 Doze 唤醒 + RECEIVE_BOOT_COMPLETED 开机自启",
            feasibilityTier: .platformProhibitedWithAlternative,
            restrictionReason: "iOS 无第三方进程分钟级精确后台闹钟唤醒 API，且禁止普通应用注册系统重启后静默拉起后台常驻进程广播。",
            iosReplacementSummary: "由 BGTaskScheduler 系统智能调度刷新 + 中继服务端 200 条离线事件持久化缓冲 + 切回前台即时全量同步组合替代，配合 seen_notify_ids(500) 确保零丢信、零重复。"
        ),
        PlatformRestrictionItem(
            id: "P3",
            androidOriginalMechanism: "锁屏通知栏通过 BroadcastReceiver 后台静默直接发送低风险批准包",
            feasibilityTier: .requiresOfficialAlternative,
            restrictionReason: "iOS 本地通知无常驻后台 Socket 时需通过 UNUserNotificationCenterDelegate 动作分类按风险等级分别唤醒处理。",
            iosReplacementSummary: "注册 CLAWBRIDGE_APPROVAL_LOW（低风险后台短连发 pinVerified:false，拒绝进 App）与 CLAWBRIDGE_APPROVAL_HIGH（强制 .foreground + .authenticationRequired 唤起主 App 进入 PIN / 已设 PIN 前提下的 Face ID 审批，严禁通知栏免 PIN 放行）。"
        ),
        PlatformRestrictionItem(
            id: "P4",
            androidOriginalMechanism: "系统相册 / 文件管理器读取路径上传及跨应用分享投递",
            feasibilityTier: .nativeAndEnhanced,
            restrictionReason: "iOS 沙盒隔离外部应用目录，禁止直接遍历系统任意文件路径。",
            iosReplacementSummary: "App 内集成 PhotosPicker 与 .fileImporter（安全域 startAccessingSecurityScopedResource 流式 256KB 分片上传 ≤64MB），并新增 ClawBridgeShareExtension 支持从系统相册/Safari/备忘录/文件 App 一键分享至指定桌面会话。"
        ),
        PlatformRestrictionItem(
            id: "P5",
            androidOriginalMechanism: "下载 .apk 后调起 ACTION_MANAGE_UNKNOWN_APP_SOURCES 应用内直接安装",
            feasibilityTier: .platformProhibitedWithAlternative,
            restrictionReason: "iOS 系统安全模型严禁第三方 App 下载并直接安装可执行安装包（.apk / .ipa / .exe / .msi）。",
            iosReplacementSummary: "所有产物完整保存至本地沙盒（系统「文件」App 可见）；常规文档/图片/代码原生调用 QLPreviewController 预览；点击 .apk / .ipa 时显式弹窗说明平台限制并提供 UIActivityViewController 一键存储到文件或 AirDrop 导出。"
        ),
        PlatformRestrictionItem(
            id: "P6",
            androidOriginalMechanism: "设置页一键跳转「忽略电池优化白名单」与「小米 HyperOS 自启动管理」",
            feasibilityTier: .platformProhibitedWithAlternative,
            restrictionReason: "iOS 无应用级电池白名单开关与安卓厂商 ROM 自启动设置页。",
            iosReplacementSummary: "升级为「iOS 权限与快捷指令中心」：实时自检通知、本地网络、Face ID、后台刷新四项状态并支持一键跳转系统设置；内置 AppIntents 支持 Siri / 快捷指令 / Action Button 查询配额、查看待审批、向最近会话发快捷指令。"
        ),
        PlatformRestrictionItem(
            id: "P7",
            androidOriginalMechanism: "WifiManager.WifiLock + MulticastLock 局域网组播锁",
            feasibilityTier: .requiresOfficialAlternative,
            restrictionReason: "iOS 由系统接管 Wi-Fi 电源策略，局域网广播/发现受 NSLocalNetworkUsageDescription 本地网络权限管控。",
            iosReplacementSummary: "使用 NWConnection 绑定物理 .wifi/.wiredEthernet 接口直连已知 IP（无需受限组播 Entitlement 即可单播直连 :18791！）+ 子网 UDP 18792 广播发现；若本地网络权限被拒，自动引导手动输入电脑局域网 IP。"
        ),
    ]
}

// MARK: - Extension-Safe vs Main-App UIApplication Permission Bridge

public protocol IOSPermissionSystemBridging: Sendable {
    @MainActor func queryBackgroundRefreshState() -> BackgroundRefreshState
    @MainActor func openAppSystemSettings()
}

public struct ExtensionSafePermissionSystemBridge: IOSPermissionSystemBridging {
    public init() {}

    @MainActor
    public func queryBackgroundRefreshState() -> BackgroundRefreshState {
        .available
    }

    @MainActor
    public func openAppSystemSettings() {}
}

@available(iOSApplicationExtension, unavailable)
public struct MainAppPermissionSystemBridge: IOSPermissionSystemBridging {
    public init() {}

    @MainActor
    public func queryBackgroundRefreshState() -> BackgroundRefreshState {
        #if canImport(UIKit) && os(iOS)
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: return .available
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .available
        }
        #else
        return .available
        #endif
    }

    @MainActor
    public func openAppSystemSettings() {
        #if canImport(UIKit) && os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        #endif
    }
}

// MARK: - IOSPermissionDiagnostics Observable Service

@MainActor
public final class IOSPermissionDiagnostics: ObservableObject {
    @Published public private(set) var snapshot: IOSPermissionSnapshot
    private let sharedContainer: AppGroupSharedContainer
    private let systemBridge: IOSPermissionSystemBridging
    private var lastObservedLanResult: LocalNetworkPermissionState = .notTriggeredYet

    /// Extension-safe & unit-testable designated initializer.
    public init(
        sharedContainer: AppGroupSharedContainer,
        systemBridge: IOSPermissionSystemBridging
    ) {
        self.sharedContainer = sharedContainer
        self.systemBridge = systemBridge
        self.snapshot = IOSPermissionSnapshot()
    }

    /// Main-App convenience initializer wiring real `UIApplication.shared` hooks.
    @available(iOSApplicationExtension, unavailable)
    public convenience init(sharedContainer: AppGroupSharedContainer = .shared) {
        self.init(sharedContainer: sharedContainer, systemBridge: MainAppPermissionSystemBridge())
    }

    public func recordLanProbeOutcome(succeeded: Bool, policyDenied: Bool) {
        if succeeded {
            lastObservedLanResult = .granted
        } else if policyDenied {
            lastObservedLanResult = .deniedOrRestricted
        }
    }

    /// Evaluates biometric readiness strictly obeying the Iron Rule:
    /// `hasPinConfigured == false` MUST ALWAYS return `.blockedMissingPinBaseline`.
    nonisolated public static func evaluateBiometricState(
        hasPinConfigured: Bool,
        biometricPreferenceEnabled: Bool,
        systemBiometryAvailable: Bool,
        biometryLabel: String,
        unavailableReason: String?
    ) -> BiometricCapabilityState {
        guard hasPinConfigured else {
            return .blockedMissingPinBaseline
        }
        guard biometricPreferenceEnabled else {
            return .disabledByUserPreference
        }
        guard systemBiometryAvailable else {
            return .deniedOrNotEnrolled(reason: unavailableReason ?? "设备未录入或已禁用生物识别")
        }
        return .readyWithPinBaseline(biometryLabel: biometryLabel)
    }

    public func refresh(hasPinConfigured: Bool? = nil, lastLanProbeDenied: Bool? = nil) async {
        let prefs = sharedContainer.loadNotificationPreferences()
        let effectiveHasPin = hasPinConfigured ?? prefs.hasPinConfigured
        if let hasPinConfigured {
            sharedContainer.syncHasPinSummary(hasPinConfigured)
        }
        if let lastLanProbeDenied {
            lastObservedLanResult = lastLanProbeDenied ? .deniedOrRestricted : .granted
        }

        let (notifState, lockEnabled, timeSensitive) = await Self.queryNotificationSettings()
        let bioState = Self.querySystemBiometricState(
            hasPinConfigured: effectiveHasPin,
            biometricPreferenceEnabled: prefs.biometricUnlockEnabled
        )
        let bgState = systemBridge.queryBackgroundRefreshState()

        self.snapshot = IOSPermissionSnapshot(
            notificationState: notifState,
            lockScreenNotificationEnabled: lockEnabled,
            timeSensitiveNotificationEnabled: timeSensitive,
            localNetworkState: lastObservedLanResult,
            biometricState: bioState,
            backgroundRefreshState: bgState
        )
    }

    private static var hasHostAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    @discardableResult
    public func requestNotificationAuthorization() async -> Bool {
        #if canImport(UserNotifications)
        guard Self.hasHostAppBundle else {
            await refresh()
            return false
        }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            await refresh()
            return granted
        } catch {
            await refresh()
            return false
        }
        #else
        return false
        #endif
    }

    public func openSystemSettings() {
        systemBridge.openAppSystemSettings()
    }

    private static func queryNotificationSettings() async -> (NotificationPermissionState, Bool, Bool) {
        #if canImport(UserNotifications)
        guard hasHostAppBundle else {
            return (.notDetermined, false, false)
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let state: NotificationPermissionState
        switch settings.authorizationStatus {
        case .authorized, .ephemeral:
            state = .authorized
        case .provisional:
            state = .provisional
        case .denied:
            state = .denied
        case .notDetermined:
            state = .notDetermined
        @unknown default:
            state = .notDetermined
        }
        let lockEnabled = (settings.lockScreenSetting == .enabled)
        let timeSensitive: Bool
        if #available(iOS 15.0, macOS 12.0, *) {
            timeSensitive = (settings.timeSensitiveSetting == .enabled)
        } else {
            timeSensitive = (state == .authorized)
        }
        return (state, lockEnabled, timeSensitive)
        #else
        return (.notDetermined, false, false)
        #endif
    }

    private static func querySystemBiometricState(
        hasPinConfigured: Bool,
        biometricPreferenceEnabled: Bool
    ) -> BiometricCapabilityState {
        guard hasPinConfigured else {
            return .blockedMissingPinBaseline
        }
        guard biometricPreferenceEnabled else {
            return .disabledByUserPreference
        }

        #if canImport(LocalAuthentication)
        let context = LAContext()
        var authError: NSError?
        let canEval = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        let label: String = {
            switch context.biometryType {
            case .faceID: return "Face ID"
            case .touchID: return "Touch ID"
            default: return "生物识别"
            }
        }()
        return evaluateBiometricState(
            hasPinConfigured: hasPinConfigured,
            biometricPreferenceEnabled: biometricPreferenceEnabled,
            systemBiometryAvailable: canEval,
            biometryLabel: label,
            unavailableReason: authError?.localizedDescription
        )
        #else
        return evaluateBiometricState(
            hasPinConfigured: hasPinConfigured,
            biometricPreferenceEnabled: biometricPreferenceEnabled,
            systemBiometryAvailable: false,
            biometryLabel: "Face ID",
            unavailableReason: "当前运行环境不支持生物识别硬件"
        )
        #endif
    }
}
