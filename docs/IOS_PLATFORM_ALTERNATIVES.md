# ClawBridge iOS 平台受限项与合规替代方案验收报告（P1 ~ P7 全量核定）

> **维护模块**：Module F (`mod-f-ext` — `ClawBridgePlatform` & `ios/Extensions/`)  
> **唯一基准口径**：`docs/IOS_PROTOCOL_AND_FEATURE_ALIGNMENT.md` 第 5.2 节（v1.1 双验收员签字核准版）  
> **对标安卓源码**：`RelayForegroundService.kt`、`NotificationCenter.kt`、`MainActivity.kt`、`LanTransport.kt`、`AndroidManifest.xml`  
> **合规红线声明**：
> 1. **零静默跳过**：凡受 iOS 沙盒、后台进程生命周期或系统安全模型限制无法照搬 Android API 的能力，均在本报告与 App 内「iOS 权限与平台替代项中心」显式说明原因并提供官方合规替代方案。
> 2. **严格遵守 App Store 审核指南 2.5.4**：严禁滥用无声音乐（`audio`）、后台常驻定位（`location`）或假 VoIP 等违规保活手段。
> 3. **严守连接与安全红线**：严禁使用第三方组网工具；不做远程桌面/画面流；不改动 `relay/` 服务端任何代码与配置；高风险审批（`riskLevel == "high"`）严禁在通知扩展、锁屏后台委托或快捷指令内免 PIN 放行，必须进入主 App 通过 **4–6 位安全 PIN（或已设 PIN 前提下的 Face ID / Touch ID）** 验证。

---

## 一、P1 ~ P7 全量对照与落地状态总表

| 编号 | Android 原有功能 / 权限 / 组件 | iOS 可行性分级 | iOS 平台受限原因 | iOS 正规替代实现组件与路径 | 实现状态 |
| :- | :--- | :--- | :--- | :--- | :---: |
| **P1** | `RelayForegroundService` (`FOREGROUND_SERVICE_SPECIAL_USE` + `PARTIAL_WAKE_LOCK`) 常驻前台服务维持数小时后台长连接与常驻状态栏守护通知 | **需正规替代方案** | iOS 禁止普通工具类应用在后台无限期维持常驻 WebSocket 及常驻状态栏通知，退后台数秒后套接字会被系统内核挂起回收；滥用无声音乐/定位保活违反 App Store 2.5.4 | 1) `BGTaskCoordinator` (`BGTaskCoordinator.swift`)：`beginBackgroundTask` (~25–30s 退后台排空收尾) + `BGAppRefreshTask` (`com.clawbridge.mobile.refresh`) + `BGProcessingTask` (`com.clawbridge.mobile.sync`) 短连拉取中继 200 条 FIFO 离线队列 + 切回前台 `<100ms` 秒连全量只读同步 + 可选 APNs `didReceiveRemoteNotification` 钩子；<br>2) **`ClawBridgeWidgetExtension`** (`ios/Extensions/ClawBridgeWidgetExtension/ClawBridgeStatusWidget.swift` + `WidgetStatusSummaryBuilder.swift`)：`accessoryRectangular` 锁屏小组件 + `systemSmall` / `systemMedium` 桌面小组件只读展示连接模式/延迟、待审批角标（点击仅跳 `clawbridge://approvals` 进 App 验 PIN，严禁免 PIN 放行）与四池剩余配额摘要 | 已实现 |
| **P2** | `KeepalivePulseReceiver` (`AlarmManager.setAndAllowWhileIdle` 每 3.5 分钟精确 Doze 唤醒) + `BootReceiver` (`RECEIVE_BOOT_COMPLETED` / `MY_PACKAGE_REPLACED` 开机自启) | **平台禁止 → 已提供合规替代** | iOS 无分钟级（3.5m）精确后台闹钟唤醒第三方网络进程的公开 API；且严禁第三方普通 App 监听系统重启广播（`BOOT_COMPLETED`）静默自启常驻后台进程 | `BGTaskCoordinator` + 中继服务端 `offlineQueue`（200 条 FIFO 持久化缓冲）+ App Group `seen_notify_ids.json`（500 条环形去重）+ 切回前台即时只读同步；设置页明确告知用户后台静默期间的离线缓冲与推送机制 | 已实现 |
| **P3** | `NotificationCenter.kt` + `NotificationActionReceiver` (`BroadcastReceiver` 锁屏点击低风险「批准」直接后台发包) | **需正规替代方案** | iOS 本地通知无常驻后台进程直接收广播，需通过 `UNNotificationCategory` + `UNUserNotificationCenterDelegate` 区分后台短暂唤醒与强制前台鉴权拉起 | `NotificationActionCoordinator` (`NotificationActionCoordinator.swift`) + `ClawBridgeNotificationServiceExtension` (`NotificationService.swift`)：低风险 `APPROVE_LOW` 后台短时建连发送未验 PIN 批准回执并落盘 `resolved_approval_ids` 防重；高风险（及缺失风险字段时 Fail-Closed 默认高风险）强制 `.foreground + .authenticationRequired` 拉起主 App 进入 PIN / Face ID 审批页 | 已实现 |
| **P4** | Android SAF / 相册选文件读取 `ContentResolver` 流上传与跨应用分享 | **原生可行 + iOS 增强替代** | iOS 应用沙盒严格隔离外部应用目录，不支持直接遍历文件系统路径 | App 内 `PhotosPicker` + `.fileImporter` + `SecurityScopedFileReader` (`startAccessingSecurityScopedResource`、`<=64 MB`、`256 KB` 流式分片上传) + 新增系统分享扩展 **`ClawBridgeShareExtension`** (`ShareViewController.swift` 写入 App Group `ShareInbox` 并通过 `clawbridge://share-enqueue` 唤起主 App 指定会话) | 已实现 |
| **P5** | 下载 `.apk` 后调起 `REQUEST_INSTALL_PACKAGES` / `ACTION_MANAGE_UNKNOWN_APP_SOURCES` 应用内直接安装 APK | **平台禁止 → 已提供显式引导与导出替代** | iOS 系统安全架构严禁任何第三方 App 在沙盒内下载并直接安装可执行包（`.apk` / `.ipa` / `.exe` / `.msi` / `.dmg`） | `ArtifactSystemExporter` (`ArtifactSystemExporter.swift`)：所有下载文件完整保存至 `Documents/Downloads/ClawBridge/`（配置 `UIFileSharingEnabled = YES` 暴露给系统「文件」App）；常规文档/图片/代码/PDF/ZIP 调用 `QLPreviewController` 原生预览；遇到 `.apk` / `.ipa` **绝不静默失败**，显式弹窗说明平台安全限制并提供 `UIActivityViewController` 一键「存储到文件」或 AirDrop 导出 | 已实现 |
| **P6** | 设置页一键跳转「忽略电池优化白名单 (`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`)」与「小米 HyperOS/MIUI 自启动管理 (`OP_AUTO_START`)」 | **平台禁止 → 已升级为 iOS 权限与快捷指令中心** | iOS 无应用级电池优化白名单开关，亦无安卓厂商 ROM 后台自启动管理 Activity | `IOSPermissionDiagnostics` (`IOSPermissionDiagnostics.swift`) 实时自检通知、本地网络、Face ID（强校验 `hasPin` 前置底线）、后台应用刷新四项权限并支持一键跳转 `UIApplication.openSettingsURLString`；搭配 **`ClawBridgeAppIntents`** (`ClawBridgeAppIntents.swift`) 提供 Siri / 快捷指令 / 锁屏组件 / Action Button 三大系统动作 | 已实现 |
| **P7** | `WifiManager.WifiLock` 低延迟锁 + `MulticastLock` (`CHANGE_WIFI_MULTICAST_STATE`) 局域网组播锁 | **需正规替代方案** | iOS 由内核统一调度 Wi-Fi 节能策略（无应用级 `WifiLock`），局域网广播发现受 iOS 本地网络隐私权限（`NSLocalNetworkUsageDescription`）管控 | 协同 `ClawBridgeNet` 使用 `NWConnection` 绑定物理 `.wifi` / `.wiredEthernet` 接口：已知 IP `/healthz` 与 `ws://<ip>:18791` 单播直连**无需申请受限 Multicast Entitlement**；子网 UDP `18792` 广播自动触发标准本地网络授权弹窗；若用户拒绝权限，`IOSPermissionDiagnostics` 与首页卡片清晰引导手动输入电脑局域网 IP 直连 | 已实现 |

---

## 二、逐项技术细节与安全/幂等保障说明

### 2.1 P1 & P2：后台生命周期、中继离线缓冲与 `RECEIVE_BOOT_COMPLETED` 受限说明

1. **为什么不能照搬 Android `RelayForegroundService`、`AlarmManager`（3.5 分钟 Doze 脉冲）与 `BootReceiver`（`RECEIVE_BOOT_COMPLETED`）**：
   - Android 允许通过 `foregroundServiceType="specialUse"` 常驻通知栏维持长连接，并通过 `AlarmManager.setAndAllowWhileIdle` 每 210 秒唤醒 CPU 探活、通过 `ACTION_BOOT_COMPLETED` 开机自启服务。
   - iOS 挂起后台应用后立即冻结用户态线程并回收非豁免 Socket，不存在第三方普通应用的 `BOOT_COMPLETED` 开机自启广播，也不存在每 3.5 分钟精确唤醒网络进程的后台闹钟。
2. **iOS 三层正规闭环**：
   - **退后台优雅收尾（`handleSceneDidEnterBackground`）**：申请 `UIApplication.beginBackgroundTask(withName: "ClawBridgePendingFlush")`（约 25 秒安全窗口），确保正在传输的 `upload.chunk` / `upload.complete` 或用户已确认的审批包发送完毕后再安全挂起连接，并通过线程安全单次结束器（`OnceTaskEnder`）保证 100% 调用 `endBackgroundTask`，彻底杜绝 `0x8badf00d` 看门狗崩溃。
   - **系统后台任务拉取（`BGAppRefreshTask` + `BGProcessingTask`）**：在 `Info.plist` 注册 `com.clawbridge.mobile.refresh` 与 `com.clawbridge.mobile.sync`。系统唤醒时建立短时连接，拉取现有阿里云中继 `relay/src/server.mjs` 原生支持的 **200 条 FIFO `offlineQueue`** 离线通知并刷新 App Group 配额/待审批快照（无需修改中继服务端任何代码）。
   - **回前台 `<100ms` 秒连与严格禁止重放写指令**：监听 `ScenePhase.active` 立即探活/重连，仅自动发送只读同步帧（`ping`, `client.mode`, `quota.get`, `session.list.get`, `model.list.get`, `approval.list.get`, `projects.config.get`, 当前打开会话 `session.open` & `metrics.get`），**严禁自动重放 `approval.respond`、`chat.send`、`quick.command`、`project.create`、`upload.complete` 等非幂等写指令**。同时预留标准 `handleRemoteNotification(userInfo:)` 钩子支持用户可选自建 APNs 推送网关。
   - **锁屏与桌面状态看板替代（`ClawBridgeWidgetExtension`）**：针对安卓 `RelayForegroundService.buildStatusNotification` 在状态栏/锁屏常驻显示「桌面在线 · XXms / 内网直连在线 / 待审批数量」的体验，提供原生 `WidgetKit` 小组件（支持锁屏 `accessoryRectangular` 及主屏 `systemSmall` / `systemMedium`）。小组件通过 App Group 只读读取 `connection_status_snapshot.json`、`pending_approvals_snapshot.json`（自动过滤 `resolved_approval_ids`）及 `quota_snapshot.json`，实时展示连接模式、待审批角标与 Codex/DSH/Gemini/Claude 四池额度；**点击小组件统一跳转 `clawbridge://approvals` 进入主 App，高风险审批必须在主 App 内完成安全 PIN（或已设 PIN 后的 Face ID）校验，绝不在小组件内免 PIN 执行**。

### 2.2 P3：分级锁屏通知动作、去重防抖与高风险 PIN 强制铁律

1. **高低风险严格物理隔离（`UNNotificationCategory`）**：
   - **`CLAWBRIDGE_APPROVAL_LOW`**（仅在 `riskLevel == "low"`、`approvalId` 非空且命令预览非空时启用）：
     - `APPROVE_LOW`（「批准」，`options: []`）：后台短暂唤醒 Delegate，先查 App Group `resolved_approval_ids.json`（500 条环形持久化）确认未处理后发送低风险批准请求（`pinVerified` 固定为 `false`）；若桌面桥返回 `code == "pin_required"`，绝不标已决，立即通过 `clawbridge://approval?...&risk=high&action=approve_pin` 升级拉起主 App 弹出 PIN 验证框。
     - `REJECT_OPEN`（「拒绝(进App)」，`options: [.foreground, .destructive]`）：进入主 App 二次确认后拒绝（1:1 对齐安卓 `NotificationCenter.kt:285`）。
   - **`CLAWBRIDGE_APPROVAL_HIGH`**（当 `riskLevel == "high"`，或字段缺失/未知/命令为空时 **Fail-Closed 强制归入此类**）：
     - `APPROVE_HIGH`（「进App输PIN批准」，`options: [.foreground, .authenticationRequired]`）
     - `REJECT_HIGH`（「进App拒绝」，`options: [.foreground, .authenticationRequired, .destructive]`）
     - **最高安全红线**：`NotificationServiceExtension` 与后台通知回调**绝不向桌面桥发送高风险批准帧**，点击通知本体或任一按钮均强制先解锁手机并进入主 App `ApprovalGateSheet`，由模块 D 校验 4–6 位安全 PIN（或 `hasPin == true` 前提下的 Face ID / Touch ID）。
2. **去重、保序与勿扰时段（1:1 对齐 Android `NotificationCenter.kt`）**：
   - **跨进程幂等**：主 App、后台刷新与 `NotificationServiceExtension` 共享 App Group `seen_notify_ids.json`（上限 500 条）与 `resolved_approval_ids.json`（上限 500 条），在杀后台、断网、Wi-Fi ↔ 5G 切网冲刷 WAN/LAN 双离线队列时保证 **0 重复通知、0 僵尸审批复活**。
   - **同会话完成防双响**：按 `source:sessionId` 实施 **15,000 ms（15s）`task.done` 冷却**，并内置本地会话状态流 `running/waiting_approval -> done` 的 **1.8s 防抖补发**（自动将代码块折叠为 `[代码块]`、截断 110 字符、标记 `AGY`/`Codex`/`DSH`）。
   - **勿扰时段（DND）**：默认时段精确对齐安卓 `23:30` ~ `07:00`（`DNDWindowEvaluator` 原生支持跨零点判断），命中勿扰窗口时自动置 `sound = nil` 且 `interruptionLevel = .passive` 静默投递。

### 2.3 P4：`ClawBridgeShareExtension` 跨应用分享与 `256 KB` 流式分片

- 用户在系统「照片」、Safari、「备忘录」或「文件」App 点击系统分享面板选择「发送到 ClawBridge」时，`ShareViewController` 读取 App Group `recent_sessions_snapshot.json` 展示最近桌面会话列表，支持切换「发送给会话」与「仅存电脑」模式并填写附言。
- 附件通过 `SharedStagingQueue.stageFileFromURL` 按 **`256 KB` 流式块**写入 `<AppGroup>/ShareInbox/<batchId>/`（严格校验非空且单文件 `<= 64 MB`，避免扩展一次性加载大文件触发 iOS 120MB 内存上限崩溃），随后通过 `clawbridge://share-enqueue?batchId=...` 唤起主 App 立即执行分片上传；即使部分宿主 App 限制直接跳转，主 App 切回前台时也会由 `BGTaskCoordinator.handleSceneDidBecomeActive()` 自动消费待发队列。

### 2.4 P5：产物 QuickLook 原生预览与 `.apk` / 可执行包禁止安装显式引导

- 所有分片下载完成的产物统一落盘至沙盒 `Documents/Downloads/ClawBridge/`，并在主工程 `Info.plist` 开启 `UIFileSharingEnabled = YES` 与 `LSSupportsOpeningDocumentsInPlace = YES`，用户在系统「文件（Files）→ 我的 iPhone → ClawBridge」中可直接访问。
- 对于 PDF、Office 文档、图片、Markdown、源代码、Diff、日志及 `.zip` 压缩包，直接调起 iOS 原生 `QLPreviewController`（支持双指缩放、目录翻页与系统分享）。
- 对于 `.apk`（`application/vnd.android.package-archive`）、`.ipa`、`.exe`、`.msi`、`.dmg` 等可执行安装包，`ArtifactSystemExporter.evaluateOpenDisposition` 返回 `.blockedExecutableInstall`，在界面显著展示中文平台受限提示（「iOS 系统安全策略禁止直接安装 Android 应用安装包（.apk）…」），并提供一键唤起 `UIActivityViewController` 存储到「文件」或通过 AirDrop 发送给安卓手机/Mac 电脑，**绝不静默吞掉点击事件**。

### 2.5 P6 & P7：iOS 权限诊断中心、Siri 快捷指令（`AppIntents`）与局域网权限兜底

1. **`IOSPermissionDiagnostics` 四项实时权限自检**：
   - 通知与锁屏/时效性提醒权限状态；
   - 本地网络（LAN 发现）探测授权状态与免组播权限手动 IP 直连引导；
   - Face ID / Touch ID 可用性（硬编码校验 `hasPinConfigured == true` 前置条件，未设 PIN 时明确显示「需先设置 4–6 位安全 PIN」）；
   - 系统「后台应用刷新」开关状态，以及一键跳转 `UIApplication.openSettingsURLString`。
2. **`ClawBridgeAppIntents` 三大系统快捷指令（支持 Siri 语音、快捷指令 App、锁屏小组件与 iPhone Action Button）**：
   - `QueryRemainingQuotaIntent`（「查询 ClawBridge 剩余配额」）：播报并展示 Codex、DSH（字符串余额与安全门状态）、Antigravity Gemini、Claude/GPT 四池剩余百分比与 `>15m` 缓存陈旧提示；
   - `ListPendingApprovalsIntent`（「查看待审批操作」）：只读汇总待确认审批项并区分风险等级，**绝不在快捷指令内免 PIN 批准高风险操作**；
   - `SendQuickCommandIntent`（「向最近活跃会话发送快捷指令」）：支持「继续执行下一步 (`continue`)」、「按计划开始开工 (`start_plan`)」、「先汇报当前进度 (`report_progress`)」；**严格执行 `requirePinForSend` 门控**——当用户开启「发送前强制输 PIN」时，拒绝后台静默发送并通过 `clawbridge://quick-command?...` 引导进入主 App 验证 PIN 后发送。

---

## 三、`Info.plist` 与 Entitlements 必配项核验表

| 配置文件 | 键名 | 配置值 / 用途 | 核验结果 |
| :--- | :--- | :--- | :---: |
| `ios/App/Info.plist` | `BGTaskSchedulerPermittedIdentifiers` | `["com.clawbridge.mobile.refresh", "com.clawbridge.mobile.sync"]` | 已配置 |
| `ios/App/Info.plist` | `UIBackgroundModes` | `["fetch", "processing", "remote-notification"]`（无违规保活项） | 已配置 |
| `ios/App/Info.plist` | `NSAppTransportSecurity -> NSAllowsLocalNetworking` | `true`（允许局域网 `ws://<lan_ip>:18791` 与 `/healthz`，外网仍强制 `wss://`） | 已配置 |
| `ios/App/Info.plist` | `NSLocalNetworkUsageDescription` | 说明同一 Wi-Fi UDP `18792` 广播发现与 `18791` 直连用途及手动 IP 兜底 | 已配置 |
| `ios/App/Info.plist` | `NSFaceIDUsageDescription` | 说明在已设置 4–6 位安全 PIN 前提下用于辅助解锁高风险审批 | 已配置 |
| `ios/App/Info.plist` | `UIFileSharingEnabled` & `LSSupportsOpeningDocumentsInPlace` | `true`（将下载产物目录直接暴露给系统「文件」App） | 已配置 |
| `ios/App/Info.plist` | `CFBundleURLSchemes` | `["clawbridge"]`（承载通知、分享扩展、快捷指令安全门控路由） | 已配置 |
| `ios/App/ClawBridgeApp.entitlements` | `com.apple.security.application-groups` | `["group.com.clawbridge.mobile"]`（主 App 与两大 Extension 共享快照及幂等表） | 已配置 |
| `ios/Extensions/ClawBridgeShareExtension/Info.plist` & `.entitlements` | `NSExtensionPointIdentifier` + `application-groups` | `com.apple.share-services` + `group.com.clawbridge.mobile`（支持图片/文件/网页 URL/文本跨进程流式暂存） | 已配置 |
| `ios/Extensions/ClawBridgeNotificationServiceExtension/Info.plist` & `.entitlements` | `NSExtensionPointIdentifier` + `application-groups` | `com.apple.usernotifications.service` + `group.com.clawbridge.mobile`（富通知格式化、Fail-Closed 风险分类与共享去重） | 已配置 |
| `ios/Extensions/ClawBridgeWidgetExtension/Info.plist` & `.entitlements` | `NSExtensionPointIdentifier` + `application-groups` | `com.apple.widgetkit-extension` + `group.com.clawbridge.mobile`（`accessoryRectangular` 锁屏与 `systemSmall`/`systemMedium` 桌面只读守护小组件） | 已配置 |

---

## 四、P1 ~ P7 源码实现、XCTest 单测用例与用户操作引导 1:1 闭环核查表

> 所有平台层单元测试均位于 `ios/Tests/ClawBridgePlatformTests/`（`ClawBridgePlatformTests.swift` + `ExtensionAndDeepLinkTortureTests.swift` 共 17 组测试方法），与源码实现及 App 内用户操作引导形成一一对应闭环：

| 编号 | 对应 Swift 源码文件 | 对应 `ClawBridgePlatformTests` 单测方法名 | App 内用户可见操作引导与兜底体验 |
| :- | :--- | :--- | :--- |
| **P1** | `ios/Sources/ClawBridgePlatform/BGTaskCoordinator.swift`<br>`ios/Sources/ClawBridgePlatform/WidgetStatusSummaryBuilder.swift`<br>`ios/Extensions/ClawBridgeWidgetExtension/ClawBridgeStatusWidget.swift` | `testBackgroundPullFlushes200OfflineEventsInStrictFifoOrderAndEndsDrainOnce`<br>`testBGTaskExpirationHandlerImmediatelyCancelsNetworkPullAndCompletesFalseExactlyOnce`<br>`testAutoRecoveryFrameWhitelistRejectsAllNonIdempotentWrites`<br>`testWidgetStatusSummaryBuilderReadOnlyRenderingAndApprovalsDeepLink` | 退后台自动完成约 25s 在途分片/回执排空（到期回调立即取消网络请求并单次完成任务防看门狗强杀）；用户可添加锁屏 `accessoryRectangular` 或桌面小组件随时查看连接状态与待批角标（点击跳 `clawbridge://approvals` 进 App 验 PIN），回到前台 `<100ms` 自动秒连同步 |
| **P2** | `ios/Sources/ClawBridgePlatform/BGTaskCoordinator.swift`<br>`ios/Sources/ClawBridgePlatform/AppGroupSharedContainer.swift` | `testIdempotencyRingBufferCapsAt500AndPersistsAcrossProcessReload`<br>`testCorruptedAppGroupJsonFilesSelfHealCleanlyWithoutCrashing`<br>`testConcurrentNotificationExtensionAndMainAppWritesToSeenNotifyIdsNeverLoseEntries` | 设置页「iOS 权限与快捷指令中心」明确说明 iOS 无 3.5m 后台闹钟与 `BOOT_COMPLETED` 开机自启，后台期间由阿里云中继缓存最多 200 条离线通知并通过 `BGTask` / 回前台按序去重同步 |
| **P3** | `ios/Sources/ClawBridgePlatform/NotificationActionCoordinator.swift`<br>`ios/Extensions/ClawBridgeNotificationServiceExtension/NotificationService.swift` | `testHighRiskAndMissingRiskNotificationsNeverExecuteInBackground`<br>`testLowRiskBackgroundApproveIdempotencyAndBridgePinRequiredEscalation`<br>`testApproveLowNetworkTimeoutFallsBackSafelyWithoutMarkingResolvedOrRemovingBanner`<br>`testTaskDone15sCooldownAndCrossMidnightDndWindow`<br>`testExactMinuteBoundariesForDefaultCrossMidnightDnd2330To0700`<br>`testDndMinuteBoundariesAndHighRiskApprovalRetentionDuringDnd`<br>`testAdversarialAndMalformedDeepLinkSanitizationNeverAutoApproves` | 低风险通知长按可点「批准」后台直接处理（若弱网 8s 超时保留通知横幅供进 App 重试）；高风险通知（及风险缺失项、伪造 `?risk=low&autoApprove=1` 攻击链接）均强制进主 App 验证 4–6 位 PIN 或已设 PIN 后的 Face ID；勿扰时段（`23:30~07:00`，与安卓 `curMin <= endMin` 闭区间 1:1 一致，`07:01` 恢复响铃）静音降级但完整保留锁屏横幅与待办队列 |
| **P4** | `ios/Sources/ClawBridgePlatform/ArtifactSystemExporter.swift` (`SecurityScopedFileReader`)<br>`ios/Sources/ClawBridgePlatform/AppGroupSharedContainer.swift` (`SharedStagingQueue`)<br>`ios/Extensions/ClawBridgeShareExtension/ShareViewController.swift` | `testShareStagingAnd256KBChunkStreaming`<br>`testMultiAttachmentBatchExceeding64MBIsRejectedCleanly` | 会话内点「发图片 / 传文件」选相册或 iCloud/本地文件，或在系统相册/Safari/备忘录/文件 App 点系统「分享 → 发送到 ClawBridge」选择目标会话与「发送给会话 / 仅存电脑」（超 64 MB 显式中文提示拦截） |
| **P5** | `ios/Sources/ClawBridgePlatform/ArtifactSystemExporter.swift` | `testArtifactExporterExplicitlyBlocksApkAndAllowsQuickLookForStandardDocs` | 常规文档/图片/代码/PDF/ZIP 下载后直接调起原生 QuickLook 缩放预览；点击 `.apk` / `.ipa` 等安装包时弹出明确中文说明「iOS 系统安全策略禁止直接安装…」，并一键拉起系统分享面板存至「文件」或 AirDrop 导出 |
| **P6** | `ios/Sources/ClawBridgePlatform/ClawBridgeAppIntents.swift`<br>`ios/Sources/ClawBridgePlatform/IOSPermissionDiagnostics.swift` | `testAppIntentsQuotaApprovalsAndRequirePinForSendGate`<br>`testBiometricStateStrictlyRequiresPinBaselineAndCatalogCoversAllSevenItems` | 设置页实时展示通知、本地网络、Face ID（未设 PIN 时明确提示需先设 PIN）、后台刷新四项状态并提供「前往系统设置」按钮；支持 Siri / 快捷指令 / Action Button 一键查四池配额、只读看待审批、发快捷指令（若开启 `requirePinForSend` 自动拉起主 App 验 PIN） |
| **P7** | `ios/Sources/ClawBridgePlatform/IOSPermissionDiagnostics.swift`<br>`ios/Sources/ClawBridgeNet/LANDirectTransport.swift`（协同模块 B） | `testBiometricStateStrictlyRequiresPinBaselineAndCatalogCoversAllSevenItems`（协同 `ClawBridgeNetTests` 局域网探测单测） | 首次切内网直连自动触发本地网络授权提示；若用户拒绝本地网络广播权限或处于隔离 Wi-Fi，首页与权限中心清晰引导手动输入电脑局域网 IP（如 `192.168.x.x:18791`）免组播权限单播直连，或一键切回外网中继 |
