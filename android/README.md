# ClawBridge Android 手机端（`android/`）详细安装、配对与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ Windows 电脑端指南：[../bridge/README.md](../bridge/README.md) ｜ VPS 中继指南：[../relay/README.md](../relay/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md)

`android/` 是基于 **Kotlin + Jetpack Compose** 开发的原生 Android 客户端（包名 `com.clawbridge.mobile`，最低支持 Android 8.0 / `minSdk 26`）。装上它后，你可以在同一 Wi-Fi 下**免服务器 1ms 局域网直连**电脑，或出门用 **5G 流量经自建 VPS 中继**随时查看电脑上的 **Antigravity** 与 **Codex** 会话、新建项目、发提示词（支持 `/` 命令、`$` Skill、`@` 文件自动弹窗补全）、上传图片/文件、切换模型、接收锁屏通知与 PIN 安全审批，以及在远端 Antigravity 发起 `ask_question` 提问时接收 **「💬 等待您的回答」** 推送并在对话内直接点选编号选项或输入自由文本作答。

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
   adb install -r ClawBridge-v2.3.7-android.apk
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
| **任务完成与待回答推送通知 (`taskDoneNotifyEnabled`)** | `true`（开启） | 开启后：① 当 Antigravity 调用 `ask_question` 等待你做选择时（`question.pending`），锁屏/通知栏自动弹出 **「💬 等待您的回答」** 并附带 **「进App回答」** 快捷按钮直达该会话；② 每当 Antigravity 或 Codex 完成一轮回复（含从 `waiting_input` 回答后继续执行至 `done`），自动推送任务标题与回复摘要。 |
| **夜间免打扰 (`dndEnabled` / `dndStart` / `dndEnd`)** | 关闭（默认时段 `23:30 ~ 07:00`） | 开启后在设定时间段内静音普通完成通知，避免夜间亮屏打扰。 |
| **早晚定时摘要时间 (`morningSchedule` / `nightSchedule`)** | `07:30` / `23:00` | 配合桌面助理会话的每日早报/晚间汇总计划时间点。 |
| **黑夜/白天模式与主题自由取色 (`themeConfig`)** | 深色模式 | 顶栏一键切换黑夜/白天模式；内置 10 套精选主题预设，并支持用 2D HSV 取色器独立微调背景、卡片、导航栏、主按钮、强调色与聊天气泡共六大区域颜色。 |
| **后台保活配置引导** | 系统跳转入口 | 一键跳转系统设置开启：① **省电策略设为「无限制（忽略电池优化）」**；② **允许后台自启动**；③ **允许锁屏与悬浮通知**。国产定制系统强烈建议全部开启。 |

---

## 5. 启动与日常使用步骤

1. **首页（配额与待办总览）**：
   - 顶部实时展示当前走的是「内网直连」还是「外网中继」、往返延迟（ms）与桌面在线状态；
   - 中部展示待办计数与待人工审批命令卡片（统计包含命令审批与 **`waiting_input`「等回答」** 会话；低风险命令一键放行，高风险点击验证 PIN 放行）；
   - 下方独立展示 **Antigravity（Gemini / Claude 5h & 7d）** 与 **Codex（OpenAI 5h & 7d）** 绿色剩余额度进度条与重置倒计时，下拉页面即可强制刷新。
2. **会话页（多客户端管理、「等回答」优先级与新建项目）**：
   - 顶部大工作区卡片一眼区分桌面软件来源（全部 / Antigravity / Codex 等，实时统计运行中与待确认/等回答计数），下方支持 `全部状态 / 进行中 / 待确认 / 已完成` 标签筛选（其中 `waiting_input` 会话自动归入 **「待确认」** 筛选组、优先置前排序，并在会话行显式展示醒目的 **「等回答」** 状态徽章）；
   - 支持顶部关键词实时搜索、`时间 | 项目` 视图切换、**长按任意会话置顶/取消置顶**；
   - 点击右上角 **「+ 新建」**，输入文件夹名称、选择目标引擎（Antigravity 或 Codex）与初始模型，即可直接在电脑指定工作区创建新项目并开启对话。
3. **对话详情页（交互式 `PendingQuestionCard` 问答、符号自动补全、传文件与切模型）**：
   - **交互式问题回答卡片（`PendingQuestionCard` + 快捷跳转条）—— 手把手无头回答 `ask_question`**：
     当电脑端 Antigravity 调用内置 `ask_question` 工具暂停询问构建/设计方案时，手机无需远程桌面即可按以下 4 步闭环作答：
     1. **接收锁屏通知或从列表定位**：手机锁屏/通知栏会立即弹出 **`💬 等待您的回答 · <项目名>`**（`question.pending`），点击通知上的 **「进App回答」** 即可直达该会话（或在「首页」待办计数、「会话 → 待确认」筛选中找到标有醒目 **「等回答」** 徽章的会话，支持 `SessionDetailCache` 双层缓存 `0ms` 秒开恢复）；
     2. **定位到 `PendingQuestionCard`**：进入对话页后底部自动展开 **`PendingQuestionCard`**（顶栏同步展示 **「等回答」** 状态；若你正向上翻阅历史记录或处于其他子标签页，点击顶部悬停的 **`PendingQuestionJumpStrip`** 即可一键滚回待答卡片）；
     3. **点选编号选项或填写自由文本**：
        - **单选题**：点击 `1..N` 编号单选行（带 `(Recommended)` 的选项高亮标注 **「推荐」** 角标）；
        - **多选题（`isMultiSelect: true`）**：勾选一个或多个 `1..N` 复选框选项；
        - **自定义自由文本**：若预设选项均不满足需求，直接在卡片底部的 **「其他 / 输入自由文本回答...」** 输入框填写自定义方案（单选题下输入自由文本会自动清空已选单选项）；多问题问卷可在同一张卡片内逐题完成选择；
     4. **点击「提交回答」无头恢复执行**：点击按钮（若设置页开启了 `requirePinForSend`，校验 PIN 后发出）即发送 `session.question.answer`，由桌面桥调用官方 `HandleCascadeUserInteraction` 解除挂起。收到 `session.question.ack`（`ok: true`）后卡片自动收起并提示 **「已提交回答，任务继续执行」**；若另一部同时在线的手机或电脑端已先行作答（`already_answered` / `no_pending_question`），则优雅提示 **「该问题已被处理」** 并自动同步最新对话流。
   - **桌面同款符号候选弹窗、输入框结构化胶囊芯片（`ComposerStructuredTokensRow`）与发送气泡命令徽章（`UserMessageBubble`）—— 手把手发送原生 `/swarm`、`/goal`、`$skill`、`@file`**：
     1. **按行首前缀规则连续点选组合指令**：
        - 在输入框**最开头（索引 0）或行首连续空格后**输入 **`/`** 自动弹出内置与工作流命令候选（如 `/swarm`、`/goal`、`/plan`、`/compact` 等），输入 **`$`** 自动弹出电脑已安装的所有 Skill 候选（含一句话说明），在任意非代码块位置输入 **`@`** 自动弹出当前项目工作区文件/目录相对路径候选；
        - 点选任意候选会自动补齐尾随空格且不收起软键盘，支持连续点选组合发送，例如：
          ```text
          /swarm /goal $ui-ux-pro-max 优化 @README.md 的章节排版并自检链接
          ```
        - **严格行首前缀铁律**：只有位于整条消息最开头空白分隔前缀中的 `/` 命令与 `$skill名` 才会触发原生结构化执行（如生成 `.system_generated/swarm/` 蜂群与激活 `goal_stop` 强校验续跑）；正文句中或代码块内出现的 `/swarm`（如 `请解释 /swarm 和 /goal 的区别`）不会生成命令芯片，也**绝不会误触发**。
     2. **输入框结构化胶囊芯片预览（`ComposerStructuredTokensRow`）**：
        - 输入框正上方实时渲染矢量图标胶囊芯片（`/swarm` 闪电图标、`/goal` 旗帜图标、普通 `/命令` 终端图标、`$skill` 星芒图标、`@file` 文档图标），点击任意芯片右侧 **`×`** 即可一键从草稿中移除；
        - 当行首输入 `/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 时，芯片栏立即以**琥珀色「仅桌面端」警示芯片**直观提醒该命令不支持远程会话下发。
     3. **已发送气泡命令徽章与无闪烁去重（`UserMessageBubble`）**：
        - 消息发出后，用户气泡顶部自动渲染高对比度等宽胶囊命令/技能徽章行（单独发送 `/compact` 等无正文指令时自动隐藏空白正文行，长按「复制 / 选词」仍保留完整原始指令文本）；
        - `SessionDetailCache` 双层缓存支持徽章 `0ms` 秒开恢复，并对客户端行首 `$skill` ⇄ 服务端回显 `/skill` 以及 `@[relPath]` ⇄ `@relPath` 做双向归一化对齐，彻底消除重复乐观气泡。
     4. **为什么 `/usage`、`/mcp`、`/skills` 等仅限桌面端/TUI？以及手机端直接替代方式**：
        - `/usage`、`/mcp`、`/skills` 属于 `agy` 终端 TUI 本地命令，`/feedback`、`/btw`、`/help` 属于桌面 Electron 本地弹窗/侧栏拦截命令，`LanguageServerService/GetSlashCommands` 均无对应服务端会话 RPC；若强行在行首发送，桌面桥返回 `chat.ack`（`code: "unsupported_slash_command"`），App 会弹出明确原因提示并**自动回滚恢复你的输入草稿**。
        - **手机端零命令行替代入口**：查配额直接看 **「首页」四池绿色剩余额度条**；查已安装技能直接在聊天框输入 **`$`** 浏览完整候选与说明；管理插件发送 **`/plugin`**；旁路新话题点击会话页右上角 **`+ 新建`**。
   - **一键回到当前对话**：当项目描述或历史消息很长、向上翻阅后，点击右下角悬浮跳转按钮即可一键滚回最新对话底部。
   - **模型切换与实时速率面板**：点击顶栏模型标签可实时切换当前会话模型；展开底栏上方的指标条可查看本轮 TTFT、解码 TPS、输出 Token 数、上下文占用百分比与预估花费。
   - **发图片 / 传文件 / 下载电脑产物**：点击输入框旁附件按钮可将手机相册图片或任意文件上传至电脑项目目录；对话中出现的文件链接可直接点击分片下载到手机本地。

### 5.1 远程指令与符号支持矩阵（手机端 / 桌面端 / Agent CLI 全量对照）

> **严格行首前缀触发规则（Index-0 Leading-Prefix Rule）**：所有 `/` 命令与 `$skill名` **必须写在消息开头的空白分隔前缀序列中**（自动按首次出现顺序去重）；一旦开始输入普通正文、标题、引用或反引号代码，句中出现的 `/swarm`、`/goal` 仅作普通文字发送，**绝不误触发**。`@相对路径` 可在消息任意非代码块位置引用工作区内真实存在的文件或目录。

| 指令 / 符号类别 | 桌面端手打 | Agent CLI (`task send` & `task message`) | 手机端 (`chat.send`) | 触发位置规则 | 底层 ConnectRPC 载荷与平台级生效证据 | 不支持原因 / 替代方案与运行护栏（无空白项） |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **1. `/swarm`**（原生多智能体蜂群） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/swarm` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `native_swarm`）｜**证据**：`<brain>/<cid>/.system_generated/swarm/{swarm.json,members.json,board.jsonl}` 及子成员独立 `transcript.jsonl` 产生 | 三端全量原生支持；桌面桥递归统计嵌套蜂群子成员状态，确保全员 `[done]` 收敛 |
| **2. `/goal`**（长时目标强校验续跑） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/goal` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `icon: "timer"`）｜**证据**：`<ADDITIONAL_METADATA>` 注入 + Go 服务端 `goal_stop` 钩子自动拦截未输出 `<!-- GOAL_COMPLETE -->` 的回合强制续跑 | 三端全量原生支持，无需替代方案 |
| **3. 其他 8 个服务端内置系统命令**（`/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`、`/schedule`、`/browser`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`；其中 `/compact` 触发服务端 `CORTEX_STEP_TYPE_CHECKPOINT` 上下文压缩） | 三端全量原生支持（单独发 `/compact` 时手机气泡仅展示干净的 `/compact` 徽章） |
| **4. 服务端技能型 `/` 命令与 `$skillName` 引用**（`/automation`、`/plugin` 及全部已安装全局/工作区/插件 Skill，无论写 `/skill名` 还是 `$skill名`） | ✅ 支持（原生输 `/skill名`） | ✅ 支持（`/skill名` 与 `$skill名` 同效） | ✅ 支持（`/` 与 `$` 候选栏均支持） | **严格行首空白分隔前缀**（桌面原生仅认 `/skill名`；桌面桥自动将行首 `$skill名` 映射为同款 `SLASH_COMMAND_TYPE_SKILL`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`）｜**证据**：`GetSlashCommands` 动态拉取并注入 `<SKILL>` 元数据 | 三端全量原生支持；手机端发送 `$skill名` 与服务端回显 `/skill名` 自动去重合并，未知 `$token` 安全保留为普通文本 |
| **5. 旧版工作流 `/workflow名`**（`.agents/workflows/*.md`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `RecipeScopeItem`（`GetAllWorkflows` → `item.recipe`）｜**证据**：注入 `[Workflow]` 元数据 | 三端全量原生支持；亦可用 `$migrate-workflows` 迁移为标准 `SKILL.md` |
| **6. 工作区文件 / 目录引用 `@相对路径`**（如 `@README.md`、`@docs`） | ✅ 支持 | ✅ 支持（行首 `@` 用 `--prompt-text`） | ✅ 支持（输入 `@` 弹候选） | **消息任意非代码块位置**，仅限工作区内真实存在的路径 | `PathScopeItem`（`item.file` / `item.directory` + `workspaceUrisToRelativePaths`）｜**证据**：`USER_INPUT` 挂载文件/目录作用域并生成 `[File]`/`[Directory]` | 三端全量原生支持；服务端回显的 `@[relPath]` / `@[absPath]` 在手机气泡自动还原为清爽 `@relPath` |
| **7. 桌面本地 UI 拦截型命令**（`/feedback`、`/btw`、`/help`） | 🖥️ 仅桌面手打支持 | ❌ 不支持（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持（输入框显示「仅桌面端」琥珀色芯片；发送返回 `unsupported_slash_command`） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**｜**原因**：逆向 `ui_main.js` 证实三者均在 Electron 前端本地拦截打开弹窗或侧栏问答面板（`intent.type=4`），`LanguageServerService/GetSlashCommands` 无对应定义 | **替代方案**：旁路提问直接点击「+ 新建」开启新会话；用法咨询可使用 `$antigravity-guide`；产品反馈请在桌面窗口提交 |
| **8. `agy` 终端 TUI 专属命令**（`/usage`、`/mcp`、`/skills`） | ❌ 桌面 GUI 不支持 | ❌ 不支持作为会话指令（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持作为会话指令（输入框显示「仅桌面端」琥珀色芯片；发送报错拦截并回滚草稿） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**｜**原因**：Language Server v2.38 `GetSlashCommands` 无此三项（仅 `@mcp`、`@plugins`、`@rules` 作为 `@` 提及存在） | **替代方案**：**查配额**直接在手机 App「首页」四池绿色额度条查看；**查已安装 Skill** 在输入框输入 **`$`** 候选栏实时浏览；**管插件**发送 `/plugin` |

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
5. **会话显示「等回答」时，为什么不能直接在底部普通聊天输入框打字回复，而要在 `PendingQuestionCard` 上点「提交回答」？**
   - 当 Antigravity 调用 `ask_question` 时，底层会话处于工具调用中途挂起态（`CORTEX_STEP_STATUS_WAITING`），必须通过 `PendingQuestionCard` 触发官方 `HandleCascadeUserInteraction` 接口回填选项序号或 `writeInResponse` 自由文本才能解除挂起；直接在普通聊天框发消息只会排队下一轮对话，无法完成当前挂起的问题卡片。
