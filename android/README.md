# ClawBridge Android 手机端（`android/`）详细安装、配对与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ Windows 电脑端指南：[../bridge/README.md](../bridge/README.md) ｜ VPS 中继指南：[../relay/README.md](../relay/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md)

`android/` 是基于 **Kotlin + Jetpack Compose** 开发的原生 Android 客户端（包名 `com.clawbridge.mobile`，最低支持 Android 8.0 / `minSdk 26`）。装上它后，你可以在同一 Wi-Fi 下**免服务器 1ms 局域网直连**电脑，或出门用 **5G 流量经自建 VPS 中继**随时查看电脑上的 **Antigravity** 与 **Codex** 会话、新建项目、发提示词（支持 `/` 命令、`$` Skill、`@` 文件自动弹窗补全）、上传图片/文件、切换模型以及接收锁屏通知与 PIN 安全审批。

---

## 1. 前置条件

### 1.1 直接安装现成 APK 使用（普通用户）
1. **安卓手机**：Android 8.0（API 26）及以上系统（小米 HyperOS/MIUI、OPPO ColorOS、vivo OriginOS、华为鸿蒙兼容层、三星 OneUI、Pixel 原生系统均支持）。
2. **Windows 电脑端已启动**：你的电脑上已按 [`../bridge/README.md`](../bridge/README.md) 安装并运行了 **ClawBridge 桌面桥**（`ClawBridgeDesktop.exe`）。
3. **网络条件（二选一或同时具备）**：
   - **只用内网直连**：手机和电脑连在**同一个 Wi-Fi**（或手机开启个人热点让电脑连接），无需任何云服务器；
   - **需要跨网远程（5G/异地）**：已按 [`../relay/README.md`](../relay/README.md) 在一台公网 VPS 上部署好中继服务。

### 1.2 从源码自行编译 APK（仅开发者需要）
- **JDK 17**（必须为 Java 17，并配置 `JAVA_HOME` 环境变量，`java -version` 输出 `17.x`）。
- **Android SDK**：安装 `Platform 35`（`compileSdk = 35`）与 `Build-Tools 35.0.0`，并配置 `ANDROID_HOME` 环境变量（或在 `android/local.properties` 中写入 `sdk.dir=...`）。

---

## 2. 安装步骤（Release APK 直装 / 源码自行编译）

### 方式 A：下载官方 Release APK 直接安装（推荐，免编译）

1. 在手机浏览器打开 [GitHub Releases](https://github.com/Dva-NO1/ClawBridge/releases/latest)，下载最新的 `ClawBridge-v*-android.apk`。
2. 在手机文件管理器中点击该 APK 完成安装（首次侧载安装按系统提示允许「安装未知应用」；后续升级安装可直接覆盖，不会丢失已有配对与主题配置）。
3. *(可选)* 如果手机已通过 USB 开启「USB 调试」连接电脑，也可在电脑终端用 ADB 一条命令安装并启动：
   ```bash
   adb install -r ClawBridge-v2.2.2-android.apk
   adb shell am start -n com.clawbridge.mobile/.MainActivity
   ```

### 方式 B：从源码自行编译（Debug 测试包 / 自签名 Release 正式包）

> **Windows 路径注意**：Android 官方构建工具 `AAPT2` 在部分版本下不支持含中文字符的绝对路径。如果你的本地目录包含中文，建议将仓库克隆到纯英文路径（例如 `C:\dev\ClawBridge`），或在 Gradle 命令后附加 `"-Pandroid.overridePathCheck=true"`。

#### B1. 编译免签名配置的 Debug APK（最快体验）

Linux / macOS：
```bash
git clone https://github.com/Dva-NO1/ClawBridge.git
cd ClawBridge/android
./gradlew assembleDebug --no-daemon
# 产物路径：android/app/build/outputs/apk/debug/app-debug.apk
```

Windows PowerShell：
```powershell
git clone https://github.com/Dva-NO1/ClawBridge.git C:\dev\ClawBridge
cd C:\dev\ClawBridge\android
.\gradlew.bat assembleDebug --no-daemon
# 产物路径：android\app\build\outputs\apk\debug\app-debug.apk
```

通过 USB 安装到手机：
```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

#### B2. 生成你自己的签名密钥并编译混淆压缩 Release APK

1. 在 `android/` 目录下使用 JDK 自带的 `keytool` 生成签名密钥（已被 `.gitignore` 排除，切勿提交到公开仓库）：
   ```bash
   cd ClawBridge/android
   mkdir -p keystore
   keytool -genkeypair -v \
     -keystore keystore/release.jks \
     -alias clawbridge \
     -keyalg RSA -keysize 2048 -validity 10000
   ```
2. 复制签名配置模板并填入你刚才设置的密码：
   ```bash
   cp keystore.properties.example keystore.properties
   ```
   编辑 `android/keystore.properties`：
   ```properties
   AGM_RELEASE_STORE_FILE=keystore/release.jks
   AGM_RELEASE_STORE_PASSWORD=你的密钥库密码
   AGM_RELEASE_KEY_ALIAS=clawbridge
   AGM_RELEASE_KEY_PASSWORD=你的密钥密码
   ```
3. 执行 Release 构建与签名校验：
   ```bash
   ./gradlew assembleRelease --no-daemon
   # 产物路径：android/app/build/outputs/apk/release/app-release.apk

   # 可选：验证 APK V2/V3 签名通过
   "$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --verbose app/build/outputs/apk/release/app-release.apk
   ```

---

## 3. 两种连接模式的设置与电脑配对步骤（手把手教程）

首次打开 App 时请点击 **「允许」通知权限**（用于接收任务完成提醒与命令审批推送）。App 顶部提供 **「⚡ 内网直连」** 与 **「🌐 外网中继」** 双模式大开关，两套配对凭证在手机内完全独立保存，配好一次后永久记住。

### 3.1 模式一：「⚡ 内网直连」设置与配对（同一 Wi-Fi · 0 服务器 · 1ms 极速）

1. 确保手机与 Windows 电脑连接在**同一个路由器 Wi-Fi** 下（电脑端 `ClawBridge` 控制台已打开且放行了防火墙 `TCP 18791` / `UDP 18792`）。
2. 在手机 App 首页或会话页最上方，点击左侧 **「⚡ 内网直连」**。
3. **连接电脑**：
   - **自动发现（默认）**：手机会向局域网发送 UDP `18792` 发现包，1~3 秒内自动弹出电脑卡片（如 `已发现电脑：DESKTOP-XXX · 192.168.1.100:18791`）。
   - **手动输入 IP（路由器开启了广播隔离时的兜底）**：若 3 秒未自动扫出电脑，直接在页面上的 IP 输入框填入电脑控制台左侧卡片显示的**本机局域网 IP**（如 `192.168.1.100`，默认端口 `18791` 可省略），点击 **「直连」**。
4. **输入 6 位内网配对码**：
   - 查看电脑端「ClawBridge 桌面控制台」左侧「内网直连通道」显示的 **6 位内网配对码**（或电脑运行 `node bridge/src/index.mjs --show-pair-code` 查看 `LAN Direct Pairing Info`）。
   - 在手机配对框输入这 6 位数字，点击 **「完成内网配对」**。
5. 顶部状态立即变为绿色 **「内网直连 ● 已连接 · 1~5ms」**，签发的 `lanToken` 硬件加密存入 `AndroidKeyStore`，后续回家连上 Wi-Fi 即自动秒连。

### 3.2 模式二：「🌐 外网中继」设置与配对（出门 5G / 异地跨网远程控制）

> 开源版出厂默认中继地址为安全占位符 `wss://relay.example.com`，在你填写自己的 VPS 地址之前不会发起无效外连。

1. 打开手机 App 底部导航栏 **「设置」** 标签页，找到 **「外网中继服务器」** 卡片。
2. 在输入框填入你在 [`../relay/README.md`](../relay/README.md) 部署好的中继地址：
   - **如果你用的是默认「免域名公网 IPv4 模式」**：直接填 `203.0.113.10:8443` 或 `wss://203.0.113.10:8443`（换成你的真实 VPS 公网 IP 和端口；App 识别到公网 IPv4 地址时会自动启用自签 TLS 加密兼容）。
   - **如果你用的是「域名证书模式」**：填 `wss://relay.yourdomain.com`（或直接填 `relay.yourdomain.com`，App 会自动补全 `wss://`）。
3. 点击 **「保存中继设置并重连」**，App 会自动连接你的 VPS 中继并跳转回 **「首页」**，此时首页状态显示 **「中继已连通 · 待配对」**。
4. **确保电脑端也填了同一个中继地址**：在电脑控制台右侧「外网中继地址」填入完全一致的地址并点「保存并应用」，记下电脑端生成的 **6 位外网配对码**（10 分钟内有效，用完即废）。
5. 在手机首页配对框输入这 **6 位外网配对码**，点击 **「立即配对」**。
6. 顶部状态变为 **「已连接 · 桌面在线」** 并显示实时毫秒延迟，配对完成！

### 3.3 内外网智能随网自动切换（默认开启，出门/回家零手动操作）

当你在同一部手机上**既配对过内网直连、又配对过外网中继**后，App 默认开启「随网络自动切换通道」：
- **回到家连上 Wi-Fi**：手机自动尝试切回 **「内网直连」** 享受 1ms 局域网速度；如果你连的是咖啡厅/商场等找不到你电脑的外部 Wi-Fi，3 秒探测未果会自动无感回退到 **「外网中继」**，绝不卡死。
- **走出门断开 Wi-Fi 变成 5G/4G 流量**：手机物理网络监听器立即切至 **「外网中继」**（即使手机挂着本地代理 VPN 也能穿透识别真实 Wi-Fi / 蜂窝网络类型）。

---

## 4. 配置项逐项说明（App「设置」页）

App 所有本地设置均持久化在 Jetpack `DataStore`（`clawbridge_settings`）与硬件 `AndroidKeyStore` 中：

| 设置项（界面名称 / 内部字段） | 默认值 | 详细作用说明 |
| :--- | :--- | :--- |
| **外网中继服务器 (`relayUrl`)** | `wss://relay.example.com` | 你的自建 VPS 中继 WebSocket 地址。自动将 `https://` 转为 `wss://`、`http://` 转为 `ws://`、裸域名/IP 补全 `wss://`。 |
| **信任自签 TLS 证书 (`trustSelfSigned`)** | `false`（填公网 IPv4 时自动置为 `true`） | 连接免域名公网 IP 自签证书中继时开启；连接 Let's Encrypt / Cloudflare 正规域名证书时关闭以启用严格系统 CA 校验。 |
| **随网络智能切换 (`autoNetworkSwitch`)** | `true`（开启） | 连 Wi-Fi 优先试内网直连（3 秒不通回退外网），切 5G/4G 移动网立即切外网中继。若想强制锁死在某一种模式，关闭此开关即可。 |
| **电脑端新建项目默认目录 (`projectsRootDir`)** | 同步电脑桌面路径 | 控制在手机「会话 → 新建项目」时文件夹创建在电脑的哪个根目录下（修改后会实时同步保存到电脑端 `config.json`）。 |
| **安全审批 PIN 码 (`pinHash` + `pinSalt`)** | 未设置 | 设置 4~6 位数字安全 PIN（本地加盐 SHA-256 存储，不明文落盘）。所有被桌面桥识别为**高风险命令**（如删除目录、安装软件、执行脚本）的操作，必须在 App 内输入正确 PIN 才会放行执行。 |
| **发送普通消息也要求验证 PIN (`requirePinForSend`)** | `false`（关闭） | 开启后，每次从手机发送聊天指令前也需校验安全 PIN（适合手机可能借给他人查看时开启防误触）。 |
| **全局通知总开关 (`notificationsEnabled`)** | `true`（开启） | 控制前台常驻连接服务与审批提醒通知。 |
| **任务完成推送通知 (`taskDoneNotifyEnabled`)** | `true`（开启） | 开启后，每当电脑上的 Antigravity 或 Codex 完成一轮回复，手机锁屏/通知栏会自动弹出任务标题与回复摘要，点击通知直接跳进对应会话页。 |
| **夜间免打扰 (`dndEnabled` / `dndStart` / `dndEnd`)** | 关闭（默认时段 `23:30 ~ 07:00`） | 开启后在设定时间段内静音普通完成通知，避免夜间亮屏打扰。 |
| **早晚定时摘要时间 (`morningSchedule` / `nightSchedule`)** | `07:30` / `23:00` | 配合桌面助理会话的每日早报/晚间汇总计划时间点。 |
| **黑夜/白天模式与主题自由取色 (`themeConfig`)** | 深色模式 | 顶栏一键切换黑夜/白天模式；内置 10 套精选主题预设，并支持用 2D HSV 取色器独立微调背景、卡片、导航栏、主按钮、强调色与聊天气泡共六大区域颜色。 |
| **后台保活配置引导** | 系统跳转入口 | 一键跳转系统设置开启：① **省电策略设为「无限制（忽略电池优化）」**；② **允许后台自启动**；③ **允许锁屏与悬浮通知**。国产定制系统强烈建议全部开启。 |

---

## 5. 启动与日常使用步骤

1. **首页（配额与待办总览）**：
   - 顶部实时展示当前走的是「内网直连」还是「外网中继」、往返延迟（ms）与桌面在线状态；
   - 中部展示待人工审批命令卡片（低风险一键放行，高风险点击验证 PIN 放行）；
   - 下方独立展示 **Antigravity（Gemini / Claude 5h & 7d）** 与 **Codex（OpenAI 5h & 7d）** 绿色剩余额度进度条与重置倒计时，下拉页面即可强制刷新。
2. **会话页（多客户端管理与新建项目）**：
   - 顶部大工作区卡片一眼区分桌面软件来源（全部 / Antigravity / Codex 等），下方按进行中、待确认、已完成分组展示；
   - 支持顶部关键词实时搜索、`时间 | 项目` 视图切换、**长按任意会话置顶/取消置顶**；
   - 点击右上角 **「+ 新建」**，输入文件夹名称、选择目标引擎（Antigravity 或 Codex）与初始模型，即可直接在电脑指定工作区创建新项目并开启对话。
3. **对话详情页（符号自动补全、传文件、切模型与一键回到底部）**：
   - **桌面同款符号候选弹窗**：在输入框行首或空格后输入 **`/`** 自动弹出内置命令候选（如 `/swarm`、`/goal`、`/plan` 等），输入 **`$`** 自动弹出电脑已安装的所有 Skill 候选（含一句话说明），输入 **`@`** 自动弹出当前项目工作区文件相对路径候选；点选后自动补空格，支持 `/swarm /goal $ui-ux-pro-max` 连续点选组合发送！
   - **一键回到当前对话**：当项目描述或历史消息很长、向上翻阅后，点击右下角悬浮跳转按钮即可一键滚回最新对话底部。
   - **模型切换与实时速率面板**：点击顶栏模型标签可实时切换当前会话模型；展开底栏上方的指标条可查看本轮 TTFT、解码 TPS、输出 Token 数、上下文占用百分比与预估花费。
   - **发图片 / 传文件 / 下载电脑产物**：点击输入框旁附件按钮可将手机相册图片或任意文件上传至电脑项目目录；对话中出现的文件链接可直接点击分片下载到手机本地。

---

## 6. 常见问题与排查

1. **打开 App 首页提示「请先配置外网中继服务器」？**
   - 如果你有 VPS 中继：点进底部「设置」，把默认的 `wss://relay.example.com` 改成你自己的 VPS 地址保存即可。
   - 如果你没有 VPS、只想在家里连 Wi-Fi 用：直接点击页面最顶部的 **「⚡ 内网直连」** 按钮切换到局域网模式即可，无需填写中继地址！
2. **安装新版 APK 时手机提示「签名不一致，无法安装」？**
   - 这是因为手机里之前装过「本地 Debug 自编译包」，现在又装「官方 Release 签名包」（或反过来），Android 系统禁止不同签名证书覆盖安装。先卸载手机上的旧版 ClawBridge，再安装新 APK 即可。
3. **手机锁屏几分钟后显示断开，点亮屏幕才重连，收不到后台通知？**
   - 国产系统（小米 HyperOS、vivo、OPPO、荣耀等）默认会在锁屏 3~5 分钟后冻结后台网络连接。请进入 App **「设置 → 后台保活配置」**，将 ClawBridge 的电池管理改为 **「无限制」**、开启 **「允许自启动」**，并在多任务界面下拉给 ClawBridge **「加锁」**。另外即使手机锁屏彻底断网，VPS 中继也会按顺序暂存最多 200 条通知，重连瞬间自动补齐。
4. **输入 `/`、`$`、`@` 时候选列表没有显示电脑最新刚装的 Skill？**
   - 手机端对符号清单做了离线缓存（确保断网也能弹出基础候选）。在会话详情页点击右上角 **「刷新」** 按钮重新打开会话，即可从电脑桌面桥实时拉取最新的命令、Skill 与项目文件清单。
