# ClawBridge

> **在安卓手机上远程或局域网管理桌面端 Antigravity 与 Codex —— 支持同一 Wi-Fi「内网直连（免服务器 1ms 极速）」与跨网「自建轻量 WSS 中继」双模式一键切换。**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

ClawBridge 由三部分组成：**自建中继服务（`relay/`，仅外网跨网需要）**、**Windows 桌面桥（`bridge/`）**、**Android 原生客户端（`android/`）**。你可以在同一局域网下免配置 VPS 直接局域网极速直连，也可以通过自建 VPS 中继在 5G 移动网下随时远程查看多会话进展、新建电脑项目、切换任务模型、收发消息与图片/文件、接收锁屏审批与任务完成通知。

> 完整版本更新说明请查阅 **[CHANGELOG.md](./CHANGELOG.md)**。本项目基于开源底座 [AvenalJ/AntigravityMobile](https://github.com/AvenalJ/AntigravityMobile) 深度重构与扩展，详见 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md) 与 [LICENSE](./LICENSE)。

---

## 版本怎么选

ClawBridge 提供面向**人类手机远程控制**与面向**外部 AI Agent 编程调用**的两套客户端体系，并共用同一套自建轻量 WSS 中继服务（`relay/`）。按你的使用场景直接进入对应手册即可：

| 版本 / 组件 | 仓库目录 | 适合谁 / 典型场景 | 详细使用手册（含前置条件、全命令、配置项与排障） |
| :--- | :--- | :--- | :--- |
| **Android 手机端** | [`android/`](./android/) | 想在安卓手机上随时查看电脑 Antigravity / Codex 会话、原生触发 `/swarm` 蜂群与 `/goal` 目标模式（配输入框结构化芯片与气泡徽章）、发图片/文件、切模型、接收「💬 等待您的回答」推送并在对话内通过 `PendingQuestionCard` 点选选项/填自由文本作答、锁屏 PIN 审批的人类用户（需搭配电脑端 `bridge/`） | **[android/README.md](./android/README.md)** |
| **iOS 手机端** | [`ios/`](./ios/) | 想在 iPhone / iPad（iOS 16.0+）上通过同一 Wi-Fi 内网直连或自建 WSS 中继管理电脑 Antigravity / Codex / DSH 会话、用 `/` `$` `@` 符号补全原生触发 `/swarm` / `/goal` / `$skill` / `@file`（兼容 Protocol v1 全部 55 类协议帧）、查看四池配额、PIN + Face ID 审批及三大原生扩展的人类用户（支持免 Mac 云端打包未签名 `.ipa` 侧载，需搭配电脑端 `bridge/`） | **[ios/README.md](./ios/README.md)** |
| **Windows 电脑端（桌面桥）** | [`bridge/`](./bridge/) | 手机版的 Windows 被控端：静默常驻系统托盘，同时提供同一 Wi-Fi「`18791` 内网直连」与跨网「WSS 外网中继」双通道，原生桥接结构化 `/swarm` / `/goal` / `$skill` / `@file` 与 `ask_question` 无头问答（人类手机远程必装） | **[bridge/README.md](./bridge/README.md)** |
| **Agent 版（Host + CLI）** | [`agent/`](./agent/) | 想让云端或本地的另一个 AI Agent（如 Muse / Claude Code / 自动化流水线）通过纯 JSON CLI 远程在电脑新建项目、派发任务（`task send`）或原会话追问（`task message`）、原生激活 `/swarm` 与 `/goal` 并读取 `swarmState` / `goalState`、轮询 `waiting_input` 并用 `task answer` 无头回答问题及取回产出的开发者或 AI 助手（无需手机参与） | **[agent/README.md](./agent/README.md)** · **[CLI 深入指南](./agent/docs/AGENT_EDITION_GUIDE.md)** |

- **🌐 跨网中继服务部署（[`relay/`](./relay/)）**：手机 5G/异地 Wi-Fi 外网远程与 Agent 版跨网调用共用同一套轻量中继（纯局域网同一 Wi-Fi 使用手机版可免装）。VPS 环境要求、免域名 IP 直连 / 域名证书部署、端口放行与各端填法详见 **[relay/README.md](./relay/README.md)**。
- **🤖 给 AI Agent 用的一键部署手册**：如果你把本仓库直接交给一个能读写文件、能跑终端命令的 AI Agent 自动完成全套部署，请直接让它按 **[docs/AGENT_DEPLOY.md](./docs/AGENT_DEPLOY.md)** 执行（含各端环境检查命令、幂等一键脚本、每步机器可判定的成功标准与失败排障路径）。

---

## Agent 版（ClawBridge Agent Edition）

这是 **ClawBridge 的 Agent 版**：让 AI 助手（如 Muse、Claude Code、自动化流水线）通过同一套中继协议直接向电脑端的 Antigravity 下发任务（管理项目、异步派发任务 `task send` 与原会话续发指令 `task message`、通过结构化 ConnectRPC 原生激活 `/swarm` 蜂群与 `/goal` 目标续跑钩子、读取 `activatedCommands` / `swarmState` / `goalState`、检测一等 `waiting_input` 状态并通过 `task answer` 无头回答 `ask_question` 选项或自由文本、支持默认关闭的可选超时自动选 `(Recommended)` 策略、读取完整回复与变更文件 SHA-256 清单），无需手机参与。

- **代码结构**：位于仓库的 `agent/` 子目录，包含 **调用端 CLI（`agent/cli/`）** 与 **电脑端 host（`agent/host/`）** 两部分。
- **详细文档**：安装配置、配对流程、`waiting_input` / `task answer` Schema 与完整 CLI 用法请参阅 **[agent/README.md](./agent/README.md)** 与 **[agent/docs/AGENT_EDITION_GUIDE.md](./agent/docs/AGENT_EDITION_GUIDE.md)**。

---

## 快速下载（推荐，免编译）

如果你只想直接使用而不需要从源码编译，可以直接前往 **[GitHub Releases](https://github.com/Dva-NO1/ClawBridge/releases/latest)** 下载对应安装包：

| 平台 | 安装包文件 | 说明 |
| :--- | :--- | :--- |
| **Android 手机端** | `ClawBridge-v2.3.7-android.apk` | 已签名 Release APK，内置远程结构化 `/swarm` / `/goal` 芯片与气泡徽章、`PendingQuestionCard` 无头问答、切后台防假断线秒连自愈与 Wi-Fi / 5G·4G 智能随网切换（Android 8.0+，支持旧版无缝覆盖升级） |
| **Windows 电脑端** | `ClawBridge-v2.2.1-windows-setup.exe` | 一键图形安装程序，适配反重力 `2.35.2+` 原生 Hub 配额接口、双通道默认同开 `ClawBridgeDesktop.exe` 与完整运行依赖（需本机 Node.js ≥ 22） |
| **校验文件** | `SHA256SUMS.txt` | 官方发布的 SHA-256 哈希校验清单 |

> **提示**：**电脑端默认「内网 + 外网」双通道同时常开待命，仅需在手机端决定走哪路！两种模式也可完全单独使用：**
> - **纯内网使用（0 成本免服务器）**：只需 **1 台 Windows 电脑 + 1 部手机** 连同一 Wi-Fi，电脑装好自动开启 `18791` 内网监听，手机顶部切至 **「⚡ 内网直连」** 输入 6 位内网配对码即可使用全部功能；
> - **跨网远程使用（免买域名，仅需 1 台 VPS）**：只需拥有 **1 台带公网 IPv4 的 VPS + 1 台电脑 + 1 部手机**，在 VPS 执行 `sudo bash deploy.sh` 自动生成自签加密直连地址 `wss://<VPS公网IP>:8443` 填入两端即可（无需买域名/无需配 DNS）。
> - **双通道无感漫游（v2.1.0 默认）**：电脑端同时监听内网 `18791/18792` 并连接外网 WSS 中继，完全无需在电脑上手动切换；在家手机点「内网直连」，出门手机点「外网中继」，电脑自动识别并原路回包。超详细手把手教程见 **[docs/DEVELOPMENT_GUIDE.md](./docs/DEVELOPMENT_GUIDE.md)**。

---

## 核心功能

- **电脑双通道默认常开 + 手机端 Wi-Fi / 5G·4G 智能随网无感切换（v2.1.0 ~ v2.2.0 升级）**：
  - **电脑零切换**：Windows 桥启动即同时拉起 **内网直连监听（`ws://0.0.0.0:18791` + UDP `18792`）** 与 **外网 WSS 中继连接**，并排展示双通道状态卡片并高亮手机当前接入通道。
  - **手机出门/回家零手动切换（v2.2.0 新增）**：手机端自动感知真实物理网络（穿透本地 VPN 识别 Wi-Fi 与蜂窝网）—— 连上 Wi-Fi 主动尝试切换为 **「内网直连」**（若为咖啡厅等无电脑的外部 Wi-Fi 且已配中继，3 秒自动回退外网）；出门变成 5G / 4G 移动网时立即自动切换为 **「外网中继」**。
  - **内网直连（LAN Direct）**：手机与电脑同一 Wi-Fi 下通过 UDP `18792` 自动发现并直连 `ws://<LAN_IP>:18791`，1ms 局域网延迟，不经过任何外部服务器（断外网照常工作）；独立 6 位内网配对码签发 `lanToken` 存入 Android Keystore，支持记住上次 IP 快连与手动 IP 兜底。
  - **外网中继（WAN Relay）**：基于自有 VPS 轻量 WSS（TLS 1.2/1.3，支持免域名公网 IPv4 直连与域名模式）中继，支持 DoH 防劫持、30 秒心跳保活、断线指数退避与 Windows 休眠唤醒自恢复；内外网配对相互独立，切换模式不丢会话且无需重新配对。
- **双引擎统一接入与手机端新建 Project（v2.0.0 新增）**：同时管理桌面端 **Antigravity** 与 **Codex CLI**；支持在手机端直接自定义文件夹名在电脑创建新 Project（默认位于电脑桌面 `Desktop`，可在手机设置页随时修改默认工作区根目录）。
- **一键黑夜/白天模式与六大板块自由取色（v2.0.0 新增）**：内置 10 套青春高颜值主题预设，支持顶栏一键切换黑夜/白天模式，并提供 2D HSV 画布取色器自定义全局背景、卡片、导航栏、主按钮、强调色与聊天气泡配色。
- **远程原生结构化 `/swarm`、`/goal`、`$skill`、`@file` 协议与 `task message` 会话续发（v2.3.7 新增）**：
  - **双步 ConnectRPC 原生作用域注入**：Agent 版与桌面桥通过 `GetSlashCommands` / `GetAllWorkflows` 动态构造 `SlashCommandScopeItem`、`RecipeScopeItem` 与 `PathScopeItem` 注入 `SendUserCascadeMessage`，100% 原生生成 `.system_generated/swarm/` 多智能体蜂群并挂载 Go 服务端 `goal_stop` 强校验续跑钩子。
  - **严格行首前缀触发规则与手机端芯片/徽章**：仅消息索引 0 行首空白分隔前缀中的 `/` 命令与 `$skill` 会触发结构化执行（句中提及 `/swarm` 保持普通文本零误触发）；Android 输入框上方实时展示 **`ComposerStructuredTokensRow`** 胶囊芯片栏（含 `/usage` 等琥珀色 **「仅桌面端」** 提示芯片与 `×` 一键移除），已发送用户气泡顶部展示高对比度命令徽章；Agent CLI 新增 `task message --id <id> --prompt <text>` 会话续发，并在 `task status` / `task output` 暴露 `activatedCommands`、`swarmState` 与 `goalState`。
- **Antigravity `ask_question`（`waiting_input`「等回答」）全栈无头问答（v2.3.6 新增）**：
  - **手机端锁屏直达与交互式 `PendingQuestionCard`**：当电脑端 Antigravity 调用 `ask_question` 暂停询问构建或设计选项时，自动向手机推送 **`💬 等待您的回答`**（`question.pending`，附 **「进App回答」** 直达动作）；会话列表与顶栏展示醒目 **「等回答」** 徽章并纳入「待确认」高优筛选，对话流内自动展开 **`PendingQuestionCard`**（支持单题/多题问卷、`1..N` 编号单选/多选、**「推荐」** 高亮角标与 **「其他 / 输入自由文本回答...」** 自定义文本，内置多手机防抢答幂等锁）。
  - **Agent 版一等 `waiting_input` 与 `task answer`**：`task status` 与 `task output` 双接口一致返回完整 `pendingQuestion` Schema；外部 AI Agent 可直接通过 `clawbridge-agent task answer`（`--option` / `--text` / `--input-json` `answers[]`）调用官方 `HandleCascadeUserInteraction` 无头恢复执行，并支持默认关闭（`0`）的三级超时自动选 `(Recommended)` 策略及 `answerHistory` 审计留痕。
- **会话任务结束通知与分级 PIN 安全审批**：每个会话任务执行完成自动推送最新回复摘要到手机通知栏（点击直达对话）；低风险命令支持通知栏快捷批准，高风险命令强制在 App 内通过 **4–6 位安全 PIN** 校验后放行（内外网双模式同等生效）。
- **双客户端独立配额看板**：直观的绿色「剩余额度条」，独立区分 **Codex (OpenAI) 5h / 7d 额度** 与 **Antigravity Gemini / 附赠 Claude 5h / 7d 额度**，附重置倒计时与免费重置券显示。
- **高效会话列表、秒开双层缓存与阅读记忆**：顶部即时搜索、`时间 | 项目` 双视图切换、来源 + 状态筛选、置顶会话、上次阅读位置记忆；内存 + 磁盘双层缓存实现历史对话秒开。
- **实时输出速度与花费预估面板**：对话页底部可折叠实时指标栏，展示解码 TPS、TTFT、端到端 TPS、输出 token、上下文用量与按公开单价折算的预估花费。
- **可靠任务换模型与双向传文件**：5 层防竞态与离线目录缓存保障 Antigravity / Codex 模型稳定切换；支持手机发图与传文件到电脑工作区，聊天内顶部提示横幅 3 秒自动消隐。
- **无感静默托盘**：Windows 端编译为零黑窗托盘程序 `ClawBridgeDesktop.exe`，开机自启，点击托盘图标或按 `Ctrl+Alt+C` 随时呼出双模式控制台。

---

## 远程指令与符号支持矩阵（Remote Command & Symbol Support Matrix）

> **触发位置铁律（Strict Index-0 Leading-Prefix Rule）**：所有 `/` 命令与 `$skill名` **必须位于整条消息最开头的空白分隔前缀序列中**（自动按首次出现顺序去重）；一旦进入普通正文、标题、引用或代码块，句中出现的 `/swarm`、`/goal` 一律作为普通 `{ text }` 发送，**零误触发**。`@相对路径` 可在任意非反引号代码块位置引用当前工作区内真实存在的文件或目录。

| 指令 / 符号类别 | 桌面端手打 | Agent CLI (`task send` & `task message`) | 手机端 (`chat.send`) | 触发位置规则 | 底层 ConnectRPC 载荷与平台级生效证据 | 不支持原因 / 替代方案与运行护栏（无空白项） |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **1. `/swarm`**（原生多智能体蜂群） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/swarm` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `native_swarm`）｜**证据**：`<brain>/<cid>/.system_generated/swarm/{swarm.json,members.json,board.jsonl}` 及子成员独立 `transcript.jsonl` 产生 | 三端全量原生支持；内置递归子代追踪与 Turn-1 `swarm_wait` 防早退护栏（排除常驻 `monitor*`/`narrator*` 守护成员） |
| **2. `/goal`**（长时目标强校验续跑） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/goal` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `icon: "timer"`）｜**证据**：`<ADDITIONAL_METADATA>` 注入 + Go 服务端 `goal_stop` 钩子自动拦截未输出 `<!-- GOAL_COMPLETE -->` 的回合强制续跑 | 三端全量原生支持；Host 同时核验 `GoalState` 与当前轮次 `/goal` 元数据及完成标记，防止短轮次提前结算 |
| **3. 其他 8 个服务端内置系统命令**（`/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`、`/schedule`、`/browser`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`；其中 `/compact` 触发服务端 `CORTEX_STEP_TYPE_CHECKPOINT` 上下文压缩） | 三端全量原生支持，无需替代方案（`GetSlashCommands` 自动解析 `MODEL_PLACEHOLDER_*` 避免 HTTP 500） |
| **4. 服务端技能型 `/` 命令与 `$skillName` 引用**（`/automation`、`/plugin` 及全部已安装全局/工作区/插件 Skill，无论写 `/skill名` 还是 `$skill名`） | ✅ 支持（原生输 `/skill名`） | ✅ 支持（`/skill名` 与 `$skill名` 同效） | ✅ 支持（`/` 与 `$` 候选栏均支持） | **严格行首空白分隔前缀**（桌面原生仅认 `/skill名`；Host/Bridge 自动将行首 `$skill名` 映射为同款 `SLASH_COMMAND_TYPE_SKILL`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`）｜**证据**：`GetSlashCommands` 动态拉取并注入 `<SKILL>` 元数据 | 三端全量原生支持；手机端与 Agent CLI 兼容 `$skill名` 语法糖（未知 `$token` 安全保留为普通文本） |
| **5. 旧版工作流 `/workflow名`**（`.agents/workflows/*.md`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `RecipeScopeItem`（`GetAllWorkflows` → `item.recipe`）｜**证据**：注入 `[Workflow]` 元数据 | 三端全量原生支持；亦可用 `$migrate-workflows` 迁移为标准 `SKILL.md` |
| **6. 工作区文件 / 目录引用 `@相对路径`**（如 `@README.md`、`@docs`） | ✅ 支持 | ✅ 支持（行首 `@` 用 `--prompt-text`） | ✅ 支持（输入 `@` 弹候选） | **消息任意非代码块位置**，仅限工作区内真实存在的路径 | `PathScopeItem`（`item.file` / `item.directory` + `workspaceUrisToRelativePaths`）｜**证据**：`USER_INPUT` 挂载文件/目录作用域并生成 `[File]`/`[Directory]` | 三端全量原生支持；不存在路径、越界路径（`../outside`）、邮箱或 `@coordinator` 自动保留为字面文本 |
| **7. 桌面本地 UI 拦截型命令**（`/feedback`、`/btw`、`/help`） | 🖥️ 仅桌面手打支持 | ❌ 不支持（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持（琥珀色「仅桌面端」芯片；发送报错 `unsupported_slash_command`） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**｜**原因**：逆向 `ui_main.js` 证实三者均在 Electron 前端本地拦截打开弹窗或侧栏问答面板（`intent.type=4`），`LanguageServerService/GetSlashCommands` 无对应服务端定义 | **替代方案**：旁路提问新建独立会话；查帮助运行 `clawbridge-agent --help` 或用 `$antigravity-guide`；产品反馈在桌面窗口提交 |
| **8. `agy` 终端 TUI 专属命令**（`/usage`、`/mcp`、`/skills`） | ❌ 桌面 GUI 不支持 | ❌ 不支持作为会话指令（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持作为会话指令（「仅桌面端」琥珀色芯片；发送报错拦截） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**｜**原因**：Language Server v2.38 `GetSlashCommands` 无此三项（仅 `@mcp`、`@plugins`、`@rules` 作为 `@` 提及存在） | **替代方案**：配额直接在手机端首页四池看板查看（或 `clawbridge-agent status`）；已安装 Skill 通过手机端输入 `$` 候选栏实时查看；插件管理用 `/plugin` |

---

## 系统架构

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ Android 原生 App (Kotlin + Jetpack Compose, minSdk 26)                  │
│  · 前台服务常驻保活 · DoH DNS · 双端剩余配额 · 紧凑会话列表 · PIN 审批  │
└───────────────────────────────────┬─────────────────────────────────────┘
                                    │ WSS (TLS 1.2/1.3, 30s Ping/Pong)
                                    ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ 用户自建 VPS 中继服务 (Node.js + ws + Nginx/Certbot, relay/)             │
│  · 仅做 3 件事：设备鉴权(SHA-256)、6位一次性配对绑定、帧透传与离线缓冲   │
│  · 不存聊天历史、不碰任何 OAuth / API 凭证、不依赖任何第三方托管服务器   │
└───────────────────────────────────▲─────────────────────────────────────┘
                                    │ WSS 主动外连 (断线退避 + 休眠唤醒自愈)
┌───────────────────────────────────┴─────────────────────────────────────┐
│ Windows 桌面桥 (Node.js + WPF 托盘宿主, bridge/)                         │
│  ├─ Antigravity 通道：Hub ConnectRPC + SQLite/Transcript 镜像 + CDP     │
│  ├─ Codex 通道：codex app-server (JSON-RPC 2.0) + thread/fork 续接       │
│  └─ 本地安全层：OAuth Token 仅本机读取配额，高风险命令桥端硬编码拦截     │
└─────────────────────────────────────────────────────────────────────────┘
```

## 仓库结构

```text
ClawBridge/
├── .github/workflows/
│   └── ios-unsigned-ipa.yml      # [iOS 云端构建] GitHub Actions 协议/安全审计、模拟器 XCTest 与未签名 Release .ipa 打包流水线
├── android/                      # [手机版 · 客户端] Android 原生 App (Kotlin + Jetpack Compose)
│   ├── README.md                 # Android 手机端详细安装、配对与内外网设置手册
│   ├── app/src/main/             # 客户端源码 (UI、WebSocket 双通道、Keystore、前台保活服务)
│   ├── app/src/test/             # Robolectric Compose 单元测试与 UI 审计测试
│   └── keystore.properties.example
├── ios/                          # [手机版 · 客户端] iOS / iPadOS 原生 App (Swift 5.9 + SwiftUI, iOS 16.0+)
│   ├── README.md                 # iOS 手机端详细侧载/Xcode 编译、双模配对与使用手册
│   ├── Package.swift             # SwiftPM 六模块核心包 (Protocol / Security / Transport / Core / Platform / UI) + XCTest
│   ├── project.yml               # XcodeGen 工程配置 (ClawBridgeApp 主程序 + Share / Widget / Notification 3 个原生扩展)
│   ├── App/                      # iOS 主应用入口、Info.plist、Entitlements 与 AppIntents 快捷指令
│   ├── Extensions/               # Share / Widget / Notification Service 三大 iOS 原生扩展
│   ├── Sources/                  # Swift 核心源码 (双通道状态机、Keychain + PIN/Face ID、四池配额、符号补全 UI)
│   ├── Tests/                    # 6 组模拟器 XCTest 单元测试套件与黄金协议向量校验
│   ├── TestVectors/              # 跨端共享 Protocol v1 黄金测试向量 (55 种协议帧 · 171 条向量 protocol_v1_vectors.json)
│   ├── Verification/             # 跨平台协议契约审计 (ProtoAudit) 与 35 项静态安全审计/E2E 套件 (E2EHarness)
│   └── scripts/                  # macOS 一键无签名 Release .ipa 打包校验脚本 (build-unsigned-ipa.sh)
├── bridge/                       # [手机版 · 电脑端] Windows 桌面桥与静默托盘控制台
│   ├── README.md                 # Windows 桌面桥详细安装、配置、自启与多手机配对手册
│   ├── src/                      # 15 个核心桥模块 (Antigravity/Codex 驱动、双通道服务) + selftest-{loopback,symbol-manifest,question,slash-commands}.mjs
│   ├── desktop-gui/              # C# WPF 托盘控制台 (ClawBridgeDesktop.exe) + Windows 安装程序源码
│   ├── scripts/                  # 幂等一键安装自启 (install-bridge.ps1) / 卸载 (uninstall-bridge.ps1) / 打包 setup.exe
│   └── config.example.json       # %APPDATA%\clawbridge\config.json 配置模板
├── agent/                        # [Agent 版 · Host + CLI] 供外部 AI Agent 远程驱动本机 Antigravity
│   ├── README.md                 # Agent 版安装配置、凭证/环境变量逐项说明与常用命令手册
│   ├── host/                     # Windows 本机常驻服务 (ClawBridgeAgentHost，ConnectRPC 驱动 + 沙箱 + 审计)
│   ├── cli/                      # 外部 AI Agent 调用端命令行工具 (clawbridge-agent.mjs，纯 JSON 输出)
│   ├── shared/                   # 双端独立令牌编解码 (cbhost1_ / cbag1_)、错误码与 DoH 解析
│   ├── scripts/                  # 幂等一键安装 (install-agent-service.ps1) / 卸载 / 配对签发 / Mock 与 E2E 自测
│   ├── docs/AGENT_EDITION_GUIDE.md # Agent 版架构细节、完整 CLI JSON Schema 与运维参考
│   ├── config.example.json       # %APPDATA%\clawbridge-agent\config.json 配置模板
│   └── .env.example              # Agent 版环境变量模板
├── relay/                        # [共用中继] 自建轻量 WSS 中继服务 (Node.js，手机跨网与 Agent 版共用)
│   ├── README.md                 # VPS 中继部署、端口与域名/IP-TLS 配置、验证与排障手册
│   ├── src/server.mjs            # 中继主程序 (Protocol v1 设备鉴权、一次性配对、帧透传与离线缓冲)
│   ├── src/selftest.mjs          # 中继协议单元测试
│   ├── deploy/deploy.sh          # Ubuntu/Debian 幂等一键部署脚本 (支持免域名 IP 自签 TLS / Nginx / Caddy)
│   ├── deploy/clawbridge-relay.service
│   ├── deploy/nginx-relay.conf.example
│   ├── deploy/Caddyfile.example
│   └── .env.example              # /etc/clawbridge-relay/relay.env 环境变量模板
├── docs/                         # 跨端部署、架构设计、中继迁移与脱敏文档
│   ├── AGENT_DEPLOY.md           # 面向 AI Agent 的结构化一键部署手册 (含判据与排障路径)
│   ├── DEVELOPMENT_GUIDE.md      # 项目里程碑与全功能演进文档
│   ├── DUAL_MODE_DESIGN.md       # 内网直连 / 外网中继双模式连接架构设计
│   ├── RELAY_MIGRATION.md        # 零硬编码更换中继服务器与真机验收清单
│   └── SANITIZATION_REPORT.md    # 开源发布脱敏自查报告
├── design-system/clawbridge/     # 统一深色 UI 设计规范 (MASTER.md)
├── persona.md                    # 桌面桥可选加载的默认会话角色提示词文件 (由 bridge/src/claw-config.mjs 引用)
├── BUILD.md                      # 干净环境全端 (Android / Bridge / Relay / Agent) 从源码构建指南
├── CHANGELOG.md                  # 版本发布与功能/修复更新日志
├── LICENSE                       # MIT License
└── THIRD_PARTY_NOTICES.md        # 第三方开源声明
```

### 各目录与根文件职责对照表

| 目录 / 文件 | 所属版本 | 存放内容与作用 |
| :--- | :--- | :--- |
| [`android/`](./android/) | **Android 手机端** | Kotlin + Jetpack Compose 原生安卓客户端源码、Gradle 构建配置与 Robolectric 单元测试；编译产物为手机安装的 APK。 |
| [`ios/`](./ios/) | **iOS 手机端** | Swift 5.9 + SwiftUI 原生 iOS / iPadOS 客户端（iOS 16.0+，含主 App + Share / Widget / Notification Service 3 个原生扩展）、XcodeGen / SwiftPM 工程、模拟器 XCTest 及跨平台协议与静态安全审计套件；编译产物为支持侧载或重签名的 `.ipa`。 |
| [`.github/workflows/ios-unsigned-ipa.yml`](./.github/workflows/ios-unsigned-ipa.yml) | **iOS 云端 CI 打包** | GitHub Actions 自动化工作流：在 `ubuntu-latest` 运行跨平台协议向量与静态安全审计，并在 `macos-15` 执行 6 组模拟器 XCTest 后自动打包产出未签名 Release `.ipa` 与 SHA-256 校验值。 |
| [`bridge/`](./bridge/) | **Windows 电脑端（手机版被控端）** | 供手机连接的 Windows 桌面桥（Node.js 核心服务 + C# WPF 托盘程序 `ClawBridgeDesktop.exe` + 计划任务一键安装/卸载脚本），负责同时对接本地 Antigravity 与 Codex CLI。 |
| [`agent/`](./agent/) | **Agent 版（电脑端 Host + 外部调用端 CLI）** | 供外部 AI Agent 远程操控本机 Antigravity 的独立套件：`agent/host/` 运行在 Windows 电脑后台（`ClawBridgeAgentHost`），`agent/cli/` 部署在云端/外部机器供 AI Agent 通过 JSON CLI 下发项目与任务指令。 |
| [`relay/`](./relay/) | **VPS 中继服务（手机版跨网 + Agent 版共用）** | 部署在公网 Linux VPS 上的轻量 WSS 转发服务及 `deploy.sh` 幂等一键部署脚本；仅负责 SHA-256 令牌鉴权、6 位配对码交换与按 `pairId` 隔离转发，不存储明文聊天记录，手机通道与 Agent 通道并行互不干扰。 |
| [`docs/`](./docs/) | **通用文档** | 存放面向 AI Agent 的一键自动部署手册（[`AGENT_DEPLOY.md`](./docs/AGENT_DEPLOY.md)）、双通道架构设计、中继迁移指南与开源脱敏报告。 |
| [`design-system/`](./design-system/clawbridge/MASTER.md) | **Android 手机端设计规范** | 定义移动端色彩 Token、卡片层级、排版与交互规范（`MASTER.md`）。 |
| [`persona.md`](./persona.md) | **Windows 电脑端辅助配置** | 桌面桥可选注入的会话人设提示词模板（保持在仓库根目录以兼容 `bridge/src/claw-config.mjs` 默认相对路径解析）。 |
| [`BUILD.md`](./BUILD.md) / [`CHANGELOG.md`](./CHANGELOG.md) | **全仓库通用** | 干净机器从零编译四端代码的构建手册，以及各版本演进记录。 |

---

## 从零搭建全流程（两种模式均可单独使用）

> 更详细的保姆级图文式步骤与全功能说明书请阅读：**[docs/DEVELOPMENT_GUIDE.md](./docs/DEVELOPMENT_GUIDE.md)**。
> - **如果你只在局域网/同一 Wi-Fi 下使用**：**直接跳过第 1 步**，装好第 2 步电脑端与第 3 步手机端后，在两端顶部点击 **「⚡ 内网直连」** 输入 6 位配对码即可！

### 第 1 步：在自己的 VPS 部署中继服务（仅外网模式需要 · 免域名 IP 直连）

#### 1.1 VPS 最低要求与准备
- **最低配置**：1 vCPU / 512 MB–1 GB RAM / 10 GB 硬盘（中继内存占用仅 ~30 MB）
- **操作系统**：Ubuntu 22.04 / 24.04 或 Debian 12，拥有**独立公网 IPv4 地址**（**不需要购买域名！**）
- **云厂商安全组 / 防火墙放行端口**：
  - **免域名公网 IP 模式（默认推荐）**：放行 **`TCP 8443`**（或你通过 `--port` 指定的端口）及 `TCP 22`（SSH）
  - *(可选) 若使用自己的域名模式*：放行 `TCP 80` 与 `TCP 443`

#### 1.2 一条命令免域名部署（自动识别公网 IPv4 + 自动签发 10 年期自签 TLS 加密证书）

SSH 登录 VPS 后执行：

```bash
git clone https://github.com/Dva-NO1/ClawBridge.git
cd ClawBridge/relay/deploy

# 免域名直接部署！（自动识别 VPS 公网 IPv4 并监听 wss://<VPS_IP>:8443）
sudo bash deploy.sh
```

> 可选参数：
> - `--ip 203.0.113.10 --port 8443`：手动指定公网 IPv4 与监听端口（如 `--port 443`）
> - `--domain relay.yourdomain.com --email you@yourdomain.com`：如果你已有域名，可切换为 Nginx + Let's Encrypt 证书模式
> - `--domain relay.yourdomain.com --proxy caddy`：使用 Caddy 自动签发域名证书

#### 1.3 验证中继就绪

```bash
sudo systemctl status clawbridge-relay
curl -k https://127.0.0.1:8443/healthz
# 预期返回：{"ok":true,"service":"clawbridge-relay","v":1,"tls":true,"uptimeSec":...}
```

---

### 第 2 步：安装并配置 Windows 桌面桥

**前置条件**：Windows 10/11、Node.js ≥ 22、本地已安装 Antigravity 和/或 Codex CLI。

- **方式 A（推荐，直接安装）**：前往 [GitHub Releases](https://github.com/Dva-NO1/ClawBridge/releases/latest) 下载 `ClawBridge-v2.1.0-windows-setup.exe`，双击一键安装到 `%LOCALAPPDATA%\ClawBridge`（自动创建桌面快捷方式与登录自启）。
- **方式 B（从源码安装）**：在 PowerShell 进入仓库根目录执行一键安装脚本（自动安装依赖、生成 `%APPDATA%\clawbridge\config.json`、编译 `ClawBridgeDesktop.exe` 并注册登录自启计划任务）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1
   ```
2. **双通道默认常开（按需配置外网地址即可）**：
   - **内网直连通道**：安装启动后**默认自动开启**（监听 `0.0.0.0:18791` + UDP `18792`），左侧卡片直接显示 6 位内网配对码，若仅在局域网使用无需任何额外配置；
   - **外网中继通道**：在右侧卡片「外网中继地址」填入你的 VPS 公网 **`IP:8443`**（如 `203.0.113.10:8443`，会自动补全 `wss://` 并自动开启自签 TLS 证书适配）→ 点击 **「保存并应用」**，此后电脑端内网与外网同时在线待命。
3. 命令行查看运行状态与当前 6 位配对码（源码安装方式）：
   ```powershell
   node --no-warnings .\bridge\src\index.mjs --show-pair-code
   ```

---

### 第 3 步：安装 Android App

- **方式 A（推荐，直接安装）**：前往 [GitHub Releases](https://github.com/Dva-NO1/ClawBridge/releases/latest) 下载 `ClawBridge-v2.1.0-android.apk` 并直接安装到手机。
- **方式 B（从源码自行构建）**：详见完整构建说明 [BUILD.md](./BUILD.md)。简要命令：

```bash
cd android
# 调试版（可直接安装测试）
./gradlew assembleDebug
# 或配置 keystore.properties 后构建签名正式版
./gradlew assembleRelease
```

安装 APK 到手机后：
1. **选择你的模式**：
   - **内网直连模式**：同一 Wi-Fi 下点击顶部大开关 **「内网直连」**，3 秒内自动发现电脑并提示输入 6 位内网配对码；
   - **外网中继模式**：进入底部 **「设置」** → 在「外网中继服务器」直接填入 VPS 的 **`203.0.113.10:8443`** → 点击 **「保存中继设置并重连」**（自动开启自签 TLS 兼容并跳回首页）。
2. **建议开启后台保活**（国产 ROM 如 HyperOS / MIUI / ColorOS）：在设置页「后台保活配置」中依次开启「忽略电池优化（无限制）」、「后台自启动」与「锁屏/悬浮通知」。

---

### 第 4 步：6 位配对码绑定联调

1. 在电脑端桌面控制台（托盘单击呼出）或终端 `--show-pair-code` 查看 **6 位一次性配对码**（10 分钟内有效，用完即废）；
2. 在手机 App 首页输入该 6 位数字 → 点击 **「立即配对」**；
3. 顶部状态变为 **「已直连 · 桌面在线」** 即完成绑定，后续打开 App 自动秒连，无需重复配对。

---

## 日常使用手册

- **首页**：查看连接延迟、完整中继地址、待确认审批事项，以及 Codex / Antigravity 双客户端 5h & 7d 绿色剩余额度条。
- **会话列表**：顶部输入关键词即时过滤（标题/项目/模型/预览/编号）；右上分段切换 **`时间 | 项目`** 视图；支持来源与状态筛选（`waiting_input` 会话显式标注 **「等回答」** 并优先置前）；**长按任意会话行**可置顶或取消置顶。
- **聊天页**：点进会话自动定位到上次阅读位置；遇到 Antigravity `ask_question` 提问时自动展开 **`PendingQuestionCard`**（支持点选 `1..N` 编号选项或输入自定义自由文本一键提交）；顶栏可实时切换模型；底栏支持 `/` `$` `@` 符号补全、快捷指令、发图片、传文件；消息中的文件/安装包路径可直接点击下载到手机。
- **审批与 PIN**：在设置页配置 4–6 位安全 PIN；所有高风险命令必须通过 PIN 校验才会下发桌面端执行。
- **更换中继服务器**：无需改代码或重编 APK，详见 [docs/RELAY_MIGRATION.md](./docs/RELAY_MIGRATION.md)。

### 高频场景快速实操速查（手机端 & Agent CLI）

#### A. 手机端：发送原生 `/swarm`、`/goal`、`$skill`、`@file` 与回答 `ask_question`
1. **在对话输入框触发原生结构化指令（严格行首前缀规则）**：
   - 点开 Antigravity 会话输入框，在**消息最开头（或行首连续空格后）**输入 `/`、`$`、`@` 即可连点候选（点选自动补空格），例如：
     ```text
     /swarm /goal $ui-ux-pro-max 检查 @README.md 并优化首页交互层次
     ```
   - **行首才触发、句中零误触**：只有消息开头空白分隔前缀中的 `/` 命令与 `$skill` 会通过双步 ConnectRPC 注入原生 `SlashCommandScopeItem` / `RecipeScopeItem`；正文或代码块内提及 `/swarm`、`/goal` 一律按普通文字发送。Android 输入框上方会实时展示结构化胶囊芯片（可点 `×` 移除），发送后用户气泡顶部渲染高对比度命令徽章。
   - **桌面 / `agy` TUI 专属命令替代方式**：`/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 无服务端会话 RPC（Android 输入框显示琥珀色「仅桌面端」芯片，发送会被桥端以 `unsupported_slash_command` 拦截并恢复草稿）。在手机上查配额直接看 **「首页」四池绿色额度条**，查已装技能直接在输入框敲 **`$`**，管插件发 **`/plugin`**，旁路提问点 **`+ 新建`**。
2. **在手机上无头回答 `ask_question`（`waiting_input`「等回答」）**：
   - 当电脑端 Antigravity 调用 `ask_question` 暂停时，手机会收到 **`💬 等待您的回答 · <项目名>`** 推送通知（点 **「进App回答」** 直达会话，会话列表亦标注醒目 **「等回答」** 徽章）。
   - Android 对话流底部会自动展开 **`PendingQuestionCard`**（若上滑历史消息可点顶部跳转条一键定位）：直接点选 `1..N` 单选/多选选项（带 **「推荐」** 角标）或在 **「其他 / 输入自由文本回答...」** 填写自定义方案后点击 **「提交回答」**，即可经 `HandleCascadeUserInteraction` 无头恢复电脑继续执行（请勿用底部普通聊天框回复挂起的选择题）。iOS 客户端协议层完整支持 55 类协议帧与 `question.pending` 通知，详见 [ios/README.md](./ios/README.md)。

#### B. Agent 版 CLI：派发 `/swarm /goal`、轮询回答 `waiting_input` 与 `task message` 会话续发
```bash
# 1. 派发携带原生 /swarm + /goal + @工作区文件 的异步任务（可选 --auto-answer-minutes 超时自动选推荐项，默认 0 关闭）
node agent/cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal 按 @README.md 完成模块拆分与单测" \
  --auto-answer-minutes 5 \
  --pretty

# 2. 轮询进度（查看 activatedCommands / swarmState / goalState；若 status === "waiting_input" 则读取 pendingQuestion）
node agent/cli/clawbridge-agent.mjs task status --id <taskId> --pretty

# 3. 当处于 waiting_input 时，无头回答单选、逗号多选或自定义自由文本
node agent/cli/clawbridge-agent.mjs task answer --id <taskId> --option 1 --pretty
node agent/cli/clawbridge-agent.mjs task answer --id <taskId> --option 1,3 --pretty
node agent/cli/clawbridge-agent.mjs task answer --id <taskId> --text "使用自定义构建参数" --pretty

# 4. 在同一任务原会话内续发结构化指令或追问（支持自动重激活已 completed 的任务）
node agent/cli/clawbridge-agent.mjs task message --id <taskId> --prompt "/learn 归纳本次架构约定" --pretty

# 5. 取回完整回复、answerHistory 回答审计链与工作区文件 SHA-256 变更清单
node agent/cli/clawbridge-agent.mjs task output --id <taskId> --pretty
```

---

## 常见问题 (FAQ)

1. **首次打开 App 显示「请先配置中继地址」？**
   开源版默认地址为占位符 `wss://relay.example.com`，不会自动连接任何公共服务器。请先完成第 1 步在自己的 VPS 部署中继，再到 App 设置页与桌面桥填写你自己的 `wss://relay.yourdomain.com`。
2. **手机给 Codex 发消息时提示被电脑端占用？**
   Codex 的 `app-server` 使用系统级单写入者文件锁。当电脑端 Codex 客户端锁住某条会话时，ClawBridge 会自动调用官方 `thread/fork` 无损继承上下文创建续接会话并在原窗口无缝展示回复；对于未被桌面端锁定的会话则直接原地写入。
3. **息屏或切后台后收不到推送？**
   请在 App「设置 → 后台保活配置」中将省电策略设为「无限制」并开启自启动与锁屏通知权限；即使手机完全断网，中继也会 FIFO 离线暂存最多 200 条通知，重连后按序补发。
4. **如何确认开源版能否在本地跑通？**
   无需公网 VPS，直接运行桌面桥回环/符号清单/结构化斜杠命令/`ask_question` 专项自测及 Agent 版离线 Mock 自测，即可零外网验证全链路：
   ```bash
   node bridge/src/selftest-loopback.mjs
   node bridge/src/selftest-symbol-manifest.mjs
   node bridge/src/selftest-slash-commands.mjs
   node bridge/src/selftest-question.mjs
   npm --prefix agent run selftest:mock
   ```

---

## 文档导航

### 分端详细使用手册与 AI 一键部署

- **[docs/AGENT_DEPLOY.md](./docs/AGENT_DEPLOY.md)** — 面向 AI Agent 的结构化一键部署手册（环境检查、幂等脚本、每步成功判据与排障路径）
- **[android/README.md](./android/README.md)** — Android 手机端使用手册（APK 安装/自编译、内网直连与外网中继设置、配对与常见问题）
- **[ios/README.md](./ios/README.md)** — iOS / iPadOS 手机端使用手册（免 Mac 云端打包未签名 `.ipa` 侧载 / Xcode 源码编译、内网直连与外网中继设置、配对与常见问题）
- **[bridge/README.md](./bridge/README.md)** — Windows 电脑端桌面桥手册（一键安装、双通道配置、多手机配对、开机自启与卸载）
- **[agent/README.md](./agent/README.md)** — Agent 版使用手册（Host 与 Caller CLI 安装、凭证与环境变量逐项说明、AI 派单示例）
- **[agent/docs/AGENT_EDITION_GUIDE.md](./agent/docs/AGENT_EDITION_GUIDE.md)** — Agent 版深入指南（零中继改动原理、CLI 全命令 JSON Schema 与安全沙箱边界）
- **[relay/README.md](./relay/README.md)** — VPS 中继部署手册（免域名 IP 直连 / Nginx / Caddy 域名 WSS 部署、端口矩阵与各端填法）

### 架构、构建与历史文档

- [CHANGELOG.md](./CHANGELOG.md) — 版本发布与功能/修复更新日志
- [BUILD.md](./BUILD.md) — Android APK / Windows 托盘程序 / 中继服务干净环境构建说明
- [docs/DUAL_MODE_DESIGN.md](./docs/DUAL_MODE_DESIGN.md) — 内网直连 / 外网中继双模式连接架构设计
- [docs/DEVELOPMENT_GUIDE.md](./docs/DEVELOPMENT_GUIDE.md) — 项目里程碑与架构演进开发文档
- [docs/RELAY_MIGRATION.md](./docs/RELAY_MIGRATION.md) — 零硬编码更换中继服务器与真机验收清单
- [docs/SANITIZATION_REPORT.md](./docs/SANITIZATION_REPORT.md) — 开源发布脱敏自查报告
- [design-system/clawbridge/MASTER.md](./design-system/clawbridge/MASTER.md) — Android 客户端深色 UI 设计规范
