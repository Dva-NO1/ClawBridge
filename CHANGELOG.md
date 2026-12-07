# Changelog

All notable changes and bug fixes to **ClawBridge** are documented in this file.

---

## [v2.3.7] - 2026-12-07

### Added & Fixed (新增特性与核心修复)
- **远程原生斜杠命令（`/swarm`、`/goal` 等）、`$skill` 技能与 `@file` 作用域结构化协议全栈打通（Agent 版 + 桌面桥 + Android）**：
  - **修复远程纯文本发送 `/swarm`、`/goal` 无法激活平台级原生机制的问题**：逆向实证 `ConversationService/CreateConversation` 的 `prompt` 字段（`jetski.product.v1.Content`）不支持携带 `ContextScopeItem`（`slashCommand`、`file`、`directory`、`recipe`）。现全面升级为「无 `prompt` 创建会话 / `StartCascade`（`workspaceUris: [wsUri]`）+ 动态查询 `LanguageServerService/GetSlashCommands`（自动通过 `GetCascadeModelConfigData` 解析 `MODEL_PLACEHOLDER_*`）与 `GetAllWorkflows` + 调用 `SendUserCascadeMessage` 注入结构化 `TextOrScopeItem[]`（`MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION`）」标准双步协议：
    - **`/swarm` 原生蜂群激活**：注入 `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `native_swarm`），远端真实生成 `<brain>/<cid>/.system_generated/swarm/{swarm.json,members.json,board.jsonl}` 与各子成员独立 `transcript.jsonl`。
    - **`/goal` 服务端强校验续跑激活**：注入 `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `icon: "timer"`），激活 Antigravity Go 服务端 `goal_stop` 钩子自动拦截未输出 `<!-- GOAL_COMPLETE -->` 的回合、注入 `Stop hook blocked termination` 系统消息强制续跑直至目标达成。
    - **全量支持其他 8 个服务端系统命令、`$skillName`、旧版 `/workflow` 与 `@相对路径`**：支持 `/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`（服务端 `CORTEX_STEP_TYPE_CHECKPOINT` 上下文压缩）、`/schedule`、`/browser`；自动将行首 `$skill名` 映射为 `SLASH_COMMAND_TYPE_SKILL`；支持 `.agents/workflows/*.md`（`RecipeScopeItem`）及非反引号内真实存在的工作区 `@相对路径`（`PathScopeItem` `item.file` / `item.directory`）。
  - **严格行首前缀触发规则（Index-0 Leading-Prefix Rule）与桌面专属命令显式拦截**：
    - 仅消息开头的空白分隔前缀中的 `/` 命令与 `$已知Skill` 会转换为结构化命令项（按首次出现顺序去重）；一旦进入普通正文、标题、引用或代码段，句中出现的 `/swarm`、`/goal` 一律保持普通 `{ text }` 字面量，**零误触发**。
    - 对无服务端定义的桌面 UI 拦截命令（`/feedback`、`/btw`、`/help`）与 `agy` 终端 TUI 专属命令（`/usage`、`/mcp`、`/skills`）实施前置拦截报错（Agent CLI 返回 `UNSUPPORTED_SLASH_COMMAND` 退出码 `2`；桌面桥 `chat.ack` 返回 `code: "unsupported_slash_command"`），绝不静默伪造为普通文本。
  - **Agent 版（`agent/` / `clawbridge-agent`）新增 `task message` 会话续发指令、`/swarm` + `/goal` 防早退护栏与状态可观测字段**：
    - 新增 `clawbridge-agent task message --id <task_id> --prompt <text-or-@file> [--prompt-file <file>] [--prompt-text <text>] [--model <model>]`（`command: "task.message"`），支持向已有运行中或已结束任务的原会话投递结构化追问（自动重激活终态任务并合并 `filesChanged` 快照差分；若目标处于 `waiting_input` 则返回 `TASK_WAITING_INPUT` 退出码 `8` 引导先执行 `task answer`）。
    - `task send`、`task message`、`task status` 与 `task output` 统一暴露 `activatedCommands`（`string[]`）、`swarmState`（蜂群成员数、活跃 Worker 数、看板消息序号与 `[done]` 状态）及 `goalState`（`STATE_ACTIVE` / `STATE_COMPLETED` / `STATE_CANCELLED`、完成标记与续跑次数）。
    - 内置 SQLite 递归子代查询、`/swarm` Turn-1 `swarm_wait` 空闲防早退护栏（排除常驻 `monitor*` / `narrator*` 守护成员）与 `/goal` 未闭合完成标记防早退护栏（含 20 轮全树静默安全逃生阀），配套 `selftest-mock.mjs` Suite `(h)` 全量通过。
  - **桌面桥（`bridge/`）与 Android 手机端（`android/`）结构化芯片与指令徽章体验升级**：
    - 桌面桥 `session.stream` 用户消息新增 `commands: string[]` 回显字段，自动将服务端回显的 `@[relPath]` / `@[absPath]` 归一化为清爽 `@relPath`，并在包含结构化作用域项时禁止降级为纯文本通道；新增 `bridge/src/selftest-slash-commands.mjs` 5 组专项自测全部通过。
    - Android 输入框上方新增 **`ComposerStructuredTokensRow`** 结构化胶囊芯片栏（区分 `/swarm`、`/goal`、普通 `/命令`、`$skill`、`@file` 及 `/usage` 等琥珀色 **「仅桌面端」** 警示芯片，支持点击 `×` 一键移除）；已发送用户气泡顶部新增 **`UserMessageBubble`** 高对比度命令/技能徽章行（支持 `SessionDetailCache` 双层缓存秒开与 `$skill <-> /skill` 乐观气泡无感去重，86 项单元测试全绿）；iOS 客户端（搭配 `v2.3.7` 桌面桥）亦通过 `/` `$` `@` 候选补全与 `chat.send` 原生触发同款结构化指令并在 `unsupported_slash_command` 时自动回滚草稿。
  - **全端使用文档与远程指令支持矩阵同步完善**：更新 `README.md`、`agent/README.md`、`agent/docs/AGENT_EDITION_GUIDE.md`、`android/README.md`、`ios/README.md`、`bridge/README.md` 与 `docs/AGENT_DEPLOY.md`，补齐从零上手命令、UI 操作步骤、8 类远程指令支持矩阵与退出码排障速查。

---

## [v2.3.6] - 2026-12-07

### Added & Improved (新增特性与体验升级)
- **Antigravity `ask_question`（`waiting_input`）全栈无头检测与交互回答（Agent 版 + 桌面桥 + Android + 跨平台协议向量）**：
  - **底层 ConnectRPC 无头读写引擎（零桌面 UI / 键鼠模拟）**：针对 Antigravity 在 `ask_question` 挂起期间顶层 `CascadeRunStatus` / `RunState` / SQLite `not_fully_idle` 仍保持 `RUNNING` 的机制，直接接入本地 Hub `LanguageServerService/GetAllCascadeTrajectories`（带 `GetCascadeTrajectory` 回退与双 CSRF 校验头）精准捕获 `CORTEX_STEP_STATUS_WAITING` 工具执行步，并通过 `LanguageServerService/HandleCascadeUserInteraction` 无头回填单选/多选 `selectedOptionIds` 或自定义自由文本 `writeInResponse`。
  - **Agent 版（`agent/` / `clawbridge-agent`）一等 `waiting_input` 状态、`task answer` 与超时自动回答策略**：
    - `task status` 与 `task output` 双接口同步暴露 `status: "waiting_input"` 与完整 `pendingQuestion` Schema（`questionId`、`stepIndex`、`allowFreeText`、`questions[]`、`isMultiSelect`、`recommendedOption` 及 `1..N` 编号 `options[]` 的 `title`/`description`/`isRecommended`），`projects delete` 对 `waiting_input` 项目实施 `PROJECT_BUSY`（退出码 `7`）保护。
    - 新增 `clawbridge-agent task answer --id <task_id> [--option <N> | --text <freeText>] [--question <idx>] [--question-id <qid>]`（支持逗号分隔多选 `--option 1,3` 与多题 `--input-json` `answers[]`），提供确定性错误退出码：`2`（`INVALID_ARGS`）、`7`（`TASK_NOT_FOUND`）、`8`（`TASK_ALREADY_FINISHED` / `TASK_NOT_WAITING_INPUT`）。
    - 新增默认关闭（`0`）的三级超时自动回答策略（`config.json` `autoAnswerRecommendedMinutes`、环境变量 `CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES`、`task send --auto-answer-minutes <min>`），内置无推荐项绝不盲猜的 `AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION` 安全护栏，并在 `task output` 中完整记录 `autoAnswered`、`autoAnsweredCount` 与 `answerHistory[]` 审计轨迹。
  - **桌面桥（`bridge/`）实时问题快照、`question.pending` 推送与多手机幂等锁**：
    - `session.stream`（`mode: "snapshot"`）新增 `pendingQuestion` 字段并将会话状态标为 `"waiting_input"`；首次发现待回答问题自动推送 `event.notify`（`category: "question.pending"`，标题 `💬 等待您的回答 · <项目>`），且保留回答后 `waiting_input -> done` 的完成推送。
    - 新增 `session.question.answer` → `session.question.ack` 协议处理与多手机同步防抢答锁（重复回答返回 `ok: false, code: "already_answered"`），配套 `bridge/src/selftest-question.mjs` 7 项自动化自测全部通过。
  - **Android 手机端（`android/`）锁屏直达通知、「等回答」徽章与交互式 `PendingQuestionCard`**：
    - 新增 `question.pending` 系统通知与 **「进App回答」** 直达会话动作；首页待办计数、软件卡片等待计数、`SessionStatusFilter.WAITING`（「待确认」筛选）与会话行/详情顶栏全面支持 **「等回答」** 状态展示，且 `SessionDetailCache` 支持 `pendingQuestion` 双层持久化 `0ms` 秒开。
    - 对话详情流新增自动滚入视野的 **`PendingQuestionCard`** 与顶部 **`PendingQuestionJumpStrip`** 跳转条，支持单题/多题、`1..N` 编号单选/多选、**「推荐」** 高亮角标与 **「其他 / 输入自由文本回答...」** 自定义文本提交（含 4 项 `PendingQuestionCardTest` Robolectric Compose 与协议往返测试）。
  - **跨端 Protocol v1 黄金测试向量升级至 55 种消息类型（171 条黄金测试向量）**：同步扩展 `ios/` 协议枚举、载荷模型、分发器与 `ProtoAudit` 跨端契约审计，保持三端协议 100% 严格对齐。

---

## [v2.3.4] - 2026-12-05

### Added & Improved (新增特性与体验升级)
- **手机端对话输入框新增与桌面端一致的 `/`、`$`、`@` 符号触发候选自动补全**：
  - **桥接端单接口动态提供三类实时清单（`symbol.manifest.get` → `symbol.manifest.data`）**：不写死静态技能或文件，每次打开会话或点击右上角刷新时动态扫描桌面内置与工作流命令（`/`）、已安装 Skill 名称与一句话说明（`$`，新增技能刷新即见无需重新发版）、以及当前工作区相对路径文件列表（`@`，自动过滤 `node_modules`/`.git` 与敏感证书）。
  - **光标级连选插入与断网本地缓存兜底**：行首或空格后输入 `/`、`$`、`@` 立即在输入框上方弹出候选栏并支持前缀实时过滤（无匹配明确提示「无匹配」），点选自动插入完整令牌与尾随空格且不收起软键盘，支持 `/swarm /goal $skill` 顺畅连选；断网离线时仍可编辑草稿并从本地持久化缓存（或内置 15 条默认命令清单）弹出候选。
- **安卓端会话页（`SessionsScreen`）桌面软件切换与状态筛选视觉层级重构**：
  - 将桌面软件切换升级为品牌化主视觉卡片（**反重力 `Antigravity` / `Codex` `OpenAI CLI`** + `全部 (N)` 胶囊，带实时运行/待确认呼吸状态点与选中高亮顶边），将次级状态筛选重构为无边框轻量下划线标签栏（`全部状态 / 进行中 / 待确认 / 已完成`），一眼区分桌面软件与会话状态。
- **多手机（Android + iOS 混搭）同时在线支持**：
  - 中继与电脑桥全面升级按 `phoneId` 独立维护多设备会话路由、单会话写锁与只读实时流镜像、`chat.send` 严格串行化与审批幂等去重，多台手机/平板同时在线互不顶替。

---

## [v2.2.2] - 2026-12-04

### Fixed (问题修复)
- **彻底修复已连接状态下将 App 划到后台再切回时偶发“电脑端未开启内网模式 / 连接失败”假断线需手动重连的问题**：
  - **内网 `LanTransport` 升级为常驻无感自愈循环**：消除与外网 `RelayTransport` 的行为不对称——当手机在后台被国产系统（如小米 HyperOS / MIUI Millet 冻结器）挂起导致连接中断时，不再误挂红字报错退出，而是保持静默重连待命，消除“电脑未开启内网模式”误报。
  - **`MainActivity.onResume` 切回前台 `0ms` 即刻唤醒与半开僵死连接探测**：回到前台瞬间主动校验底层连接并补偿解冻期系统防火墙延迟（`0ms / 250ms / 550ms` 快速自愈），无需手动点连接即可在百毫秒内无感恢复在线。
  - **双卡 5G + Wi-Fi 同开强制绑定物理 Wi-Fi 网卡 `SocketFactory`**：当手机开启「WLAN + 5G 双网加速」或本地 VPN 时，强制将内网探测与 WebSocket 绑定至物理 `TRANSPORT_WIFI / ETHERNET` 网卡，防止流量误走移动数据网卡导致局域网 IP 连接失败。
  - **桌面端 `LanServer` 放宽后台心跳容忍度**：心跳窗口调优至 `35s + 25s` 并启用系统级 TCP KeepAlive，避免短暂切出回消息即被踢断。

---

## [v2.2.1] - 2026-12-03

### Fixed (问题修复)
- **修复反重力客户端升级（`2.35.2+`）后手机端查不到 Gemini 配额的问题（`bridge/src/google-quota.mjs`）**：
  - 升级主通道直接接入本机运行中反重力客户端内置 Hub 原生 ConnectRPC 接口（`RetrieveUserQuotaSummary` + `GetUserStatus`），由反重力客户端自身维护官方登录态自动续期，彻底解决旧版外部静态 OAuth `access_token` 过期报 `HTTP 401` 及残缺缓存导致 Gemini 5h/7d 配额丢失的问题。
  - 新增配额分组残缺响应防覆盖保护与重置时间文本兜底解析（当后端返回过期 `resetTime` 时自动从描述提取真实倒计时）。
- **新增手机端对话输入框按会话草稿持久化缓存与发送气泡防闪烁保护**：
  - `SettingsStore.kt` 与 `SessionDetailScreen.kt` 新增内存 + `SharedPreferences` 双层草稿持久化，退出对话重新进入或重启 App 均 `0ms` 原样恢复未发完的输入内容，仅在发送成功后清空；会话列表同步显示橙色 `[草稿]` 提示。
  - `MonitorRepository.kt` 新增乐观发送气泡保护窗口，防止后台轮询快照在磁盘日志落盘前短暂冲掉刚发出的用户消息。
- **修复 `ClawBridgeDesktop.exe` 被复制到下载目录或桌面单独双击时找不到 `src/index.mjs` 的问题**：
  - 桥端启动自动写入 `%APPDATA%\clawbridge\bridge-root.txt` 锚点，桌面控制台支持跨目录自动定位桥工程根目录。

---

## [v2.2.0] - 2026-11-26

### Added & Improved
- **手机端新增「Wi-Fi / 5G·4G 智能随网自动切换」（彻底解决频繁出门手动来回切换痛点）**：
  - **连上 Wi-Fi 自动优先切内网**：实时监听系统底层物理承载网络（穿透 Clash / Sing-box 等本地 VPN TUN 识别真实 Wi-Fi 与蜂窝网），手机连上 Wi-Fi 时主动切换为 **「⚡ 内网直连」** 秒连局域网电脑。
  - **外部陌生 Wi-Fi 智能回退外网**：当在咖啡厅、公司等没有家里电脑的外部 Wi-Fi 下自动探测未发现电脑（约 3 秒快速探测）且已配置外网中继时，自动平滑回退至 **「🌐 外网中继」** 并记住该 Wi-Fi 状态避免反复横跳；回到家里 Wi-Fi 后立即自动恢复内网直连。
  - **变成 5G / 4G 移动网立即自动切外网**：走出家门 Wi-Fi 断开切换至 5G / 4G 蜂窝网络时，450ms 防抖后自动切换为 **「🌐 外网中继」** 无感续接。
  - **顶部一键开关与临时手动固定支持**：双模顶栏新增实时网络状态条与 **「智能随网: 开/关」** 快捷胶囊，支持手动点击临时固定当前网络通道（下次换网自动恢复），也可在「设置」页随时全局开关。

---

## [v2.1.0] - 2026-11-26

### Improved
- **电脑端升级为「内外网双通道默认同时常开待命」（零手动切换）**：
  - 桥端启动后默认**同时开启**内网直连监听（`ws://0.0.0.0:18791` + UDP `18792`）与外网中继连接（配置外网地址时），无需在电脑上手动切换模式。
  - **访问方式完全由手机端决定**：在家手机点「内网直连」即刻走局域网 `1ms` 极速通道；出门在外手机点「外网中继」即刻经 VPS 远程接入，电脑全程无需任何操作。
  - Windows 桌面控制台（`ClawBridgeDesktop.cs`）重做为**左右双通道同屏常开看板**，同时展示内网 IP/配对状态与外网连接/配对状态，并实时高亮手机当前正在使用的通道。

---

## [v2.0.1] - 2026-11-26

### Added & Improved
- **外网中继支持纯 VPS 公网 IPv4 免域名直连**：
  - `relay/src/server.mjs` 新增原生 `node:https`（`RELAY_TLS_CERT` / `RELAY_TLS_KEY`）WSS 支持，无需依赖 Nginx/Caddy 反向代理即可直接对外提供 TLS 1.2/1.3 加密中继。
  - `relay/deploy/deploy.sh` 默认升级为**免域名公网 IPv4 模式**（直接运行 `sudo bash deploy.sh` 自动检测公网 IPv4、自动生成 10 年期 `SAN=IP:<VPS_IP>` 自签 TLS 证书、注册 `systemd` 并输出 `wss://<VPS_IP>:8443` 及 SHA-256 指纹），同时完整保留 `--domain` 域名证书模式。
  - Windows 桌面控制台与 Android 客户端新增**裸公网 IPv4 自动识别与自签 TLS 自动适配**：直接输入 `203.0.113.10:8443` 保存即可自动补全 `wss://` 并自动开启自签 TLS 兼容；未配置外网时保持安静待命，确保**内网直连与外网中继两种模式均可完全独立单独使用**。
- **重写超详细全流程搭建与使用手册（`docs/DEVELOPMENT_GUIDE.md` & `README.md`）**：
  - 详细覆盖「纯内网独立搭建（1 电脑 + 1 手机）」、「纯外网免域名搭建（1 VPS + 1 电脑 + 1 手机）」、「双模式混合切换」及全部功能使用与排障指南。

---

## [v2.0.0] - 2026-11-26

### Added (新增功能)
- **双模式连接（内网直连 LAN / 外网中继 WAN）**：
  - **内网直连模式（免 VPS 服务器、毫秒级低延迟）**：新增桥端 `LanServer`（`bridge/src/lan-server.mjs`，默认监听 `ws://0.0.0.0:18791`）与 UDP `18792` 零依赖局域网广播发现（`CLAWBRIDGE_DISCOVER v1`），自动过滤虚拟网卡/TUN 代理网卡识别物理局域网 IP；手机端 `LanTransport` 强制绕过系统代理直连局域网，已配对设备记住上次 IP 优先快连，DHCP 换 IP 自动回退广播发现，并提供手动输入 IP 兜底。
  - **独立内网安全鉴权与 Keystore 存储**：内网模式采用独立的 6 位 10 分钟轮换配对码（`lan-pairing.json`）签发 32 字节随机 hex `lanToken`，手机端加密存入 `AndroidKeyStore`（`AES-256-GCM`），与外网中继配对完全独立、互不影响；首帧强制鉴权，未鉴权业务帧立即以 `4003` 断开，同 IP 连续 5 次验证失败自动锁定 5 分钟（`4029`）。高风险命令 PIN 审批在内外网双模式下同等强制生效。
  - **桌面端与手机端醒目大尺寸双模式开关**：Windows 控制台（`ClawBridgeDesktop.cs`）与 Android 首页/会话列表顶部均固定大尺寸「内网直连 / 外网中继」分段开关（≥ 56dp/58px），实时展示当前模式、连接状态灯与 `ms` 延迟，一键动态切换无需重启进程、不丢会话与历史记录；电脑未开启内网模式时手机明确提示并提供「一键切回外网」按钮（绝不静默切换或无限转圈）。
- **会话任务完成系统通知栏推送**：
  - 每个 Antigravity 或 Codex 会话任务执行完毕时，自动提取最新 AI 回复摘要推送到手机系统通知栏（支持点击通知直达对应会话，内置桥端推送与本地流状态双通道 15 秒幂等去重，可在设置页「会话任务结束通知」独立开关）。
- **手机端直接新建电脑 Project 与工作区路径配置**：
  - 会话页新增「新建项目」弹窗，支持选择 Antigravity 或 Codex 引擎、自定义项目文件夹名称（含非法字符/保留名/敏感系统路径多重安全校验）、可选初始模型与首条开发指令，直接在电脑工作区创建文件夹并打开新对话。
  - 默认工作区根目录为电脑桌面（`Desktop`），可在手机 App「设置 → 新建项目工作区目录」随时修改路径或一键恢复默认桌面目录。
- **一键黑夜/白天模式切换与六大板块自由取色器**：
  - 顶栏、对话页顶栏与设置页新增一键日/夜模式切换；内置 **Aurora Breeze 青春深色**、**清新日间** 等 10 套精选主题预设。
  - 新增交互式 2D HSV 画布 + 360° 色相条取色器（`ThemeColorPicker.kt`），支持对「全局背景、卡片面板、顶底导航栏、主按钮、点睛强调色、我的聊天气泡」六大板块自由取色、Hex 色值输入与对比度自适应保护。

### Fixed (问题修复)
- **修复切换模型偶发失败与状态回跳问题**：
  - 实现 5 层防护修复：桥端新增 `resolveValidAntigravityModel` 自动映射陈旧模型别名与默认值、新增磁盘级模型目录缓存（`model-catalog-cache.json`）解决离线/冷启动模型列表为空问题、Android 端新增 `pendingModelSwitch` 防竞态窗口避免后台旧流快照覆盖刚切换的模型标签。
- **优化聊天窗口顶部提示横幅常驻遮挡问题**：
  - 对话窗口顶部的操作反馈、文件上传完成与下载保存横幅统一改为 **3 秒后自动优雅消失**，不再长期占用对话可视区域。
- **传输层架构解耦**：
  - 新增 `bridge/src/transport-router.mjs` 与 Android `ConnectionTransport` 接口，将业务协议路由与底层传输彻底解耦，外网 `relay/` 服务零改动保持 100% 向后兼容。

---

## [v1.1.0] - 2026-11-26

### Added
- 对话页底部新增可折叠实时输出速度（TPS / TTFT）与 API 折算花费预估面板（`metrics-service.mjs`）。
- 新增内存 LRU + 磁盘双层会话详情秒开缓存（`SessionDetailCache.kt`）。

### Fixed
- 修复根目录 `.gitignore` 中 `/data/` 误忽略 `android/.../mobile/data/` 源码包的问题。
