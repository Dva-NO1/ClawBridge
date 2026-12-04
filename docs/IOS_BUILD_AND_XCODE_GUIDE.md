# ClawBridge iOS 版编译、签名与真机部署指南

> **适用工程目录**：`ios/`  
> **对齐基线版本**：`v2.3.2`（Protocol v1，与 Android `v2.3.2`、Windows 桌面桥 `v2.3.2` 及自建 WSS 中继 `v1` 100% 协议互通）  
> **最低系统要求**：iOS `16.0+`（真机或模拟器）/ macOS `13.0+`（运行 `swift test` 单元测试）

---

## 一、开发环境准备

| 工具 / 环境 | 推荐版本 | 安装与检查命令 |
| :--- | :--- | :--- |
| **macOS** | macOS 14 Sonoma / macOS 15 Sequoia | `sw_vers` |
| **Xcode** | Xcode 15.2+ 或 Xcode 16.x（内置 Swift 5.9+） | `xcodebuild -version` && `swift --version` |
| **XcodeGen** | `2.38+`（从 `ios/project.yml` 一键生成 `.xcodeproj`） | `brew install xcodegen && xcodegen --version` |
| **Node.js（可选）** | `v20+` / `v24+`（运行跨端协议审计与沙盒联调套件） | `node -v` |

---

## 二、工程架构与四大 Target 总览

`ios/` 采用 **Swift Package 模块化核心库 + XcodeGen 壳工程与系统扩展** 双层解耦架构：

### 2.1 六大核心 Swift 模块（定义于 `ios/Package.swift`）
1. **`ClawBridgeProtocol`（模块 A）**：Protocol v1 统一信封、全部 51 个 Wire 消息类型编解码、URL/LAN/项目名纯函数校验器。
2. **`ClawBridgeSecurity`（模块 D）**：Keychain 物理隔离凭证库（WAN `deviceToken` vs LAN `lanToken`）、`SHA-256(saltHex:pin)` 强制安全 PIN 底线、`LocalAuthentication` Face ID / Touch ID（严格前置校验 `hasPin == true`）、500 条审批幂等表与本地脱敏日志器。
3. **`ClawBridgeNet`（模块 B）**：外网 WSS 中继（支持裸公网 IPv4 自签 TLS、`25s` 心跳、指数退避）+ 内网直连（`/healthz` 快连 + UDP `18792` 广播发现 + 物理 Wi-Fi/有线网卡绑定 + `15s` 心跳）+ 智能随网切换状态机 + 断线零重放写帧恢复账本。
4. **`ClawBridgeCore`（模块 C）**：四池配额聚合、三大引擎（`antigravity`/`codex`/`dsh`）会话搜索分组筛选、45s 乐观气泡保护、双层秒开缓存、草稿与阅读位置记忆、实时 TPS/花费指标、`256 KB` Base64 双向分片传输（上限 `64 MB`）。
5. **`ClawBridgePlatform`（模块 F）**：App Group 共享容器与跨进程文件锁、`BGTaskCoordinator`、分级交互通知协调器、QuickLook 与 `.apk` 显式拦截导出器、Siri `AppIntents`、iOS 四项权限实时诊断器与小组件数据构建器。
6. **`ClawBridgeUI`（模块 E）**：全量原生 SwiftUI 页面、深浅色 + 10 套精选预设 + 6 大板块 2D HSV 取色器。

### 2.2 四个应用与系统扩展 Target（`ios/App/` & `ios/Extensions/`）

| Target 名称 | 默认 Bundle Identifier | 源码与配置目录 | 核心职责 |
| :--- | :--- | :--- | :--- |
| **`ClawBridgeApp`** | `com.clawbridge.mobile` | `ios/App/` | 主应用入口、双模长连接、安全 PIN + Face ID 审批弹窗、全功能交互 |
| **`ClawBridgeNotificationServiceExtension`** | `com.clawbridge.mobile.notification-service` | `ios/Extensions/ClawBridgeNotificationServiceExtension/` | 富通知引擎徽章格式化、Fail-Closed 高风险分类绑定、共享 DND 与 `seen_notify_ids` 去重 |
| **`ClawBridgeShareExtension`** | `com.clawbridge.mobile.share-extension` | `ios/Extensions/ClawBridgeShareExtension/` | 从系统相册/Safari/备忘录/「文件」App 流式暂存图片与文档至 App Group 并唤起主 App 分片上传 |
| **`ClawBridgeWidgetExtension`** | `com.clawbridge.mobile.widget-extension` | `ios/Extensions/ClawBridgeWidgetExtension/` | 锁屏 `accessoryRectangular` 与主屏 `systemSmall`/`systemMedium` 只读守护看板（点击跳 `clawbridge://approvals` 进 App 验 PIN） |

---

## 三、打开工程与编译测试的两种标准方式

### 方式 A：纯 Swift Package 模式（极速跑通全部单元测试）

无需 iOS 真机或签名证书，直接在 macOS 终端运行全套模块单测或用 Xcode 打开 `Package.swift`：

```bash
cd ios

# 编译全部 6 个核心模块并运行全部 5 个 XCTest 测试套件
swift test

# 按需单独运行指定模块测试套件
swift test --filter ClawBridgeProtocolTests
swift test --filter ClawBridgeSecurityTests
swift test --filter ClawBridgeNetTests
swift test --filter ClawBridgeCoreTests
swift test --filter ClawBridgePlatformTests

# 或直接在 Xcode 中打开 Swift Package 进行模块级断点调试
open Package.swift
```

### 方式 B：生成完整 Xcode 工程（编译主 App + 三大系统扩展并安装真机）

1. 在 `ios/` 目录下执行 `xcodegen` 生成 `ClawBridge.xcodeproj`：
   ```bash
   cd ios
   xcodegen generate
   open ClawBridge.xcodeproj
   ```
   > **提示**：若需将锁屏/桌面小组件 `ClawBridgeWidgetExtension` 一并嵌入打包，确认 `ios/project.yml` 的 `ClawBridgeApp.dependencies` 中包含 `- target: ClawBridgeWidgetExtension (embed: true)`，且三个扩展 Target 的 `entitlements.path` 分别指向各自目录下的 `.entitlements` 文件（已在 `ios/Extensions/*/*.entitlements` 预置就绪）。

2. 在 Xcode 顶部 Scheme 栏选择 **`ClawBridgeApp`**，目标设备选择任意 **iPhone 模拟器（iOS 16.0+）** 或已通过 USB / Wi-Fi 连接的 **真机 iPhone**，按 `Cmd + R` 即可编译运行。

---

## 四、Apple ID 签名、App Group 与 Capabilities 逐项配置指南

### 4.1 配置开发团队（Team）与唯一 Bundle ID 前缀

1. 在 Xcode 左侧导航栏选中顶层 **`ClawBridge`** 工程图标。
2. 依次选中以下 **4 个 Target**，进入 **Signing & Capabilities** 标签页，勾选 **Automatically manage signing**，并在 **Team** 下拉菜单中选择您的 Apple 开发者账号：
   - `ClawBridgeApp`
   - `ClawBridgeNotificationServiceExtension`
   - `ClawBridgeShareExtension`
   - `ClawBridgeWidgetExtension`
3. **个人免费 Apple ID（Personal Team）特别注意事项**：
   - Apple 全网要求真机 Bundle Identifier 全局唯一。若默认前缀 `com.clawbridge.mobile` 提示已被占用，请在 `ios/project.yml` 将替换为您专属的前缀（例如 `com.yourname.clawbridge`），保持三个扩展以主 App Bundle ID 为前缀：
     - 主 App：`com.yourname.clawbridge`
     - 通知扩展：`com.yourname.clawbridge.notification-service`
     - 分享扩展：`com.yourname.clawbridge.share-extension`
     - 小组件扩展：`com.yourname.clawbridge.widget-extension`
   - **免费账号与付费开发者计划（$99/年）能力差异**：
     - 付费 Apple Developer Program 账号可完整启用 `App Groups`、`Push Notifications`、`Time-Sensitive Notifications` 与 `Keychain Sharing`。
     - 若使用**免费个人 Apple ID** 真机签名且 Apple 限制创建 `App Groups`，可在 Xcode Signing 页暂时移除 `App Groups` 与 `Time-Sensitive Notifications` Capability：`AppGroupSharedContainer` 已内置安全回退逻辑，当检测不到系统 App Group 容器时会自动回退至主应用沙盒 `Application Support` 目录，保证主 App 连接、配对、会话、分片上传下载与 PIN/Face ID 审批 100% 正常运行。

### 4.2 四个 Target 的 Capabilities 与 Entitlements 核对清单

| Capability 能力项 | 主 App (`ClawBridgeApp`) | 通知扩展 (`NotificationService`) | 分享扩展 (`ShareExtension`) | 小组件扩展 (`WidgetExtension`) | 关键配置值与说明 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **App Groups** | 必配 | 必配 | 必配 | 必配 | 统一勾选 **`group.com.clawbridge.mobile`**（若改了自定义前缀，需同步修改 `AppGroupConstants.suiteName` 与 4 个 `.entitlements` 文件） |
| **Keychain Sharing** | 必配 | 不启用 | 不启用 | 不启用 | `$(AppIdentifierPrefix)com.clawbridge.mobile.shared`（安全 PIN 哈希/盐及内外网独立 Token 仅锁在主 App Keychain，严禁泄露给扩展） |
| **Background Modes** | 必配 | 不启用 | 不启用 | 不启用 | 仅勾选 **`Background fetch`**、**`Background processing`**、**`Remote notifications`** 三项（**严禁勾选 Audio / Location services**，确保符合 App Store 2.5.4） |
| **Push Notifications** | 可选推荐 | 不启用 | 不启用 | 不启用 | 配合自建 APNs 推送网关触发后台离线队列拉取与 `NotificationService` 富通知 |
| **Time-Sensitive Notifications** | 可选推荐 | 不启用 | 不启用 | 不启用 | 允许高优审批通知穿透系统摘要模式即时亮屏提醒（仍受应用内 DND 勿扰时段静音控制） |
| **Siri / App Intents** | 自动启用 | 不启用 | 不启用 | 不启用 | Swift 5.9 编译器自动扫描 `ClawBridgeShortcutsProvider` 导出三大快捷指令，无需手写 `.intentdefinition` |

---

## 五、Info.plist 关键权限与网络策略核验

生成工程后，请确认 `ios/App/Info.plist` 以下键值完整无误（已在仓库内配置完毕）：

1. **后台任务白名单（`BGTaskSchedulerPermittedIdentifiers`）**：
   - `com.clawbridge.mobile.refresh`（对应 `BGAppRefreshTask`）
   - `com.clawbridge.mobile.sync`（对应 `BGProcessingTask`）
2. **局域网明文 WebSocket 豁免（`NSAppTransportSecurity`）**：
   - `NSAllowsArbitraryLoads = false`（外网公网依然强制 `wss://` 加密连接，明文公网 `ws://` 在客户端本地直接阻断报错）
   - `NSAllowsLocalNetworking = true`（允许连接同一局域网电脑 `ws://<LAN_IP>:18791` 与 `http://<LAN_IP>:18791/healthz`）
3. **系统隐私弹窗文案**：
   - `NSLocalNetworkUsageDescription`：首次切到「内网直连」发送 UDP `18792` 广播探测时触发系统本地网络授权弹窗（**注**：即使无需申请受限的 `com.apple.developer.networking.multicast` 特殊权限，已知 IP 单播直连与手动输入局域网 IP 也可 100% 正常工作）。
   - `NSFaceIDUsageDescription`：在用户已设置 4–6 位安全 PIN 后，首次启用 Face ID 快捷审批时触发授权。
   - `NSPhotoLibraryUsageDescription` / `NSCameraUsageDescription`：会话详情页选图与拍照分片上传。
4. **「文件（Files）」App 目录暴露**：
   - `UIFileSharingEnabled = true` & `LSSupportsOpeningDocumentsInPlace = true`：所有下载产物保存在 `Documents/Downloads/ClawBridge/`，用户打开系统「文件 → 我的 iPhone → ClawBridge」即可直接查看或通过 AirDrop 导出。

---

## 六、真机首次联调、后台任务模拟与快捷指令验证步骤

### 6.1 连接与双通道独立配对
1. **外网中继模式（WAN Relay）**：
   - 打开「设置」页填入您的自建 WSS 中继地址（若填入裸公网 IPv4 如 `203.0.113.10:8443`，App 会自动识别并提示开启「信任自签 TLS 证书」）；
   - 在首页输入电脑端桌面桥控制台显示的 **6 位外网一次性配对码**（`deviceToken` 独立存入 Keychain）。
2. **内网直连模式（LAN Direct）**：
   - 手机与电脑连接同一 Wi-Fi，点击顶栏 ≥`56pt` 大开关切至「内网直连」，在弹出的本地网络权限提示中点「允许」；
   - 自动发现电脑主机名后输入 **6 位内网配对码**（`lanToken` 独立存入 Keychain，与外网来回切换永不互清凭证）；若公司访客 Wi-Fi 隔离了广播，可直接展开「手动输入电脑局域网 IP」填入 `192.168.x.x:18791` 单播直连。

### 6.2 高风险安全 PIN 与 Face ID 验证
1. 进入「设置 → 安全审批中心」，先设置 **4–6 位数字安全 PIN**（未设置 PIN 时，Face ID 开关呈锁定不可用状态，严防无底线生物识别放行）。
2. 开启「Face ID 快捷审批」后，在电脑端触发一条高风险命令（如脚本执行或删除目录）：
   - 锁屏收到 `CLAWBRIDGE_APPROVAL_HIGH` 通知，点击「进App输PIN批准」会自动要求系统解锁并拉起主 App 弹出 `ApprovalGateSheet`；
   - 验证 Face ID 通过正常放行，以及点「取消 Face ID」无缝回退至 4–6 位 PIN 键盘输入放行。

### 6.3 在 Xcode 真机调试器中强制触发 `BGTaskScheduler` 后台拉取
iOS 系统默认根据用户使用习惯动态调度 `BGAppRefreshTask`。在真机连接 Xcode 调试时，将 App 退至后台后暂停断点（Pause program execution），在底部 `(lldb)` 控制台输入以下命令即可立即模拟系统后台唤醒拉取中继 200 条离线队列：

```lldb
e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.clawbridge.mobile.refresh"]
```
恢复运行（Continue）后即可观察到 `BGTaskCoordinator` 短时建连冲刷离线 `event.notify` 并投递本地锁屏通知。

### 6.4 绑定 Siri 快捷指令、锁屏小组件与 iPhone 操作按钮（Action Button）
1. 真机运行一次 `ClawBridgeApp` 后，打开系统自带 **「快捷指令（Shortcuts）」App → 应用快捷指令 → ClawBridge**，即可看到自动注册的 3 个动作：
   - **查询 ClawBridge 剩余配额**
   - **查看待审批操作**
   - **向最近活跃会话发送快捷指令**
2. 在 iPhone 15 Pro / iPhone 16 系列的 **「设置 → 操作按钮（Action Button）→ 快捷指令」** 中可将其绑定为实体按键一键触发；长按锁屏界面点「自定 → 添加小组件」即可添加 **ClawBridge 守护看板** 实时查看桌面在线延迟与待审批数量。

---

## 七、免本地 Mac 获取无签名 `.ipa`（GitHub Actions 云端流水线 & 本地一键脚本）

如果您手头没有 macOS / Xcode 环境，或希望制作可通过 **AltStore / SideStore / Sideloadly / 自签工具** 直接自签安装的 `.ipa` 安装包，仓库已内置完整的自动化打包脚本与 GitHub Actions 流水线：

### 7.1 方式一：使用 GitHub Actions 云端自动构建无签名 `.ipa`（无需本地 Mac）

流水线文件位于 `.github/workflows/ios-unsigned-ipa.yml`，支持自动触发与手动一键触发：

1. **触发条件**：
   - **代码推送触发**：向仓库推送修改 `ios/**` 或 `.github/workflows/ios-unsigned-ipa.yml` 的提交 / PR 时自动运行；
   - **手动触发（`workflow_dispatch`）**：进入 GitHub 仓库页面 → 顶部 **Actions** 标签页 → 左侧选择 **`Build iOS Unsigned IPA`**（`ios-unsigned-ipa.yml`）→ 点击右侧 **Run workflow** 按钮即可立即启动云端 `macos-15` 构建。
2. **双阶段全自动校验与构建内容**：
   - **Job 1 (`protocol-and-static-audit`, `ubuntu-latest`)**：自动执行 `node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all`（跨端协议黄金向量与 Codable 契约校验）与 `node ios/Verification/E2EHarness/audit-ios-sources.mjs`（安全红线、扩展 `APPLICATION_EXTENSION_API_ONLY` 隔离及括号平衡校验）。
   - **Job 2 (`build-and-test-ios-unsigned-ipa`, `macos-15`)**：自动安装 `xcodegen` 生成工程 → 校验主 App 与三大扩展 `Info.plist` 关键键值及版本号一致性（`CFBundleShortVersionString = $(MARKETING_VERSION)`、`CFBundleVersion = $(CURRENT_PROJECT_VERSION)`）→ 在真实 iOS Simulator 上运行 `xcodebuild test` 执行全套 XCTest 单元测试 → 调用 `bash ios/scripts/build-unsigned-ipa.sh` 编译 `arm64` 真机 Release 包并封装无签名 `.ipa`。
3. **下载 `.ipa` 产物**：
   - 等待流水线全部变绿后，点进该次运行详情页底部的 **Artifacts** 区域，下载 **`ClawBridge-iOS-v2.3.2-unsigned-ipa`**，解压后即可获得：
     - `ClawBridge-iOS-v2.3.2-unsigned.ipa`
     - `ClawBridge-iOS-v2.3.2-unsigned.ipa.sha256`（SHA-256 完整性校验摘要）

### 7.2 方式二：在 macOS 本地一键构建无签名 `.ipa`

在配有 Xcode 15.2+ 与 `xcodegen` 的 Mac 终端直接运行：

```bash
bash ios/scripts/build-unsigned-ipa.sh
```

脚本会自动完成以下全流程：
1. 执行 `xcodegen generate` 生成最新 `ClawBridge.xcodeproj`（原样保留主 App 与三大扩展的 `Info.plist` 及 `.entitlements`）；
2. 调用 `xcodebuild build -scheme ClawBridgeApp -configuration Release -sdk iphoneos -destination "generic/platform=iOS"`（免证书参数 `CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" AD_HOC_CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=""`）；
3. 严格校验 `ClawBridge.app` 及内嵌 `PlugIns/` 下全部 3 个系统扩展（`ClawBridgeShareExtension.appex`、`ClawBridgeNotificationServiceExtension.appex`、`ClawBridgeWidgetExtension.appex`）均包含 `arm64` 真机二进制且 `CFBundleShortVersionString` / `CFBundleVersion` 与主包 100% 对齐；
4. 按标准 `Payload/ClawBridge.app` 目录结构打包输出至 `dist/ClawBridge-iOS-v2.3.2-unsigned.ipa` + `dist/ClawBridge-iOS-v2.3.2-unsigned.ipa.sha256`，并执行 `unzip -t` 归档完整性自检。

### 7.3 使用 AltStore / Sideloadly 自签安装到真机说明

- 将生成的 `ClawBridge-iOS-v2.3.2-unsigned.ipa` 拖入 Windows / macOS 上的 **Sideloadly** 或导入手机端 **AltStore / SideStore**，输入您的 Apple ID 即可自动重签名并安装至非越狱 iPhone / iPad。
- 主包与内嵌三大扩展的版本号（`2.3.2` / `20302`）已严格统一，彻底避免自签工具安装多扩展应用常见的 `MismatchedBundleVersion` 报错；即使使用个人免费 Apple ID 自签（无付费团队 App Group 权限），`AppGroupSharedContainer` 也会自动无缝回退至沙盒 `Application Support` 目录，保障主应用全部核心功能稳定可用。
