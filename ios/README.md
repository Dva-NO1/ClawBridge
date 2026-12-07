# ClawBridge iOS 客户端（`ios/`）详细安装、配对与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ Android 手机端指南：[../android/README.md](../android/README.md) ｜ Windows 电脑端指南：[../bridge/README.md](../bridge/README.md) ｜ iOS 平台受限项与合规替代方案说明（P1–P7）：[../docs/IOS_PLATFORM_ALTERNATIVES.md](../docs/IOS_PLATFORM_ALTERNATIVES.md)

`ios/` 是基于 **Swift 5.9 + SwiftUI** 开发的原生 iOS / iPadOS 客户端（Bundle ID `com.clawbridge.mobile`，当前 App 版本 **`v2.3.5`** / Build `20305`，最低支持 **iOS 16.0+**；底层 `ClawBridgeProtocol` 已同步升级至 **Protocol v1 全量 55 种消息类型与 171 条跨端黄金测试向量**，搭配 `v2.3.7+` Windows 桌面桥可直接原生触发 `/swarm`、`/goal`、`$skill` 与 `@file` 结构化指令）。

装上它后，你可以在同一 Wi-Fi 下**免服务器 1ms 局域网直连**电脑，或出门用 **5G / 4G 流量经自建 VPS 中继**随时管理电脑上的 **Antigravity**、**Codex CLI** 与 **DSH（DeepSeek Harness）** 三大桌面客户端会话、新建项目、使用桌面同款 `/` `$` `@` 符号自动补全发提示词、双向传图/传文件、查看四池剩余配额，以及使用 **4–6 位安全 PIN + Face ID / Touch ID** 完成高风险命令审批。

---

## 1. 前置条件

### 1.1 普通用户直接安装使用
1. **苹果移动设备**：运行 **iOS 16.0 / iPadOS 16.0 及以上** 的 iPhone 或 iPad。
2. **Windows 电脑端已运行**：你的电脑已启动 **ClawBridge 桌面桥**（`bridge/` 目录下的 `ClawBridgeDesktop.exe`）。
3. **网络条件（二选一或同时具备）**：
   - **纯内网直连（0 服务器成本）**：iPhone 与 Windows 电脑连接在**同一个路由器 Wi-Fi**（或手机开启个人热点让电脑连接），电脑防火墙放行 `TCP 18791` 与 `UDP 18792`；
   - **跨网远程控制（5G / 异地 Wi-Fi）**：已在你自己的公网 VPS 上部署好轻量 WSS 中继服务（见仓库 `relay/` 目录）。
4. **IPA 安装工具（无 Mac 也能装）**：
   - 任意一台日常电脑（Windows 或 macOS）配合 **AltStore** / **SideStore** / **Sideloadly**，即可使用免费 Apple ID 或付费开发者账号将未签名 `.ipa` 侧载到 iPhone；
   - 如果你的设备系统版本支持 **TrollStore（巨魔商店）**，可直接导入未签名 `.ipa` 实现永久免签安装。

### 1.2 从源码自行编译（Mac 开发者）
- **macOS 14+** 与 **Xcode 15.2+**（内置 Swift 5.9 工具链与 iOS 16+ SDK）。
- **XcodeGen**（用于根据 `ios/project.yml` 自动生成 `ClawBridge.xcodeproj`，安装命令：`brew install xcodegen`）。
- *(可选，用于本地运行协议与静态安全审计)* **Node.js 24+** 与 **Python 3.11+**。

---

## 2. 核心功能一览（对齐 Android v2.3.5 + iOS 原生增强）

- **双模式通道与智能随网无感切换**：
  - **⚡ 内网直连（LAN Direct）**：同一 Wi-Fi 下通过 `UDP 18792` 自动广播发现电脑并直连 `ws://<局域网IP>:18791`（1~5ms 延迟、不经过任何外部服务器），支持记住上次 IP 快连与手动 IP 兜底。
  - **🌐 外网中继（WAN Relay）**：通过自建 VPS 轻量 `wss://`（TLS 1.2/1.3）中继远程连接，支持免域名公网 IPv4 自签 TLS 兼容与正规域名严格 CA 校验（外网严格禁止明文 `ws://`）。
  - **智能随网切换**：在 Wi-Fi / 有线网自动优先尝试内网直连（外部陌生 Wi-Fi 约 3 秒未发现电脑自动无感回退外网中继），切至 5G / 4G 移动网络立即自动切换至外网中继；单活 Socket 互斥与回前台 `<100ms` 秒连自愈。
- **三大桌面客户端统一管理 & 官方品牌图标**：
  - 原生矢量绘制三大桌面端官方标识：**Antigravity**（渐变悬浮拱门）、**Codex CLI**（OpenAI 六瓣花结）与 **DSH / DeepSeek Harness**（官方鲸鲨/鲸鱼轮廓图标）。
  - 会话页提供顶部紧凑三卡客户端筛选、实时关键词搜索、`时间 | 项目` 双视图切换、置顶会话，以及手机端直接自定义目录名在电脑新建 Project。
- **四池独立剩余配额看板**：
  - 独立可视化进度条展示 **Codex（OpenAI 5h / 7d 与免费重置券）**、**DSH（DeepSeek 账户余额 / 赠金与安全隔离门状态）**、**Antigravity Gemini（5h / 7d）** 与 **Antigravity Claude / GPT 附赠池（5h / 7d）**，附重置倒计时与超过 15 分钟陈旧缓存提醒。
- **桌面同款对话体验（`/` `$` `@` 符号补全 + 一键回到当前对话）**：
  - **符号自动弹窗补全**：在输入框行首或空格后键入 **`/`** 弹出内置命令（如 `/swarm`、`/goal`、`/plan` 等）、键入 **`$`** 弹出电脑已安装的 Skill 列表及说明、键入 **`@`** 弹出当前项目工作区文件相对路径；点选后自动补空格并保持键盘焦点，支持 `/swarm /goal $skill` 连续点选发送；内置离线缓存与一键手动刷新。
  - **一键回到当前对话（`回到当前对话`）**：浏览长项目说明或历史长对话向上滑动后，输入框上方自动浮现胶囊跳转按钮，轻点即可平滑滚回最新消息底部。
  - 支持会话内实时切换模型、可折叠性能指标条（TTFT、解码 TPS、Token 用量、上下文占比与花费预估）、草稿自动持久化、相册/文件 `256 KB` 流式分片上传（单批 ≤ 64 MB），以及下载产物 **QuickLook 原生预览** 与系统「文件（Files）」导出。
- **高安全审批中心（4–6 位 PIN 底线 + Face ID / Touch ID）**：
  - PIN 码以 **SHA-256 + 16 字节随机盐** 加密存入 **iOS Keychain**，内网 `lanToken` 与外网 `deviceToken` 物理隔离存储。
  - 严格遵循安全底线：**必须先设置 4–6 位安全 PIN 才可开启 Face ID / Touch ID 辅助审批**；生物识别取消或失败时无缝回退 PIN 键盘。所有高风险操作强制进入主 App 校验后才可放行，绝不免 PIN 后台批准。
- **三大 iOS 原生扩展 + Siri 快捷指令（`AppIntents`）**：
  - **Share Extension（「发送到 ClawBridge」）**：在系统相册、Safari、备忘录或「文件」App 点击系统分享即可直接选择目标桌面会话投递图片/文件/文本/网址。
  - **Widget Extension（锁屏与桌面小组件）**：支持锁屏条形组件（`accessoryRectangular`）与桌面小/中号组件，随时只读查看当前通道、延迟、待审批角标与四池剩余配额（点击跳转主 App 安全处理）。
  - **Notification Service Extension（富通知扩展）**：跨进程 500 条去重防双响、同会话完成 15 秒冷却、夜间免打扰（默认 `23:30 ~ 07:00`）、低风险通知长按直接批准、高风险通知强制解锁进主 App 验证 PIN。
  - **Siri / 快捷指令 / Action Button**：内置「查询 ClawBridge 剩余配额」「查看待审批操作」「向最近会话发送快捷指令」三大快捷指令。
- **个性化外观**：支持一键切换黑夜/白天模式、10 套精选主题预设，以及 **六大板块 2D HSV 取色器**（独立自定义背景、卡片、导航栏、主按钮、强调色与聊天气泡）。

---

## 3. 获取与安装步骤（无 Mac 侧载 / Mac 源码编译）

### 方式 A：通过 GitHub Actions 云端打包未签名 IPA + 侧载安装（无需 Mac，推荐普通用户）

本仓库内置了全自动 CI 工作流 [`.github/workflows/ios-unsigned-ipa.yml`](../.github/workflows/ios-unsigned-ipa.yml)，无需本地 Mac 即可在云端完成协议审计、静态安全审计、全量 iOS 模拟器单元测试，并生成未签名 Release `.ipa`（内含主 App + 3 个原生扩展）。

#### 第 1 步：获取未签名 `.ipa` 安装包
1. 将本仓库 Fork 到你自己的 GitHub 账号（或直接进入已启用 Actions 的仓库页面）。
2. 打开仓库顶部的 **Actions** 标签页，在左侧工作流列表选中 **`Build Unsigned iOS IPA`**。
3. 点击右侧 **Run workflow** 手动触发（或推送 `ios/` 改动自动触发），等待两个阶段全部变绿（约 8~15 分钟）：
   - `Protocol Vectors & Static Security Audit`（跨平台 55 类协议帧 / 171 条黄金向量校验 + 35 项静态安全与括号审计）
   - `Simulator XCTest (A-F) & Unsigned Release IPA`（6 组 SwiftPM 单元测试 + `arm64` Release IPA 打包与完整性校验）
4. 在本次构建页面底部的 **Artifacts** 区域下载 **`ClawBridge-iOS-v2.3.5-unsigned-ipa`**，解压后即可获得：
   - `ClawBridge-iOS-v2.3.5-unsigned.ipa`
   - `ClawBridge-iOS-v2.3.5-unsigned.ipa.sha256`（可用于校验文件完整性）

#### 第 2 步：选择一种侧载工具安装到 iPhone / iPad

| 安装工具 | 适用系统 / 条件 | 签名有效期与扩展保留说明 | 安装步骤简述 |
| :--- | :--- | :--- | :--- |
| **AltStore** | Windows / macOS 电脑 + 免费或付费 Apple ID | 免费账号 7 天自动通过同 Wi-Fi 后台续签；免费账号受 3 个 App ID 限制（见下方提示） | 在电脑安装 AltServer 并为 iPhone 装好 AltStore → 将 `.ipa` 传至 iPhone「文件」App → 在 AltStore「My Apps」点左上角 `+` 选择该 `.ipa` 安装。 |
| **SideStore** | 首次需电脑配对，之后**纯手机端无线续签** | 同 AltStore，但无需开电脑即可在手机上随时一键续签 | 首次用电脑安装 SideStore 并导入配对文件 → 手机端打开 SideStore 点 `+` 导入 `.ipa` 安装。 |
| **Sideloadly** | Windows / macOS 电脑 + 数据线（或 Wi-Fi） | 免费账号 7 天（支持自动续签守护）；付费账号 1 年且可完整保留全部 3 个扩展 | 电脑打开 Sideloadly → 拖入 `ClawBridge-iOS-v2.3.5-unsigned.ipa` → 填入 Apple ID 点击 **Start** 等待签装完成。 |
| **TrollStore（巨魔商店）** | 仅限支持 TrollStore 的特定 iOS 版本（如 iOS 14.0–16.6.1 / 17.0 部分版本） | **永久免签、永不过期**，无需 Apple ID 限制，完整保留全部 3 个扩展与 App Group | 将 `.ipa` 传至 iPhone → 分享至 TrollStore 一键永久安装。 |

> **⚠️ 首次侧载必看（两个关键系统设置与免费 Apple ID 说明）**：
> 1. **信任证书与开启开发者模式**（AltStore / SideStore / Sideloadly 安装后）：
>    - 前往 iPhone **设置 → 通用 → VPN 与设备管理**，点击你的 Apple ID 开发者条目选择 **「信任」**；
>    - iOS 16+ 首次侧载需在 **设置 → 隐私与安全性 → 开发者模式** 中开启并按提示重启一次设备。
> 2. **免费 Apple ID 的「最多 3 个 App ID」限制**：
>    - 本 IPA 包含 `1` 个主 App + `3` 个 App Extensions（共 `4` 个 Bundle ID）。Apple 免费个人账号限制同时仅允许注册 **3 个有效 App ID**。
>    - 如果 AltStore / SideStore / Sideloadly 提示 App ID 数量超限或询问是否移除扩展，请选择 **「Remove App Extensions（仅安装主 App）」**——主 App 的全部核心功能（双模连接、配额、三客户端、符号补全、PIN/Face ID 审批、聊天传文件）均可 **100% 正常使用**；若需同时使用锁屏小组件与系统分享扩展，可使用付费 Apple 开发者账号或 TrollStore 安装。

---

### 方式 B：在 Mac 上通过 Xcode 从源码自行编译（开发者）

#### B1. 安装工具并生成 Xcode 工程
```bash
git clone <你的仓库地址> ClawBridge
cd ClawBridge/ios

# 安装 XcodeGen（如未安装）
brew install xcodegen

# 生成 ClawBridge.xcodeproj（严格保留磁盘上的 4 份 Info.plist 与 .entitlements）
xcodegen generate --spec project.yml
open ClawBridge.xcodeproj
```

在 Xcode 中：
1. 在左侧项目导航选中 `ClawBridge` 工程，分别检查 **`ClawBridgeApp`** 以及 3 个 Extension Target 的 **Signing & Capabilities**；
2. 选择你自己的 **Team**，并将 Bundle Identifier 与 App Group（`group.com.clawbridge.mobile`）按你的开发者账号规范调整为唯一标识（个人开发测试可仅先构建 `ClawBridgeApp`）；
3. 用数据线连接 iPhone，顶部选择真机设备，按 **`⌘R`** 编译安装运行。

#### B2. 命令行一键打包未签名 Release `.ipa`
```bash
# 在仓库根目录执行（默认输出 v2.3.5）
bash ios/scripts/build-unsigned-ipa.sh

# 产物路径：
#   dist/ClawBridge-iOS-v2.3.5-unsigned.ipa
#   dist/ClawBridge-iOS-v2.3.5-unsigned.ipa.sha256

# 可选：自定义版本标签
CLAWBRIDGE_IOS_VERSION=v2.3.5 bash ios/scripts/build-unsigned-ipa.sh
```
脚本会自动执行：检查 `xcodebuild` / `xcodegen` → 生成工程并校验 4 份 `Info.plist` / `.entitlements` 关键键 → 无签名编译 `Release` `iphoneos` 产物 → 校验主程序与 3 个嵌入式 `.appex` 均含 `arm64` 架构 → 打包 `.ipa` 并输出 SHA-256 校验值。

#### B3. 运行单元测试与跨平台协议审计
```bash
# 1. 在 macOS 上运行全部 6 组 SwiftPM XCTest（需可用 iPhone 模拟器）
cd ios
xcodebuild test \
  -scheme ClawBridgeIOS-Package \
  -destination "platform=iOS Simulator,name=iPhone 16" \
  CODE_SIGNING_ALLOWED=NO

# 2. 在仓库根目录运行跨平台协议向量校验（55 类消息 / 171 条向量）与 35 项静态安全审计（Windows / macOS / Linux 均可）
cd ..
npm ci --prefix bridge
PYTHONDONTWRITEBYTECODE=1 node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all
node ios/Verification/E2EHarness/audit-ios-sources.mjs --ci
```

---

## 4. 两种连接模式的设置与电脑配对步骤（手把手教程）

首次打开 ClawBridge 时，建议点击 **「允许」通知权限** 与 **「允许」本地网络权限**（分别用于任务完成提醒/审批通知，以及同一 Wi-Fi 下的局域网自动发现）。App 顶部常驻 **「内网直连」** 与 **「外网中继」** 双模式大开关，两套配对凭证分别独立加密存于 **iOS Keychain**，配好一次后永久记住且互不影响。

### 4.1 模式一：「内网直连」设置与配对（同一 Wi-Fi · 0 服务器 · 1ms 极速）

1. 确认 iPhone 与 Windows 电脑连在**同一个局域网 Wi-Fi** 下，且电脑上的 `ClawBridgeDesktop.exe` 已运行并放行防火墙 `TCP 18791` / `UDP 18792`。
2. 在 App 顶部双模式开关点击左侧 **「内网直连」**。
3. **定位电脑**：
   - **自动发现（默认）**：App 通过 `UDP 18792` 向局域网广播发现包，1~3 秒内首页卡片会自动显示已发现的电脑（例如 `已发现电脑：DESKTOP-XXX · 192.168.1.100:18791`）。
   - **手动输入 IP（兜底）**：若路由器开启了 AP 隔离、或之前拒绝了本地网络权限导致未扫出电脑，点击配对卡片下方的 **「手动指定电脑局域网 IP」**，输入电脑控制台显示的局域网 IP（如 `192.168.1.100`，默认端口 `18791` 可省略），点击 **「定位电脑」**（单播直连无需组播权限）。
4. **输入 6 位内网配对码**：
   - 在电脑端「ClawBridge 桌面控制台」左侧「内网直连通道」查看 **6 位内网配对码**（或在电脑终端运行 `node bridge/src/index.mjs --show-pair-code` 查看）。
   - 在 iPhone 首页「内网直连配对引导」卡片输入这 6 位数字，点击 **「完成内网配对」**。
5. 首页主卡立即变为绿色 **「内网已直连 · 桌面在线」** 并显示毫秒级延迟（通常 `1~5 ms`），签发的 `lanToken` 自动存入 iOS Keychain。

### 4.2 模式二：「外网中继」设置与配对（5G / 异地跨网远程控制）

> 出厂默认中继地址为安全占位符 `wss://relay.example.com`，在你填写自己的自建 VPS 中继地址之前不会发起无效外连。

1. 点击底部导航栏最右侧 **「设置」**，下滑找到 **「外网中继服务器（VPS 公网 IP 直连 / 域名）」** 卡片。
2. 填入你自己在 VPS 上部署好的中继地址（详见仓库 `relay/` 部署文档）：
   - **免域名公网 IPv4 模式**：直接填写 `203.0.113.10:8443` 或 `wss://203.0.113.10:8443`（替换为你的真实 VPS 公网 IP 和端口；App 识别到公网 IPv4 时会自动补全 `wss://` 并开启自签 TLS 证书兼容，同时严格校验目标主机绑定）。
   - **正规域名证书模式**：填写 `wss://relay.yourdomain.com`（或直接填 `relay.yourdomain.com`，保持「信任自签 TLS 证书」关闭以启用系统严格 CA 校验）。
   - *安全说明*：外网中继严格禁止明文 `ws://`，如误填会被自动拦截提示。
3. 点击 **「保存中继设置并重连」**，App 会自动重连并切回 **「首页」**，状态变为 **「中继已连通 · 待配对」**。
4. **确认电脑端填写完全一致的中继地址**：在电脑桌面控制台右侧「外网中继地址」填入同一地址并点击保存应用，记下电脑端生成的 **6 位一次性外网配对码**（10 分钟内有效）。
5. 在 iPhone 首页「配对绑定桌面桥」卡片输入这 **6 位外网配对码**，点击 **「立即配对」**。
6. 顶部状态变为 **「已直连 · 桌面在线」**，外网凭证存入 iOS Keychain，出门切 5G 即可随时远程操控！

### 4.3 智能随网自动切换（默认开启，出门/回家免手动切换）

当同一部 iPhone **同时完成内网直连与外网中继配对** 后，顶部默认开启 **「智能随网: 开」**：
- **回到家连上 Wi-Fi**：App 自动优先探测 **「内网直连」** 享受 1ms 局域网极速；若连的是咖啡厅、公司等找不到你电脑的外部 Wi-Fi，约 3 秒探测未果会自动无感回退到 **「外网中继」**，并记忆当前陌生网络避免反复死循环探测。
- **走出门变成 5G / 4G 流量**：立即自动切换至 **「外网中继」**。
- 如果你想在当前网络下临时锁死某一通道，直接手动点击顶部另一个通道即可临时固定，下次切换物理网络后自动恢复智能随网。

---

## 5. 配置项逐项说明（App「设置」页）

App 的全部设置与凭证分别持久化在本地设置存储、App Group 共享容器（`group.com.clawbridge.mobile`）与硬件加密 **iOS Keychain** 中：

| 设置卡片 / 项目 | 默认值 | 详细作用说明 |
| :--- | :--- | :--- |
| **主题与 2D HSV 六大板块取色** | 深色模式 | 支持一键切换黑夜/白天模式、10 套精选主题预设，并用 2D HSV 取色器独立微调背景、卡片、导航栏、主按钮、强调色与聊天气泡颜色，支持一键恢复默认。 |
| **新建项目工作区目录** | 同步电脑桌面路径 | 控制在手机「会话 → + 新建」时项目文件夹在电脑哪个根目录下创建（例如 `C:\Users\<你的用户名>\Desktop`），修改后会实时同步至电脑端配置，并支持一键恢复 C 盘桌面。 |
| **智能网络自动切换** | 开启（`true`） | 控制 Wi-Fi 优先内网直连（3 秒不通回退外网）、5G/4G 秒切外网中继的自动化策略；关闭后固定使用你手动选中的通道。 |
| **内网直连 (LAN) 配置** | 自动发现 | 显示当前内网绑定电脑与记住的局域网 IP，支持手动指定 IP 直连与**独立解除内网绑定**（不影响外网配对）。 |
| **外网中继服务器与设备信息** | `wss://relay.example.com` | 配置自建 WSS 中继地址与「信任自签 TLS 证书」开关（含安全风险确认弹窗），展示本机设备 ID 与外网绑定状态，支持**独立解除外网绑定**。 |
| **安全审批中心（PIN 底线 & Face ID）** | 未设 PIN / 生物识别关闭 | 设置或修改 4–6 位数字安全 PIN（SHA-256 + 随机盐存 Keychain）；**设置 PIN 后**方可开启 Face ID / Touch ID 快捷审批；支持开启「发送消息也需要 PIN 校验」防误触；内置**脱敏诊断日志**查看与导出入口。 |
| **通知与免打扰时段** | 通知开启 / 免打扰 `23:30 ~ 07:00` | 控制全局推送通知总开关、会话任务结束通知（15 秒同会话防重冷却）及跨零点夜间免打扰静音时段（勿扰期间静默投递但保留横幅与待办队列）。 |
| **iOS 权限、快捷指令与后台机制中心** | 实时自检 | 实时检测通知、本地网络、生物识别与后台应用刷新 4 项系统状态，提供「前往 iOS 系统权限设置」直达按钮、Siri / 快捷指令 / 分享扩展用法指南，以及 **P1–P7 平台机制透明说明**。 |

---

## 6. 日常使用指南

1. **首页（连接总览、待审批与四池配额）**：
   - 顶部展示当前通道（内网/外网）、往返延迟（ms）与桌面在线状态；
   - 中部集中展示待人工审批的操作卡片：低风险可一键「批准执行」，高风险需点击「输 PIN 批准 / 验证并批准」校验通过后才执行；
   - 下方独立展示 **Codex（OpenAI）**、**DSH（DeepSeek 账户余额）**、**Antigravity Gemini** 与 **Antigravity Claude / GPT** 四池剩余配额进度条与重置倒计时。
2. **会话页（三大桌面客户端与新建项目）**：
   - 顶部紧凑客户端卡片带有官方矢量图标（**Antigravity** / **Codex** / **DSH 鲸鲨图标**），轻点即可按来源快速筛选；
   - 支持实时关键词搜索、`时间 | 项目` 视图切换、状态筛选（全部 / 进行中 / 待确认 / 已完成）与会话置顶；
   - 点击新建项目按钮，填好文件夹名称并选择目标桌面引擎与模型，即可直接在电脑指定目录下创建新项目并进入对话。
3. **对话详情页（符号补全、一键回底部、换模型与传文件）**：
   - **`/` `$` `@` 符号候选弹窗**：在输入框行首或空格后键入 `/`、`$` 或 `@`，输入框正上方立即弹出候选列表（含徽章、命中数、刷新与关闭按钮；无结果时清晰提示 `无匹配`）；点选自动补空格且不收起键盘，方便连点 `/swarm /goal $skill @path` 组合发送。
   - **一键回到当前对话**：当项目描述或历史记录很长、向上翻看时，点击悬浮的 **「回到当前对话」** 按钮瞬间平滑回到最新消息底部。
   - **切换模型与指标面板**：在顶栏实时切换会话模型；展开速率指标条查看 TTFT、解码 TPS、Token 消耗与预估花费。
   - **图片/文件双向传输**：点击附件按钮通过系统相册或「文件」选择器流式分片上传（单批 ≤ 64 MB）；点击对话中的电脑产物文件下载后，常规文档/图片/代码/PDF/ZIP 直接用 **QuickLook** 原生预览，并同步暴露在系统 **「文件 → 我的 iPhone → ClawBridge」** 目录中。
4. **iOS 原生系统联动**：
   - **锁屏与桌面小组件**：长按 iPhone 锁屏或主屏幕点 `+` 搜索 `ClawBridge` 即可添加状态与配额小组件；
   - **系统分享扩展**：在系统相册 / Safari / 备忘录 / 文件中点「分享 → 发送到 ClawBridge」，直接选择电脑最近会话投递内容；
   - **Siri 与快捷指令**：在系统「快捷指令」App 搜索 `ClawBridge` 或绑定 iPhone Action Button，一键语音查配额、看待审批或发快捷指令。

### 6.1 手把手操作：在 iOS 对话框发送原生 `/swarm`、`/goal`、`$skill`、`@file` 指令

当 iPhone / iPad 连接至 **`v2.3.7+` Windows 桌面桥（`bridge/`）** 时，你在 iOS 聊天框通过 `chat.send` 发出的结构化指令会由桌面桥直接转换为官方双步 ConnectRPC 作用域载荷（`SlashCommandScopeItem`、`RecipeScopeItem`、`PathScopeItem`），在电脑端 100% 原生激活多智能体蜂群与目标强校验续跑：

1. **连续点选组合指令的具体步骤**：
   - 进入任意 **Antigravity** 会话详情页，轻点底部输入框（离线状态下亦可正常编辑草稿并弹出本地缓存候选）；
   - 在**整条消息的最开头（索引 0）**输入 **`/`**，上方立即弹出 `SymbolAutocompletePopupView` 命令候选栏，点选如 **`/swarm`**（自动插入 `/swarm ` 并保持键盘不收起）；
   - 紧接着继续输入 **`/`** 点选 **`/goal`**，或输入 **`$`** 点选电脑已安装的技能（如 **`$ui-ux-pro-max`**）；
   - 输入任务描述，并在需要引用工作区文件或目录的位置输入 **`@`** 点选相对路径（如 **`@README.md`**），最终组合成例如：
     ```text
     /swarm /goal $ui-ux-pro-max 审查 @README.md 并补充 iOS 侧载步骤说明
     ```
   - 点击右侧发送按钮（若开启了「发送消息也需要 PIN 校验」，通过 Face ID / Touch ID 或 4–6 位 PIN 单次验证后即刻发出）。
2. **严格行首前缀触发规则（Index-0 Leading-Prefix Rule）**：
   - **✅ 正常触发**：所有 `/` 命令与 `$skill名` **必须位于整条消息最开头的空白分隔前缀序列中**（重复命令按首次出现顺序自动去重，也可单独发送 `/compact` 触发服务端上下文压缩）。
   - **📝 句中零误触**：一旦进入普通正文、标题、引用或反引号代码块（例如发送 `请写一段文字对比 /swarm 和 /goal 的适用场景`），句中的 `/swarm` 与 `/goal` 会安全保留为普通字面文本，**绝不误触发蜂群或目标模式**。
   - **📁 `@相对路径` 规则**：可在消息任意非反引号代码块位置使用，仅当路径在当前电脑项目工作区内真实存在时才挂载为 `PathScopeItem`；不存在的路径、越界路径（`../outside`）、邮箱或 `@coordinator` 自动作为普通文本发送。
3. **当前 iOS（`v2.3.5`）与 Android（`v2.3.7`）界面呈现差异说明**：
   - **底层执行能力 100% 一致**：两端均由同一个桌面桥执行原生结构化 `SendUserCascadeMessage`，同样生成 `.system_generated/swarm/` 与激活 Go 服务端 `goal_stop` 钩子。
   - **UI 控件说明**：iOS `v2.3.5` 提供完整的 `/` `$` `@` 实时符号候选弹窗（`SymbolAutocompletePopupView`）与 `chat.ack` 失败 45 秒乐观气泡自动回滚恢复草稿；输入框上方的可视化结构化胶囊芯片栏（`ComposerStructuredTokensRow`）与已发送气泡顶部的独立命令徽章行目前为 Android `v2.3.7+` 新增 UI 特性。
4. **为什么 `/usage`、`/mcp`、`/skills`（及 `/feedback`、`/btw`、`/help`）不能在聊天框发送？以及 iOS 原生替代方案**：
   - **技术原因**：`/feedback`、`/btw`、`/help` 是桌面 Electron 本地弹窗/侧栏拦截动作，`/usage`、`/mcp`、`/skills` 是 `agy` 终端 TUI 专属本地命令——Antigravity `LanguageServerService/GetSlashCommands` 均无对应服务端会话 RPC。若在消息行首发送这些命令，桌面桥会返回 `chat.ack`（`ok: false, code: "unsupported_slash_command"`），iOS 会自动回滚乐观气泡、保留输入框草稿并弹出明确提示，绝不静默伪造为普通聊天。
   - **iOS 端一键替代方案**：
     - 查 `/usage`（配额）→ 直接看 App **「首页」四池剩余配额进度条**、**iOS 锁屏/桌面小组件（Widget）**，或对 Siri 说 **「查询 ClawBridge 剩余配额」**；
     - 查 `/skills`（已安装技能）→ 在聊天输入框直接键入 **`$`**，候选弹窗即实时列出电脑已安装的全部 Skill 及一句话说明（点弹窗右上角刷新可同步最新安装的技能）；
     - 管 `/mcp` / 插件 → 在聊天框发送 **`/plugin`**（或 `$plugin`），或在电脑桌面侧栏管理；
     - 旁路提问 `/btw` → 在「会话」页点击右上角 **`+ 新建`** 开启独立会话。

#### 远程指令与符号支持矩阵（iOS / Android / 桌面端 / Agent CLI 全量对照）

| 指令 / 符号类别 | 桌面端手打 | Agent CLI (`task send` & `task message`) | 手机端 (`chat.send`：iOS & Android) | 触发位置规则 | 底层 ConnectRPC 载荷与平台级生效证据 | 不支持原因 / 移动端替代方案 |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **1. `/swarm`**（原生多智能体蜂群） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/swarm` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `native_swarm`）｜生成 `.system_generated/swarm/{swarm.json,members.json,board.jsonl}` | 全端原生支持；桌面桥通过递归 SQLite 子代追踪嵌套蜂群成员 |
| **2. `/goal`**（长时目标强校验续跑） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/goal` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `icon: "timer"`）｜激活 Go 服务端 `goal_stop` 钩子直至输出 `<!-- GOAL_COMPLETE -->` | 全端原生支持，无需替代方案 |
| **3. 其他 8 个服务端内置系统命令**（`/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`、`/schedule`、`/browser`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`；`/compact` 触发服务端 `CHECKPOINT` 压缩） | 全端原生支持 |
| **4. 服务端技能型 `/` 命令与 `$skillName` 引用**（`/automation`、`/plugin` 及全部已安装 Skill） | ✅ 支持（输 `/skill名`） | ✅ 支持（`/skill名` 与 `$skill名` 同效） | ✅ 支持（`/` 与 `$` 候选栏均支持） | **严格行首空白分隔前缀**（桥端自动将行首 `$skill名` 映射为 `SLASH_COMMAND_TYPE_SKILL`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`）｜`GetSlashCommands` 动态拉取并注入 `<SKILL>` | 全端原生支持；未知 `$token` 安全保留为普通文本 |
| **5. 旧版工作流 `/workflow名`**（`.agents/workflows/*.md`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `RecipeScopeItem`（`GetAllWorkflows` → `item.recipe`）｜注入 `[Workflow]` 元数据 | 全端原生支持；亦可用 `$migrate-workflows` 迁移为 `SKILL.md` |
| **6. 工作区文件 / 目录引用 `@相对路径`**（如 `@README.md`、`@docs`） | ✅ 支持 | ✅ 支持（行首 `@` 用 `--prompt-text`） | ✅ 支持（输入 `@` 弹候选） | **消息任意非代码块位置**，仅限工作区内真实存在的路径 | `PathScopeItem`（`item.file` / `item.directory` + `workspaceUrisToRelativePaths`） | 全端原生支持；越界/不存在路径自动保留为普通文本 |
| **7. 桌面本地 UI 拦截型命令**（`/feedback`、`/btw`、`/help`） | 🖥️ 仅桌面手打支持 | ❌ 不支持（退出码 `2` `UNSUPPORTED_SLASH_COMMAND`） | ❌ 不支持（`chat.ack` 返回 `unsupported_slash_command` 并回滚草稿） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**（Electron 本地弹窗/侧栏动作） | **替代方案**：旁路提问新建会话；用法咨询发 `$antigravity-guide`；反馈在桌面提交 |
| **8. `agy` 终端 TUI 专属命令**（`/usage`、`/mcp`、`/skills`） | ❌ 桌面 GUI 不支持 | ❌ 不支持（退出码 `2` `UNSUPPORTED_SLASH_COMMAND`） | ❌ 不支持（`chat.ack` 返回 `unsupported_slash_command` 并回滚草稿） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**（`agy` TUI 专属本地命令） | **替代方案**：配额看首页四池看板/小组件/Siri；技能敲 `$` 候选栏；插件发 `/plugin` |

### 6.2 Antigravity `ask_question`（`waiting_input`）在 iOS 端的协议支持（55 类全对齐）与当前交互说明

1. **Protocol v1 全量 55 类协议帧与 171 条黄金测试向量 100% 对齐**：
   - `ios/Sources/ClawBridgeProtocol/` 已完整实现包括 `#28e session.question.answer`、`#28f session.question.ack`、`session.stream` 顶层 `pendingQuestion`（`PendingQuestionPayload` / `PendingQuestionItem` / `PendingQuestionOption`）以及 `event.notify`（`category: "question.pending"`）在内的全部 **55 种 Protocol v1 协议帧**，并通过 `run-proto-audit.mjs --module all` 171 条跨端黄金测试向量严格校验。
2. **当前 iOS 客户端（`v2.3.5` UI）收到 `ask_question` 时的运行表现与作答方式**：
   - **通知与流解码零报错**：当电脑端 Antigravity 调用 `ask_question` 暂停等待选择方案时，iPhone 会正常接收 **`💬 等待您的回答 · <项目名>`** 推送提醒，且 `session.stream`（`status: "waiting_input"`）在 iOS 端安全解码、不会产生任何未知帧或断流异常。
   - **交互式回答卡片当前状态与推荐作答途径**：对话流内嵌的点选式 `PendingQuestionCard` 交互卡片目前已在 **Android 客户端（`v2.3.6+`）** 落地，iOS `v2.3.5` SwiftUI 聊天页暂未渲染该点选卡片。当会话处于 `ask_question` 等待回答时：
     - **请勿直接在普通聊天输入框发送文字尝试回答**（因为 Antigravity 挂起的工具步 `CORTEX_STEP_STATUS_WAITING` 必须通过 `HandleCascadeUserInteraction` 消费，普通 `chat.send` 无法解除工具挂起）；
     - 你可以通过以下任一方式完成作答（ClawBridge 原生支持 Android + iOS 多设备同时在线且零互踢）：
       1. 在同时配对在线的 **Android 手机** 上点击 `PendingQuestionCard` 选项或输入自由文本一键提交；
       2. 若该任务由 Agent 版发起，通过 **`clawbridge-agent task answer --id <taskId> --option <1..N>`**（或 `--text "..."`）无头提交；
       3. 直接在 **Windows 电脑 Antigravity 窗口** 点击选项作答 —— 一旦任一端完成提交，iOS 对话页会立即实时续接后续生成流，并在任务结束时正常推送 `✅ 任务已完成` 通知。

---

## 7. 常见问题与排查

1. **侧载安装后打开闪退，或系统提示「未受信任的开发者」/「需要启用开发者模式」？**
   - 前往 iPhone **设置 → 通用 → VPN 与设备管理**，找到你的开发者账号并点击 **「信任」**；
   - iOS 16 及以上首次侧载还需打开 **设置 → 隐私与安全性 → 开发者模式** 并按提示重启设备一次。
2. **用免费 Apple ID 通过 AltStore / SideStore / Sideloadly 安装时提示「Maximum App IDs reached（超出 3 个 App ID 限制）」？**
   - 本 IPA 打包了主 App + 3 个原生扩展（Share / Widget / Notification Service），合计占用 4 个 App ID，而 Apple 免费账号限制同时激活 3 个。
   - 解决方法：在侧载工具弹窗中选择 **「Remove App Extensions（移除扩展，仅安装主 App）」** 即可顺利安装并完整使用主 App 所有核心功能；如果需要同时保留锁屏小组件与系统分享扩展，请使用付费 Apple 开发者账号或 TrollStore 安装。
3. **切换「内网直连」后扫不到电脑？**
   - 先确认手机与电脑连的是**同一个局域网 Wi-Fi**（避开开启了 AP/客户端隔离的访客 Wi-Fi），且 Windows 防火墙放行了 `TCP 18791` 与 `UDP 18792`；
   - 检查 iPhone **设置 → ClawBridge → 本地网络** 开关是否已开启；
   - 若路由器屏蔽了局域网 UDP 广播，直接在首页点击 **「手动指定电脑局域网 IP」** 输入电脑控制台显示的局域网 IP（如 `192.168.1.100:18791`）即可绕过广播单播直连。
4. **配置外网中继时提示「外网中继禁止使用明文 ws://」或首页一直提示未配置？**
   - 若只在家同一 Wi-Fi 使用且没有 VPS，直接点顶部 **「内网直连」** 即可，无需填写外网中继；
   - 若使用自建 VPS，请确保中继已按 `relay/` 文档启用 HTTPS/TLS 加密，并填入 `wss://relay.yourdomain.com` 或公网 IP 模式 `203.0.113.10:8443`（App 会自动转为 `wss://` 并开启自签 TLS 兼容）。
5. **为什么 iOS 设置里没有安卓的「忽略电池优化 / 常驻前台通知」？App 退后台几分钟会断连吗？**
   - iOS 系统沙盒严禁普通应用通过无声音乐或常驻定位维持无限期后台长连接（详见 [../docs/IOS_PLATFORM_ALTERNATIVES.md](../docs/IOS_PLATFORM_ALTERNATIVES.md) P1/P2 说明）。
   - ClawBridge 采用 Apple 官方合规闭环：退后台申请约 25 秒排空在途传输 → 系统按调度触发 `BGAppRefreshTask` / `BGProcessingTask` 拉取中继保留的 **200 条 FIFO 离线队列** → 你切回前台时 **`<100ms` 秒连自动同步**，且绝不重复发送写操作，确保既省电合规又不丢通知。请确保 iPhone **设置 → 通用 → 后台 App 刷新** 已对 ClawBridge 开启。
6. **为什么设置页里的「Face ID / Touch ID 快捷审批」开关是灰色的打不开？**
   - 这是安全底线设计：必须**先在上方设置 4–6 位数字安全 PIN**，生物识别开关才会解锁启用。这样在戴口罩、光线不佳或 Face ID 失败时始终可以无缝回退 PIN 审批，避免锁死或绕过安全验证。
7. **输入 `/`、`$`、`@` 没有看到电脑刚新装的 Skill？或者下载的 `.apk` 文件点不开？**
   - **符号清单刷新**：App 会离线缓存符号清单以保障弱网可用；点候选弹窗右上角的 **刷新按钮** 或重新进入会话，即可从桌面桥实时拉取最新命令、Skill 与工作区文件。
   - **`.apk` / 可执行包下载**：受 iOS 系统安全机制限制，无法在 iPhone 上直接安装 `.apk` / `.exe` 等安装包；点击后 App 会明确提示原因并提供系统分享按钮，一键存至「文件」App 或通过 AirDrop 发送到其他设备。
8. **遇到异常如何反馈日志且不泄露隐私？**
   - 前往 App **设置 → 安全审批中心 → 查看与导出本地脱敏诊断日志**。导出日志已自动抹除 64 位设备令牌、`deviceToken`、`lanToken` 等敏感凭证，可放心用于排查反馈。
