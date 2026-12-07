# ClawBridge Windows 电脑端桌面桥（`bridge/`）详细安装与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ Android 手机端指南：[../android/README.md](../android/README.md) ｜ iOS 手机端指南：[../ios/README.md](../ios/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md)

`bridge/` 是运行在 Windows 电脑上的后台守护服务与系统托盘控制台（`ClawBridgeDesktop.exe`），供**手机端 App（Android [`android/`](../android/README.md) 与 iOS [`ios/`](../ios/README.md)）**远程或局域网管理电脑上的 **Antigravity** 与 **Codex CLI**。

> **与 Agent 版的区别与共存说明**：
> - `bridge/` 服务于**人类在手机 App 上交互操作**（看双端额度、看实时对话流、点锁屏通知审批或直接回答 Antigravity `ask_question` 选择题/自由文本问题、传图传文件、切换模型），Windows 计划任务名为 `ClawBridge`，配置目录为 `%APPDATA%\clawbridge\`。
> - 如果你需要让**另一台云端 AI Agent 通过命令行 JSON 自动给电脑派活**（含自动检测 `waiting_input` 并通过 `task answer` 无头回答问题），请使用 [`../agent/`](../agent/README.md)（计划任务名为 `ClawBridgeAgentHost`，配置目录为 `%APPDATA%\clawbridge-agent\`）。两者进程、端口、目录完全独立，可在同一台电脑同时开机运行。

---

## 1. 前置条件

| 项目 | 具体要求与检查方法 |
| :--- | :--- |
| **操作系统** | Windows 10 或 Windows 11（64 位），自带 `.NET Framework 4.x`（用于本地编译零黑窗托盘程序 `ClawBridgeDesktop.exe`） |
| **Node.js 版本** | **Node.js >= 22.5**（必须包含内置 `node:sqlite` 模块，用于无锁读取 Antigravity 会话库）。在 PowerShell 运行 `node -v` 检查，若低于 `v22.5.0` 请前往 [nodejs.org](https://nodejs.org/) 安装最新 LTS |
| **桌面 AI 工具** | 已安装并登录 **Antigravity IDE**（默认路径 `%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe`）和/或 **Codex CLI**（在终端运行 `codex --version` 可用）。装任意一个即可管理对应工具，两个都装则同时管理 |
| **网络条件** | ① **内网直连模式**：电脑与手机连同一路由器 Wi-Fi（或手机开热点给电脑连），需允许 Windows 防火墙入站 `TCP 18791` 与 `UDP 18792`；<br>② **外网中继模式**：电脑能正常上网即可（电脑主动向外连接 VPS 中继 `wss://...`，**不需要在路由器做端口映射，也不开放任何公网入站端口**） |

---

## 2. 安装步骤（三种方式任选其一）

### 方式 A：图形安装包一键安装（最适合普通用户）

1. 前往 [GitHub Releases](https://github.com/Dva-NO1/ClawBridge/releases/latest) 下载最新的 `ClawBridge-v*-windows-setup.exe`。
2. 双击运行安装程序（默认安装至 `%LOCALAPPDATA%\ClawBridge`）。
3. 保持勾选 **「创建桌面快捷方式」** 与 **「注册 Windows 登录自动启动」**，点击 **「立即安装」**。
4. 安装完毕会自动启动后台服务并弹出 **「ClawBridge 桌面控制台」**。

### 方式 B：从源码一键脚本安装（幂等可重复执行，推荐开发者）

打开 PowerShell，克隆仓库并运行一键安装脚本 `bridge/scripts/install-bridge.ps1`：

```powershell
git clone https://github.com/Dva-NO1/ClawBridge.git
cd ClawBridge

# 场景 1：仅局域网使用（或稍后在图形界面填中继地址）
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1

# 场景 2：一步到位同时配好外网 VPS 中继地址（以管理员 PowerShell 运行还可附加 -ConfigureFirewall 自动放行内网防火墙）
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1 `
  -RelayUrl "wss://203.0.113.10:8443" `
  -ConfigureFirewall
```

该脚本会自动按顺序完成 5 件事（支持重复运行覆盖升级）：
1. 在 `bridge/` 下执行 `npm install --omit=dev` 安装生产依赖；
2. 停止正在运行的旧版 `ClawBridge` 进程以释放文件锁；
3. 初始化或更新 `%APPDATA%\clawbridge\config.json`（若传入公网 IPv4 中继地址会自动开启 `trustSelfSigned: true`）；
4. 调用系统内置 `csc.exe` 编译生成无黑窗托盘程序 `bridge\ClawBridgeDesktop.exe`；
5. 注册 Windows 登录自启计划任务 `ClawBridge` 并立即在后台启动。

### 方式 C：纯命令行前台调试启动（不注册开机自启）

```powershell
cd ClawBridge\bridge
npm install --omit=dev
node --no-warnings .\src\index.mjs
```

---

## 3. 配置项逐项说明

电脑端所有配置均保存在 **`%APPDATA%\clawbridge\config.json`**（即 `C:\Users\<你的用户名>\AppData\Roaming\clawbridge\config.json`，参考模板 [`config.example.json`](./config.example.json)）。修改后重启托盘或计划任务即生效：

| 字段名 | 默认值 | 详细说明 |
| :--- | :--- | :--- |
| `relayUrl` | `"wss://relay.example.com"` | 外网 VPS 中继地址（可通过环境变量 `CLAWBRIDGE_RELAY_URL` 提供初始默认值）。支持填 `wss://203.0.113.10:8443` 或 `wss://relay.yourdomain.com`。保持默认占位符时仅启用内网直连，不向外发起无效重连。当修改为新中继地址时，桌面桥会自动清空旧 `deviceToken` 并向新中继申请新 6 位配对码。 |
| `trustSelfSigned` | `false` | 是否信任自签名 TLS 证书。使用 `deploy.sh` 免域名公网 IPv4 模式（如 `wss://203.0.113.10:8443`）时需设为 `true`（在控制台界面填入公网 IP 保存时会自动设为 `true`）；使用正规域名证书时保持 `false`。 |
| `lanEnabled` | `true` | 是否开启局域网内网直连监听服务。默认常开，与外网中继并行待命。 |
| `lanPort` | `18791` | 内网直连 WebSocket 监听端口（TCP）。同时会在 `UDP 18792` 监听局域网手机自动发现广播（返回本机设备名与端口，不含任何密钥或配对码）。 |
| `lastConnectionMode` | `"dual"` | 连接工作模式记录（默认 `"dual"` 双通道同时待命，无需在电脑端手动切换内外网）。 |
| `projectsRootDir` | 当前用户桌面 `C:\Users\<用户名>\Desktop` | 在手机 App 中点击「新建项目」时，默认在电脑上创建项目文件夹的父目录（禁止设为磁盘根目录或 `C:\Windows` 等系统敏感目录；也可在手机 App 设置页直接远程修改）。 |
| `antigravityExePath` | `%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe` | 本机 Antigravity 主程序路径，用于版本检查与辅助定位。 |
| `targetAntigravityVersion` | `"2.35.2"` | 基准兼容版本号提示（实际会话投递通过动态发现 `~/.gemini/antigravity/daemon/hub_*.json` 自适应 `2.34+ ~ 2.38+` 各版本）。 |
| `cdpPort` | `9222` | 可选 Chrome DevTools Protocol 备用端口。日常通过官方本地 Hub ConnectRPC 即可无感收发消息，无需强开 CDP；仅当特殊场景需启用 DOM 兜底时，可运行 `bridge/scripts/start-antigravity-cdp.ps1` 启动带 `--remote-debugging-port=9222` 的窗口。 |
| `quotaRefreshIntervalSec` | `300` | 后台自动刷新 Antigravity 与 Codex 剩余配额的时间间隔（秒，默认 5 分钟；手机下拉刷新时会即时拉取）。 |
| `metricsEnabled` | `true` | 是否开启实时生成速率（TTFT、解码 TPS、端到端 TPS、Token 用量与预估花费）统计推送。 |
| `personaPath` | 指向仓库根目录 `./persona.md` | 助理会话默认角色提示词文件路径。 |
| `schedules` | `{ "morning": "07:30", "night": "23:00" }` | 定时摘要任务时间点配置（`HH:mm`）。 |
| `deviceId` / `deviceToken` | 自动生成 | 外网中继本机唯一 UUID 与中继签发的 64 位十六进制鉴权令牌（自动维护，请勿手改或泄露）。 |
| `lanToken` / `lanPeers` | 自动生成 | 内网直连已配对手机列表与鉴权令牌哈希（自动维护，支持多部手机同时配对在线）。 |

### 可选环境变量覆盖

| 环境变量 | 作用 |
| :--- | :--- |
| `CLAWBRIDGE_DATA_DIR` | 自定义配置与运行态数据目录（默认 `%APPDATA%\clawbridge`），常用于多实例测试隔离 |
| `CLAWBRIDGE_RELAY_URL` | 首次生成 `config.json` 时的初始外网中继地址 |
| `ANTIGRAVITY_LANGUAGE_SERVER_EXE` | 自定义 `language_server.exe` 路径（默认自动从 `%LOCALAPPDATA%\Programs\antigravity\resources\bin\language_server.exe` 探测） |

---

## 4. 启动、配对与日常使用步骤

### 4.1 呼出桌面控制台与查看运行状态

- **图形界面**：单击任务栏右下角托盘区的 ClawBridge 图标，或按全局快捷键 **`Ctrl + Alt + C`**，即可呼出/隐藏「ClawBridge 桌面控制台」。
- **命令行查看状态与配对码**（无需打开界面）：
  ```powershell
  cd ClawBridge
  node --no-warnings .\bridge\src\index.mjs --show-pair-code
  ```
  该命令会直接打印 `runtime-status.json`（连接状态、延迟、已配对设备）、外网 6 位配对码（`pairing-code.json`）以及内网 6 位配对码（`lan-pairing.json`）。

### 4.2 与手机配对（内网直连 / 外网中继 / 多手机同时在线）

电脑端默认**「内网直连 + 外网中继」双通道同时开启**：

1. **内网直连配对（同一 Wi-Fi 免服务器）**：
   - 若尚未放行防火墙，以**管理员身份**打开 PowerShell 运行一次：
     ```powershell
     New-NetFirewallRule -DisplayName "ClawBridge LAN Direct" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 18791
     New-NetFirewallRule -DisplayName "ClawBridge LAN Discovery" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 18792
     ```
   - 查看电脑控制台左侧「⚡ 内网直连通道」卡片上的 **本机局域网 IP** 与 **6 位内网配对码**。
   - 打开手机 App，顶部切至 **「内网直连」**，输入该 6 位内网配对码即完成绑定。

2. **外网中继配对（5G 跨网远程控制）**：
   - 在电脑控制台右侧「🌐 外网中继通道」填入你部署好的 VPS 地址（如 `203.0.113.10:8443` 或 `wss://relay.yourdomain.com`），点击 **「保存并应用」**。
   - 状态变为「中继已连通 · 待配对」后，记录显示的 **6 位外网配对码**（10 分钟内有效，一次性使用）。
   - 打开手机 App，在「设置 → 外网中继服务器」填入**完全相同的中继地址**保存，回到首页输入该 6 位外网配对码点击「立即配对」。

3. **绑定第 2 部手机 / 平板（多设备并存，不顶号）**：
   - 第一部手机配对成功后，如需再绑定第二部设备，可在电脑控制台点击「生成新配对码」，或在终端执行：
     ```powershell
     node --no-warnings .\bridge\src\index.mjs --trigger-repair
     ```
   - 随后运行 `node --no-warnings .\bridge\src\index.mjs --show-pair-code` 获取新生成的 6 位码，在第二部手机上输入即可——**已绑定的第一部手机不会掉线，两台设备可同时在线查看与操作**。

### 4.3 Antigravity `ask_question`（`waiting_input`）实时推送与多手机幂等回答

当桌面端 Antigravity 在任务执行中调用内置 `ask_question` 工具暂停等待用户选择方案时，桌面桥会自动完成全链路无头桥接（无需操控电脑鼠标键盘）：

1. **步骤级实时等待探测（`waiting_input`）**：通过本地 Hub ConnectRPC `GetAllCascadeTrajectories`（400ms 智能缓存 + 双 CSRF 校验头，自动穿透 SQLite `not_fully_idle === 1` 假运行态）捕获 `CORTEX_STEP_STATUS_WAITING` 步骤，配合 `transcript_full.jsonl` 参数补全，在 `session.list` 中标记 `status: "waiting_input"`（手机显示 **「等回答」**），并在 `session.stream`（`mode: "snapshot"`）顶层下发完整 `pendingQuestion`（含 `questionId`、`stepIndex`、`allowFreeText`、1..N 编号 `options[]` 与 `isRecommended` 推荐项）。
2. **手机系统推送通知（`question.pending`）**：首次检测到新 `questionId` 时自动向在线手机推送 `event.notify`（`category: "question.pending"`，标题 **`💬 等待您的回答 · <项目名>`**，自带幂等去重）；回答提交且会话继续运行至结束后，仍正常触发 `waiting_input -> done` 的 `task.done` 完成通知。
3. **无头交互回填与多手机防抢答（`session.question.answer` → `session.question.ack`）**：手机端通过 `PendingQuestionCard` 点选单选/多选选项、填写自定义自由文本（`writeInResponse`）或提交多题 `answers[]` 时，桌面桥直接调用 `LanguageCascade` 官方 `HandleCascadeUserInteraction` 解除挂起，并对同一 `questionId` 执行同步幂等互斥锁——第二台同时点击提交的手机会收到明确的 `session.question.ack`（`ok: false, code: "already_answered"`），绝不重复提交。
4. **本地专项回归自测**（零外部网络依赖）：
   ```powershell
   node --no-warnings .\bridge\src\selftest-question.mjs
   # 预期输出：ALL 7 ANTIGRAVITY QUESTION BRIDGE SELF-TEST CHECKS PASSED
   ```

### 4.4 原生结构化斜杠命令（`/swarm`、`/goal`）、`$skill` 与 `@file` 作用域桥接

当手机端通过 `chat.send`（或新建项目首条提示词）发送带斜杠命令、技能或工作区文件引用的消息时，桌面桥（`bridge/src/antigravity-executor.mjs` + `session-service.mjs`）直接对接 Antigravity Hub 原生结构化 ConnectRPC 协议：

1. **动态目录拉取与 `StartCascade` 工作区绑定修复**：
   - 新建项目会话调用 `LanguageServerService/StartCascade` 时严格传 `workspaceUris: [wsUri]`（避免与互斥字段 `projectEnvConfig` 混传触发 HTTP 400）；
   - 通过 60s 缓存的 `GetCascadeModelConfigData` 自动解析合法 `MODEL_PLACEHOLDER_*`，并按工作区 15s 缓存拉取 `GetSlashCommands` 与 `GetAllWorkflows` 实时定义。
2. **严格行首前缀（Index-0）解析与防纯文本降级**：
   - 仅将消息开头空白分隔前缀中的 `/` 命令（`/swarm`、`/goal`、8 个系统命令、技能命令、`/workflow`）与 `$已知Skill` 转换为 `SlashCommandScopeItem` / `RecipeScopeItem`（首次出现顺序去重；句中提及 `/swarm` 保持普通 `{ text }` 零误触发）；非反引号内真实存在的工作区 `@相对路径` 转换为 `PathScopeItem`（`item.file` / `item.directory`）；
   - 通过 `SendUserCascadeMessage`（`deliveryStrategy: "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION"`）原样投递，且一旦 `hasStructuredScopeItems === true` **严禁降级至纯文本 `agentapi`/CDP 通道**，保证 `/swarm`（生成 `.system_generated/swarm/`）与 `/goal`（激活 Go 服务端 `goal_stop` 钩子）100% 平台级生效。
3. **桌面专属命令明确拦截（`unsupported_slash_command`）**：
   - 当消息行首包含无服务端定义的桌面 UI 本地拦截命令（`/feedback`、`/btw`、`/help`）或 `agy` TUI 命令（`/usage`、`/mcp`、`/skills`）时，`chat.ack` 立即返回 `{ ok: false, code: "unsupported_slash_command", error: "'/<cmd>' 仅限桌面本地界面/CLI 使用，不支持远程下发（配额/技能可在手机端界面直接查看）" }`（完整 8 类命令对照详见仓库首页 [../README.md](../README.md) 中的「远程指令与符号支持矩阵」）。
4. **`session.stream` 结构化回显与递归子代追踪**：
   - 自动补齐截断 `USER_INPUT` 行，提取 `[Slash Command]` 与 `[Workflow]` 填充用户消息 `commands: string[]`（含 `/compact` 检查点识别），将服务端回显的 `@[relPath]` 与工作区内 `@[absPath]` 统一还原为 `@relPath`，并通过 SQLite `WITH RECURSIVE descendants` 完整统计多层嵌套蜂群子智能体。

### 4.5 本地离线回归自测套件（安装后一键验证全链路）

无需公网 VPS、也不会改动你的正式 `%APPDATA%\clawbridge` 配置，在仓库根目录依次运行以下 4 条自测命令即可完整校验双模传输、符号清单、`ask_question` 无头问答与结构化斜杠命令桥接：

```powershell
# 1. 双模式（WAN Relay + LAN Direct）鉴权、配对、UDP 零凭据与限速安全回环自测
node --no-warnings .\bridge\src\selftest-loopback.mjs
# 预期输出：ALL 8 P2 DUAL-MODE LOOPBACK & SECURITY CHECKS PASSED!

# 2. `/` 命令、`$` 技能与 `@` 工作区文件动态符号清单扫描与敏感路径过滤自测
node --no-warnings .\bridge\src\selftest-symbol-manifest.mjs
# 预期输出：BRIDGE_SYMBOL_MANIFEST_SELFTEST_PASSED (...)

# 3. Antigravity ask_question (waiting_input / question.pending / 多手机幂等回答锁) 自测
node --no-warnings .\bridge\src\selftest-question.mjs
# 预期输出：ALL 7 ANTIGRAVITY QUESTION BRIDGE SELF-TEST CHECKS PASSED

# 4. 原生结构化 /swarm、/goal、$skill、@file 双步 ConnectRPC 与桌面专属命令拦截自测
node --no-warnings .\bridge\src\selftest-slash-commands.mjs
# 预期输出：BRIDGE_SLASH_COMMANDS_SELFTEST_PASSED (all 5 suites green)
```

### 4.6 开机自启管理、重启与卸载

```powershell
# 查看开机自启计划任务状态
Get-ScheduledTask -TaskName "ClawBridge" | Select-Object TaskName, State

# 立即重启后台服务
Stop-ScheduledTask -TaskName "ClawBridge"
Get-Process -Name "ClawBridgeDesktop" -ErrorAction SilentlyContinue | Stop-Process -Force
Start-ScheduledTask -TaskName "ClawBridge"

# 一键卸载桌面桥与开机自启（保留 %APPDATA%\clawbridge 配置；若需连同配置一起删，加 -PurgeData -RemoveFirewallRules）
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\uninstall-bridge.ps1
```

---

## 5. 常见问题与排查

1. **手机和电脑连同一个 Wi-Fi，但手机点「内网直连」搜不到电脑？**
   - **排查 1（最常见：Windows 防火墙拦截）**：以管理员运行 PowerShell 执行上方 `4.2` 节的 `New-NetFirewallRule` 放行 `TCP 18791` 与 `UDP 18792`。另外检查电脑当前 Wi-Fi 网络配置文件如果被设为「公用网络」，防火墙默认会拦截未显式放行的入站连接。
   - **排查 2（路由器开启了 AP 隔离 / 校园网企业网隔离）**：部分公共或光猫自带 Wi-Fi 禁止局域网设备互访 UDP 广播。可在手机输入卡片中**直接手动输入电脑控制台显示的局域网 IP**（如 `192.168.1.100`）尝试直连；若手动 IP 仍不通，说明路由器开启了严格的二层 AP 隔离，请改用「手机开热点给电脑连」或使用「外网中继模式」。
   - **排查 3（电脑开了全局 VPN / 虚拟网卡抢占）**：ClawBridge 已内置虚拟网卡与 `198.18.0.0/15` TUN 过滤，但若代理软件开启了「严格全局接管局域网流量」，请在代理软件中开启「绕过局域网 / Allow LAN」。
2. **手机上能看到 Antigravity 历史对话，但发消息报错 `Hub 未就绪`？**
   - 确认电脑上 **Antigravity IDE 正在运行且已登录账号**。Antigravity 启动后会在 `%USERPROFILE%\.gemini\antigravity\daemon\` 下生成 `hub_*.json`；若刚升级过 Antigravity，关闭并重新打开一次 Antigravity 窗口即可刷新 Hub 端口文件。
3. **电脑休眠后再打开盖子，手机显示「桌面离线」多久能恢复？**
   - `PowerMonitor` 会自动监听 Windows 电源唤醒事件，在电脑恢复联网后 **2 ~ 15 秒内** 自动强制重连中继并恢复在线，无需手动重启软件。
4. **如何查看桌面桥本地运行报错日志？**
   - 日志文件位于 `%APPDATA%\clawbridge\logs\` 目录下，在 PowerShell 执行以下命令即可查看最新 50 行日志：
     ```powershell
     Get-ChildItem "$env:APPDATA\clawbridge\logs" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | Get-Content -Tail 50
     ```
5. **手机发送 `/swarm` 或 `/goal` 没有激活原生蜂群/目标续跑，或收到 `unsupported_slash_command` 报错？**
   - **检查行首位置**：`/` 命令与 `$skill` 必须位于整条消息**最开头的空白分隔前缀**中（如 `/swarm /goal 重构模块`）；若前面有普通文字（如 `请用 /swarm 帮我...`），桥端会按严格防误触规则将其作为普通纯文本发送。
   - **区分桌面/TUI 专属命令**：`/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 在 Antigravity `LanguageServerService/GetSlashCommands` 中无服务端 RPC 定义，桥端会主动以 `unsupported_slash_command` 拒绝（请在手机首页查看四池配额、在输入框敲 `$` 查看技能、或发 `/plugin` 管理插件）。
   - **运行本地自测定位**：在电脑终端运行 `node --no-warnings .\bridge\src\selftest-slash-commands.mjs`，确认输出 `BRIDGE_SLASH_COMMANDS_SELFTEST_PASSED`；若已升级仓库代码但后台仍是旧进程，按上方 `4.6` 节重启一次 `ClawBridge` 计划任务即可。
6. **电脑上 Antigravity 停在 `ask_question` 提问，但手机未显示「等回答」卡片或提交时报 `already_answered`？**
   - **确认桌面桥已更新并重启**：运行 `node --no-warnings .\bridge\src\selftest-question.mjs` 确认输出 `ALL 7 ANTIGRAVITY QUESTION BRIDGE SELF-TEST CHECKS PASSED`，并重启 `ClawBridge` 计划任务使最新无头问答模块生效。
   - **`already_answered` / `no_pending_question` 说明**：桌面桥对同一 `questionId` 设有同步防抢答幂等锁；当另一台同时在线的手机、Agent CLI 或电脑桌面窗口已率先提交回答时，后点击的设备会收到该提示并自动刷新至最新执行流，属于正常并发保护。
