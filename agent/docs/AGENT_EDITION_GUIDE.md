# ClawBridge Agent 版 —— 零中继改动架构、CLI 接口文档与运维指南

> 返回包内概览：[README.md](../README.md)

## 1. 概述与架构（仅部署桌面端与调用端，零中继 / 手机端改动）

**ClawBridge Agent 版（`clawbridge-agent`）**直接复用用户已部署的 ClawBridge 中继（例如 `wss://relay.example.com`）的 **Protocol v1 独立配对加密转发机制**，**无需改动或重启中继服务、无需改动任何手机 App 代码、也不在 Windows 本机开放任何入站端口**：

```text
┌──────────────────────────┐         WSS (/)              ┌───────────────────────────┐         WSS (/)            ┌──────────────────────────────┐
│  外部 AI Agent / MCP     │ ───────────────────────────▶ │  现有 ClawBridge 中继      │ ◀───────────────────────── │ 本机常驻服务 (Windows 主机)   │
│  clawbridge-agent CLI    │  独立 Caller 令牌 (cbag1_*)  │  wss://relay.example.com  │   独立 Host 令牌 (cbhost1_*)│ ClawBridgeAgentHost (无入站)  │
│  纯 JSON 入出参 + 退出码  │  Relay SHA256 + 端到端密钥   │  按 pairId 隔离转发        │   断线重连 + 25s 心跳保活   │ ConnectRPC 驱动反重力 + 落盘  │
└──────────────────────────┘                              └───────────────────────────┘                            └──────────────────────────────┘
```

### 为什么无需改动中继与手机端？
1. **配对级完全隔离**：手机版 `ClawBridge` 使用原有的 `bridgeId` 与手机配对；本机 `ClawBridgeAgentHost` 通过 `provision-pair.mjs` 自动向中继注册一组**全新的独立 `ag-host-<uuid>` ⇄ `ag-caller-<uuid>` 配对**，中继按 `pairId` 严格单播隔离，手机通道与 Agent 通道互不可见、零串扰。
2. **双重独立令牌校验**：
   - **中继层双令牌**：本机 Host 持有独立的 `hostDeviceToken`（封装在 `cbhost1_...` 内），外部调用端持有独立的 `callerDeviceToken`（封装在 `cbag1_...` 内），中继分别以 SHA-256 校验身份且不可混用。
   - **Host 端到端应用密钥**：`cbag1_...` 内含 256-bit（32+ 字符）应用层密钥 `appSecret`，Host 本机仅保存其 `SHA-256` 摘要（`callerSecretSha256`），并在收到每条 `agent.request` 时以 `crypto.timingSafeEqual` 逐请求常量时间核验。

### 独立目录结构（`agent/` 目录，亦可单独打包为 `clawbridge-agent/` 分发）
- `host/`：Windows 本机常驻守护进程（`index.mjs`）、ConnectRPC 与 SQLite/Transcript 驱动（`antigravity-driver.mjs`，含双步结构化 `/swarm` & `/goal` 作用域注入、`swarmState`/`goalState` 追踪与 `ask_question` 无头探测回答）、工作区沙箱（`workspace-jail.mjs`）、任务与项目管理器（`task-manager.mjs` 含 `task.message` 会话续发、`project-manager.mjs`）、配置加载器（`config.mjs`）及审计日志（`audit-logger.mjs`）。
- `cli/`：外部 AI Agent 调用端 CLI（`clawbridge-agent.mjs`）。
- `shared/`：Protocol v1 双令牌编解码（`token-codec.mjs`）、错误码与确定性退出码映射（`errors.mjs`）、OS 优先 + DoH 兜底 DNS 解析器（`dns-resolver.mjs`）。
- `scripts/`：Windows 计划任务安装/卸载（`install-agent-service.ps1`、`uninstall-agent-service.ps1`）、静默启动包装（`run-hidden.vbs`）、独立配对签发（`provision-pair.mjs`）、轻量 Mock 自测（`selftest-mock.mjs`）与端到端验收脚本（`selftest-e2e.mjs`）。
- `docs/`：本架构与 CLI 参考文档（`AGENT_EDITION_GUIDE.md`）。
- 根目录模板与元信息：`.env.example`、`config.example.json`、`.gitignore`、`LICENSE`、`package.json`、`package-lock.json`、`README.md`。

---

## 2. 驱动本机 Antigravity 的技术途径、架构原理与已知限制

### 2.1 选定途径：官方本地 Connect HTTP+JSON 接口 + Transcript/快照差分

直接调用 Antigravity（`language_server.exe`）本地官方 **Connect Protocol v1 (`http://127.0.0.1:<httpPort>`)**：

1. **动态 Hub 发现与自动拉起**：读取 `%USERPROFILE%\.gemini\antigravity\daemon\hub_*.json`，校验 PID 存活与本地 `product.v1.ConversationService/ListConversations` 探针；若 Antigravity 未运行，自动拉起 `Antigravity.exe` 并轮询等待 Hub 就绪。
2. **真实登录态校验**：优先调用 `exa.language_server_pb.LanguageServerService/GetUserStatus`，并在需要时回退调用 `GetAuthStatus`；未登录或凭证失效时如实返回 `ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`），绝不假装成功。
3. **项目与任务全生命周期**：
   - 项目注册与信任：`LanguageServerService/CreateProject` + `SetWorkspaceTrust`（如 Hub 未运行则回退写入 `%USERPROFILE%\.gemini\config\projects\<id>.json`）。
   - **双步结构化异步投递与会话续发（原生激活 `/swarm`、`/goal`、`$skill`、`@path`）**：新建任务时先调用 `product.v1.ConversationService/CreateConversation`（**不传 `prompt`**，原子绑定项目 `projectId`、`workspace_uris`、标题、`tags` 与模型），再动态查询 `LanguageServerService/GetSlashCommands`（通过 `GetCascadeModelConfigData` 解析 `MODEL_PLACEHOLDER_*`）与 `GetAllWorkflows`，拼装结构化 `TextOrScopeItem[]` 并调用 `LanguageServerService/SendUserCascadeMessage`（`MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION`，第 2 步异常时自动调用 `DeleteConversation` 回滚避免孤儿空会话）；已有任务可通过 `task message` 在原会话内继续投递结构化指令。
   - **`ask_question`（`waiting_input`）无头探测与交互回答**：通过 `LanguageServerService/GetAllCascadeTrajectories`（及 `GetCascadeTrajectory` 回退）实时捕获处于 `CORTEX_STEP_STATUS_WAITING` 的问题步骤，并通过 `LanguageServerService/HandleCascadeUserInteraction` 无头回填预设选项或自定义自由文本（零桌面 UI 自动化）。
   - 状态轮询与产出提取：`ConversationService/GetConversation` + `conversation_summaries.db`（递归 CTE 监控多层 `/swarm` 派生子会话）+ `.system_generated/swarm/{swarm.json,members.json,board.jsonl}` + `/goal` `GoalState` 与 `goal_stop` 续跑状态 + `transcript.jsonl` / `transcript_full.jsonl` + **任务前后工作区文件 SHA-256 快照差分**。
   - 取消任务：`LanguageServerService/CancelCascadeInvocation` + `ForceStopCascadeTree`。

### 2.2 技术架构深潜：Antigravity `ask_question`（`waiting_input`）无头检测与回答机制

当远端 Antigravity 在任务执行过程中调用内置 `ask_question` 工具询问方案细节时，底层协议存在三个核心机制：

1. **顶层会话状态在 `ask_question` 期间保持 `RUNNING`（无顶层 `WAITING` 枚举）**：
   - 在 Antigravity Protobuf Schema 中，`exa.cortex_pb.CascadeRunStatus`（`IDLE`、`RUNNING`、`CANCELING`、`BUSY`）与 `jetski.product.v1.RunState`（`GetConversation` 返回的 `state.runState`：`RUN_STATE_IDLE`、`RUN_STATE_RUNNING`、`RUN_STATE_CANCELLING`）均没有 `WAITING` 状态。
   - 当会话停在 `ask_question` 等待输入时，`CascadeRunStatus` 仍为 `"CASCADE_RUN_STATUS_RUNNING"`，`GetConversation` 仍为 `"RUN_STATE_RUNNING"`，且 SQLite `conversation_summaries.db` 中的 `not_fully_idle` 仍为 `1`。
   - 真正的等待标记存在于**步骤级 `CortexStepStatus`**：值为 **`"CORTEX_STEP_STATUS_WAITING"`**（`= 9`），由 `CascadeTrajectorySummary.waitingSteps[]` 实时暴露。
2. **通过 `GetAllCascadeTrajectories` 提取 `waitingSteps` 并规避 `stepIndex` 错位陷阱**：
   - 驱动在每次巡检（及 `task answer` 提交前二次实时核验）时请求 `POST http://127.0.0.1:<httpPort>/exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories`（同时发送 `x-codeium-csrf-token` 与 `x-antigravity-csrf-token` 请求头，并带单会话 `GetCascadeTrajectory` 回退）。
   - **`stepIndex` 关键区分**：当模型挂起在 `ask_question` 时，`transcript.jsonl` 仅落盘了发出工具调用的 `PLANNER_RESPONSE` 步骤（索引 `N`），而真正处于 `CORTEX_STEP_STATUS_WAITING` 的工具执行步位于索引 `N + k`（例如并行调用了 `update_focus` 时为 `N + 2`），且工具步在回答完成前不会写入 `transcript.jsonl`。交互回填接口**必须**传入该 `CORTEX_STEP_STATUS_WAITING` 工具执行步的 `trajectoryId` 与 `stepIndex`（优先取 `step.metadata.sourceTrajectoryStepInfo`），绝不能使用 `PLANNER_RESPONSE` 的步骤号。
   - 驱动从 `step.requestedInteraction.askQuestion.questions`（回退 `step.askQuestion.questions` / `step.generic.args.questions` / `toolCall.argumentsJson`）规范化出 1-based 编号选项 `1..N`，自动切分 `title` 与 `description`、提取 `(Recommended)` 推荐位（`isRecommended` / `recommendedOption`），并生成确定性 `questionId`（`traj_<trajectoryId>_step_<stepIndex>`）。
3. **为什么 `SendUserCascadeMessage` 无法回答 `ask_question`，必须调用 `HandleCascadeUserInteraction`？**
   - 当轨迹包含处于 `CORTEX_STEP_STATUS_WAITING` 的 `ask_question` 步骤时，Cascade 引擎处于**工具调用中途挂起态**，阻塞等待针对 `(cascadeId, trajectoryId, stepIndex)` 的 `CascadeUserInteraction`（Protobuf JSON `oneof` 扁平化字段 `interaction.askQuestion: { responses: [...], cancelled: false }`）。
   - 普通发消息接口 `SendUserCascadeMessage` 仅用于提交新一轮用户聊天输入，无法消费或解除正在挂起的工具执行步骤。
   - `antigravity-driver.mjs` 调用 `POST /exa.language_server_pb.LanguageServerService/HandleCascadeUserInteraction`：
     - **选择预设选项**：回传原题干与 `options`，设置 `selectedOptionIds: ["1"]`（多选题支持如 `["1", "3"]`）、`writeInResponse: ""`、`skipped: false`；
     - **提交自定义自由文本**：设置 `selectedOptionIds: []`、`writeInResponse: "<custom text>"`、`skipped: false`；
     - **多问题问卷**：按题序构造 `responses[]`，未作答子题自动标记 `skipped: true`。
   - 调用返回 `HTTP 200 {}` 后，挂起步骤立即转为 `DONE`，模型在同一轮上下文中拿到精确答案并继续执行直至 `completed`，全程零桌面键鼠干预。

### 2.3 技术架构深潜：远程指令与符号支持矩阵、结构化作用域协议及 `/swarm` + `/goal` 防早退护栏

#### 2.3.1 为什么纯文本 `CreateConversation(prompt)` 无法激活 `/swarm` 与 `/goal`？
- 在 Antigravity Protobuf Schema 中，`product.v1.ConversationService/CreateConversation` 的 `prompt` 字段类型为 `jetski.product.v1.Content`（`oneof { text, media }`），**无法携带 `ContextScopeItem`（`slashCommand`、`file`、`directory`、`recipe`）**；若直接调用 `SendUserCascadeMessage` 但仅传 `items: [{ text: "/swarm /goal ..." }]`，服务端同样将其视为普通纯文本（`<ADDITIONAL_METADATA>` 无 `[Slash Command]` 注入，既不会生成 `.system_generated/swarm/` 目录，也不会激活 Go 服务端的 `goal_stop` 拦截钩子）。
- **标准双步结构化投递**：
  1. 调用 `ConversationService/CreateConversation` **省略 `prompt`**，原子创建绑定了 `projectId`、`workspace_uris`、`title`、`model`（支持 `pro`/`flash`/`opus` 服务端别名解析）且自动挂载 `goal_stop`、`swarm_park_guard`、`swarm_manage` 内置工具的空闲会话；
  2. 调用 `LanguageServerService/GetSlashCommands`（携带由 `GetCascadeModelConfigData` 解析出的合法 `MODEL_PLACEHOLDER_*` 避免 HTTP 500）与 `GetAllWorkflows` 动态获取实时命令/技能/工作流定义，按严格行首前缀规则拼装 `TextOrScopeItem[]` 后调用 `LanguageServerService/SendUserCascadeMessage`（`deliveryStrategy: "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION"`）。

#### 2.3.2 严格行首前缀触发规则（Index-0 Leading-Prefix Rule）
- **仅限消息开头空白分隔前缀（Index-0）**：只有位于整条消息最开头、由空格/制表符分隔的前缀序列中的 `/` 命令与 `$已知Skill` 会被解析为 `SlashCommandScopeItem` 或 `RecipeScopeItem`（重复命令按首次出现顺序自动去重，例如 `/goal /swarm /swarm /goal 任务` 归一化为 `["/goal", "/swarm"]`）。
- **句中提及零误触发**：一旦进入普通正文词、Markdown 标题、引用符号或反引号代码段，后续正文中的所有 `/swarm`、`/goal`、`/etc/hosts`（例如 `"请写文档解释 /swarm 和 /goal 的用法"`）一律保留为字面 `{ text }`，绝不误触发蜂群或目标模式。
- **工作区 `@相对路径` 安全解析**：消息中非反引号代码块内的 `@相对路径`（或 `@[路径]`）**仅当路径位于当前项目工作区（或上传目录）内且磁盘真实存在（`fs.existsSync`）时**，才转换为 `PathScopeItem`（`item.file` / `item.directory`）；邮箱地址、`@coordinator`、`@Composable` 注解及越界路径（`../outside`）一律保留为普通文本。

#### 2.3.3 远程指令与符号支持矩阵（Remote Command & Symbol Support Matrix）

| 指令 / 符号类别 | 桌面端手打 | Agent CLI (`task send` & `task message`) | 手机端 (`chat.send`) | 触发位置规则 | 底层 ConnectRPC 载荷与平台级生效证据 | 不支持原因 / 替代方案与运行护栏（无空白项） |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **1. `/swarm`**（原生多智能体蜂群） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中或反引号内 `/swarm` 绝不触发；支持与 `/goal`、`$skill` 连写并自动去重） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `name: "swarm"`, `native_swarm/SKILL.md`）｜**证据**：`USER_INPUT` 挂载 `slashCommand("swarm")` 且 `<ADDITIONAL_METADATA>` 注入 `<SKILL>`；磁盘产生 `<brain>/<cid>/.system_generated/swarm/{swarm.json,members.json,board.jsonl}` 及各子成员独立 `<brain>/<workerCid>/.system_generated/logs/transcript.jsonl` | 三端全量原生支持，无需替代方案；Host 与桌面桥内置递归子代追踪及 Turn-1 `swarm_wait` 防早退护栏（排除常驻 `monitor*`/`narrator*` 守护成员），确保全员 `[done]` 后再收尾 |
| **2. `/goal`**（长时目标强校验续跑） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/goal` 绝不触发；可单独或与 `/swarm` 等组合） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `name: "goal"`, `icon: "timer"`）｜**证据**：`<ADDITIONAL_METADATA>` 注入 `/goal is a [Slash Command]`，且 Go 服务端 `goal_stop` 钩子自动拦截未输出 `<!-- GOAL_COMPLETE -->`（或 `<!-- GOAL_CANCELLED -->`）的回合，注入 `Stop hook blocked termination... Continuation: #N` 系统消息强制续跑 | 三端全量原生支持，无需替代方案；Host 同时核验检查点 `GoalState` 与当前轮次 `USER_INPUT` `/goal` 元数据及完成标记，防止短轮次无 `CHECKPOINT` 时提前判定完成 |
| **3. 其他 8 个服务端内置系统命令**（`/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`、`/schedule`、`/browser`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（支持多命令连写去重，或单独发送 `/compact`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`，由 `GetSlashCommands` 动态拉取原样 `info`）｜**证据**：`<ADDITIONAL_METADATA>` 注入 `<PLAN>` / `<LEARN>` 等系统指令；其中 `/compact` 零客户端逻辑，直接触发服务端生成 `CORTEX_STEP_TYPE_CHECKPOINT` 执行上下文压缩 | 三端全量原生支持，无需替代方案；驱动调用 `GetSlashCommands` 时自动携带 `MODEL_PLACEHOLDER_*` 模型配置，规避无模型参数导致的 HTTP 500 |
| **4. 服务端技能型 `/` 命令与 `$skillName` 引用**（`/automation`、`/plugin` 及全部已安装全局/工作区/插件 Skill，无论写 `/skill名` 还是 `$skill名`） | ✅ 支持（原生输 `/skill名`） | ✅ 支持（`/skill名` 与 `$skill名` 同效） | ✅ 支持（`/` 与 `$` 候选栏均支持） | **严格行首空白分隔前缀**（桌面端原生仅设 `/` 与 `@` 触发器；Host/Bridge 自动将行首 `$skill名` 映射为同款 `SLASH_COMMAND_TYPE_SKILL`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `name`, `definitionPath`, `modelFacingText`）｜**证据**：`GetSlashCommands`（含本地 `.agents/skills/*/SKILL.md` 扫描兜底）动态拉取并在 `<ADDITIONAL_METADATA>` 注入 `<SKILL>` 元数据 | 三端全量原生支持；手机端与 Agent CLI 额外兼容 `$skill名` 写法（服务端回显为 `/<skill名>`，手机气泡自动双向对齐去重；未知 `$token` 安全保留为普通字面文本） |
| **5. 旧版工作流 `/workflow名`**（`.agents/workflows/*.md`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `RecipeScopeItem`（`GetAllWorkflows` → `item.recipe: { recipeId, title, description, systemPrompt, uri }`）｜**证据**：`USER_INPUT` 挂载 `recipe` 并在 `<ADDITIONAL_METADATA>` 注入 `/<name> is a [Workflow]` 元数据 | 三端全量原生支持；亦可使用内置 `$migrate-workflows` 技能将旧版 `.agents/workflows/*.md` 迁移为标准 `SKILL.md` |
| **6. 工作区文件 / 目录引用 `@相对路径`**（如 `@README.md`、`@docs`） | ✅ 支持 | ✅ 支持（行首 `@` 需用 `--prompt-text` 防本地读文件） | ✅ 支持（输入 `@` 弹文件候选） | **消息任意非反引号代码块位置**，且**仅限工作区内真实存在的路径** | `PathScopeItem`（`item.file` / `item.directory` + `workspaceUrisToRelativePaths`）｜**证据**：`USER_INPUT` 挂载真实文件/目录作用域并在 `<ADDITIONAL_METADATA>` 生成 `@[relPath] is a [File]` / `[Directory]` | 三端全量原生支持；若路径不存在、位于工作区外（如 `../outside`）或为邮箱/`@coordinator` 提及，则安全保留为普通字面文本，绝不报错或越界读取 |
| **7. 桌面本地 UI 拦截型命令**（`/feedback`、`/btw`、`/help`） | 🖥️ 仅桌面手打支持 | ❌ 不支持（立即报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持（琥珀色「仅桌面端」芯片；发送报错 `unsupported_slash_command`） | 行首前缀出现时前置拦截（句中讨论如 `"说明 /help"` 仍作普通文本正常发送） | **无服务端载荷**｜**证据**：逆向 `ui_main.js` 证实三者均在 Electron 前端本地拦截以打开反馈弹窗（`jod`）或侧栏附问面板（`intent.type=4`），`LanguageServerService/GetSlashCommands` 返回 `0` 匹配 | **原因**：纯 Electron 本地 GUI 弹窗/侧栏动作，无服务端 RPC 定义。**替代方案**：旁路提问可新建独立会话；查 CLI 帮助运行 `clawbridge-agent --help` 或调用 `$antigravity-guide`；产品反馈在电脑桌面窗口提交 |
| **8. `agy` 终端 TUI 专属命令**（`/usage`、`/mcp`、`/skills`） | ❌ 桌面 GUI 不支持 | ❌ 不支持作为会话指令（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持作为会话指令（显示「仅桌面端」琥珀色芯片；发送报错拦截） | 行首前缀出现时前置拦截（句中普通文本提及不受影响） | **无服务端载荷**｜**证据**：Language Server v2.38 `GetSlashCommands` 与桌面 `ui_main.js` 均无此三项定义（桌面端配额/MCP/技能均为独立 GUI 侧栏面板，仅 `@mcp`、`@plugins`、`@rules` 存在 `@` 提及） | **原因**：属于 `agy` 终端 TUI 专属本地命令，非会话级斜杠命令。**替代方案**：**配额**直接在手机端首页四池看板查看（或 `clawbridge-agent status` 查套餐）；**已安装 Skill** 在手机输入框输入 **`$`** 候选栏实时查看；**插件/MCP** 可发送 `/plugin`（`$plugin`）或在桌面侧栏管理 |

#### 2.3.4 `/swarm` 与 `/goal` 防早退空闲护栏（Premature-Idle Guards）
- **递归 SQLite 子代与 Turn-1 蜂群休眠护栏**：在原生 `/swarm` 模式下，Coordinator 第 1 轮调用 `swarm{action:"add"}` 派生 Worker 后常进入 `swarm_wait`（此时 Coordinator 会话顶层变为 `RUN_STATE_IDLE` 且 `tool_calls` 为空），同时 `monitor*` / `narrator*` 守护成员在任务收尾后仍保持 `SUBAGENT_STATE_ALIVE`。`antigravity-driver.mjs` 采用 `WITH RECURSIVE descendants` 递归统计全树子代，并直接解析 `.system_generated/swarm/{members.json,board.jsonl}`：只要存在非守护活跃成员（`wake_mode === "working"`、未读唤醒 `last_nudged_seq > last_read_seq` 或刚创建 `0` 步）或尚未出现 Coordinator `[done]` 收尾帖，均保持 `running` 绝不提前判完。
- **`/goal` 强完成标记与 `goal_stop` 续跑间隙护栏**：同时检查最新 `CHECKPOINT` 中的 `exa.cortex_pb.GoalState`（`STATE_ACTIVE`）、当前轮次 `USER_INPUT` 中的 `/goal is a [Slash Command]` 元数据以及末尾高优先级 `SYSTEM_MESSAGE`（如 `"Stop hook blocked termination..."` 或 `"[swarm] new board message..."`）。在模型输出 `<!-- GOAL_COMPLETE -->` 或 `<!-- GOAL_CANCELLED -->` 之前拒绝提前结算（同时内置连续 `20` 轮 / 约 `24s` 全树完全静默安全逃生阀，防止极端异常死锁）。

### 2.4 已知限制与安全边界

1. **登录态彻底过期需桌面重登**：浏览器 OAuth 无法在无头后台代登，调用端会收到 `ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`）。
2. **单并发 FIFO 队列**：同一时刻仅允许 1 个任务在 Antigravity 内执行（含处于 `waiting_input` 等待回答期间），其余请求自动进入落盘 FIFO 队列（返回 `queued` 与 `queuePosition`）。
3. **严格区分 `waiting_input` 与 `waiting_approval`**：
   - `waiting_input`：结构化 `ask_question` 工具询问，可通过 `task answer`（或显式开启的超时推荐项策略）无头回答；
   - `waiting_approval`：系统级权限弹窗或人工审批阻塞，遵循安全准则不做违规绕过，`task status` 如实回报 `waiting_approval` 并附带 `ANTIGRAVITY_MODAL_BLOCKED` 警告。
4. **工作区根目录强沙箱（Workspace Jail）**：
   - `projects create` / `projects delete` 严格限制在 `workspaceRootDir`（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）的直属或子级目录内；当项目存在 `queued`、`running`、`waiting_input` 或 `waiting_approval` 任务时，`projects delete` 返回 `PROJECT_BUSY`（退出码 `7`）；
   - 禁止将 `workspaceRootDir` 设为磁盘根目录，禁止路径包含 `..`、UNC 路径（`\\...`）、Windows 保留设备名（如 `CON`/`NUL`/`COM1`）以及通过符号链接/目录联接（symlink/junction）逃逸至工作区外；
   - `projects purge` 通过 `fs.realpathSync` 严格限制在 `<dataDir>\recycle-bin\` 非符号链接直属子目录内。

---

## 3. 本机常驻服务安装、自动回答策略与卸载（Windows 主机）

> **运行时依赖**：Windows Host 端与自测需要 **Node.js >= 22.5**（使用内置 `node:sqlite`）；外部纯 CLI 调用端需 **Node.js >= 20**。

### 3.1 一键安装并自动完成中继配对（开机自启）

在仓库 `ClawBridge\agent` 目录内执行（`-RelayUrl` 必填，或提前设置 `$env:CLAWBRIDGE_AGENT_RELAY_URL`）：

```powershell
cd "C:\Users\<your-user>\ClawBridge\agent"
powershell -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
  -RelayUrl "wss://relay.example.com" `
  -WorkspaceRoot "$env:USERPROFILE\Desktop\AntigravityProjects"
```

安装脚本会自动完成：
1. 安装生产依赖（`npm install --omit=dev --no-audit --no-fund`）；
2. 在指定中继注册独立配对并生成双端独立令牌（`scripts/provision-pair.mjs`）；
3. 将本机配置写入 `%APPDATA%\clawbridge-agent\config.json`（字段模板见 [`../config.example.json`](../config.example.json)）；
4. 将外部 AI Agent 专用令牌导出至 `%APPDATA%\clawbridge-agent\caller-credentials.json`；
5. 注册并启动后台静默自启计划任务 `ClawBridgeAgentHost`（通过 `scripts/run-hidden.vbs` 启动 `host/index.mjs`，与手机版 `ClawBridge` 计划任务完全独立）。

如需主动轮换作废旧令牌，附加 `-RotateTokens` 重新执行上述脚本即可；如使用本地或免域名 IP 自签名测试中继，可附加 `-TrustSelfSigned`（切勿用于公网正规域名生产中继）。

若需手动运行或通过环境变量覆盖 Host 配置（参考 [`../.env.example`](../.env.example)）：
- `CLAWBRIDGE_AGENT_RELAY_URL`：中继 WSS 地址（`config.json` 与环境变量均未提供时，`host/index.mjs` 会记录错误并以退出码 `2` 退出）
- `CLAWBRIDGE_AGENT_HOST_TOKEN`：Host 令牌（`cbhost1_...`）
- `CLAWBRIDGE_AGENT_DATA_DIR`：数据与日志目录（默认 `%APPDATA%\clawbridge-agent`）
- `CLAWBRIDGE_AGENT_WORKSPACE_ROOT`：受管工作区根目录（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）
- `CLAWBRIDGE_ANTIGRAVITY_EXE`：自定义 `Antigravity.exe` 路径（默认自动探测 `%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe`）
- `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1`：允许自签名 TLS 证书（仅限本地/自签证书中继）
- `CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES`：全局 `waiting_input` 超时自动选 `(Recommended)` 分钟数（默认 `0` = 关闭）

### 3.2 可配置超时自动回答策略（默认关闭 = `0`）

Host 提供三级可配置的 `waiting_input` 超时自动回答策略（默认 **`0` = 关闭**，优先级：**单任务 `task send --auto-answer-minutes` > 环境变量 `CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES` > `config.json` `autoAnswerRecommendedMinutes` > 默认 `0`**）：

1. **三级配置入口**：
   - `%APPDATA%\clawbridge-agent\config.json`：`"autoAnswerRecommendedMinutes": 0`
   - Host 环境变量：`CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES=0`
   - 单任务参数：`clawbridge-agent task send ... --auto-answer-minutes <min>`（传 `0` 可单独对该任务禁用全局自动回答）
2. **安全护栏（`AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION`）**：
   - 超时到达后，Host 检查当前 `pendingQuestion.questions[]` 是否每一道题都拥有明确标注 `(Recommended)` 的选项（`isRecommended: true` / `recommendedOption`）。
   - 若存在任意一题**没有**推荐项，Host **绝不盲目猜测非推荐选项**，任务继续停留在 `waiting_input`，并将 `warning` 置为 `"AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION"`。
3. **可审计留痕**：
   - 自动提交推荐项后，`task status` 与 `task output` 中的 `autoAnswered` 置为 `true`、`autoAnsweredCount` 递增，并在 `task output` 的 `answerHistory[]` 中永久记录 `autoAnswered: true`、`selectionRule: "recommended_option"`、`answeredBy: "host:auto_timeout_policy"`、`selectedOptionNumbers`、`waitedMs` 与 `answeredAt`。

### 3.3 本机持久化与审计日志路径

- 任务状态与产出持久化：`%APPDATA%\clawbridge-agent\tasks.json`（含 `pendingQuestion` 与 `answerHistory`）
- 默认待删项目回收站：`%APPDATA%\clawbridge-agent\recycle-bin\`（含 `manifest.json` 原路径与操作人信息，可通过 `projects purge` 查看或永久清理）
- 全部指令流水日志：`%APPDATA%\clawbridge-agent\logs\commands.jsonl`（自动脱敏 token 与密钥）
- 项目删除与回收站永久清理审计日志：`%APPDATA%\clawbridge-agent\logs\deletions.jsonl`
- 常驻服务运行日志：`%APPDATA%\clawbridge-agent\logs\service.log`

### 3.4 卸载本机服务

```powershell
cd "C:\Users\<your-user>\ClawBridge\agent"
powershell -ExecutionPolicy Bypass -File .\scripts\uninstall-agent-service.ps1
# 如需一并删除日志、配置与回收站数据，附加 -PurgeData
```

---

## 4. 外部调用端 CLI 接口文档 (`clawbridge-agent`)

### 4.1 调用端部署与配置

将仓库（或单独抽出的 `agent/` 目录）部署到外部 AI Agent 所在机器（Node.js >= 20）：

```bash
cd ClawBridge/agent
npm install --omit=dev

export CLAWBRIDGE_AGENT_RELAY_URL="wss://relay.example.com"
export CLAWBRIDGE_AGENT_TOKEN="cbag1_<example-caller-token>"
export CLAWBRIDGE_CALLER_ID="agent-cli-01"
```

（也可将凭证保存为 `~/.clawbridge-agent/caller.json`、通过 `CLAWBRIDGE_CALLER_CONFIG` 指定文件路径，或直接读取本机 `%APPDATA%\clawbridge-agent\caller-credentials.json`。）

`~/.clawbridge-agent/caller.json` 示例：

```json
{
  "relayUrl": "wss://relay.example.com",
  "callerToken": "cbag1_<example-caller-token>",
  "callerId": "agent-cli-01",
  "timeoutMs": 65000,
  "trustSelfSigned": false
}
```

常用全局参数：
- `--relay <url>`：覆盖中继地址（默认读取 `CLAWBRIDGE_AGENT_RELAY_URL` 或配置文件 `relayUrl`；缺失返回 `MISSING_CONFIG`，退出码 `2`）
- `--token <cbag1_...>`：覆盖调用端令牌（默认读取 `CLAWBRIDGE_AGENT_TOKEN` 或配置文件 `token` / `callerToken`；缺失返回 `MISSING_CONFIG`，退出码 `2`）
- `--caller-id <id>`：调用端标识（默认读取 `CLAWBRIDGE_CALLER_ID` 或配置文件 `callerId`，兜底 `cli-<hostname>`）
- `--timeout <ms>`：单次请求超时毫秒数（最低 `3000`，默认 `65000`）
- `--insecure` / `--trust-self-signed`：关闭 TLS 证书校验（**仅限本地/自签名测试中继**，存在中间人攻击风险，严禁在公网正规域名生产环境使用）
- `--input-json <json-or->`：以 JSON 对象传参（传 `-` 从 stdin 读取）
- `--pretty`：格式化缩进输出 JSON
- `--help` / `-h`：输出 JSON 格式帮助与退出码说明

#### 4.1.1 高频场景全链路命令速查（从 `/swarm /goal` 派单、`waiting_input` 作答到 `task message` 追问）

```bash
# 1. 派发携带行首 /swarm /goal $skill、工作区 @file 以及可选 --auto-answer-minutes 的异步任务
node cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal $ui-ux-pro-max 按 @README.md 重构模块并在构建前确认方案" \
  --auto-answer-minutes 5 \
  --pretty

# 2. 轮询状态或输出（双接口一致暴露 activatedCommands、swarmState、goalState 与 waiting_input 下的 pendingQuestion）
node cli/clawbridge-agent.mjs task status --id <task_id> --pretty
node cli/clawbridge-agent.mjs task output --id <task_id> --pretty

# 3. 当 status === "waiting_input" 时无头作答（单选 / 逗号多选 / 自定义自由文本 / 多题问卷 JSON）
node cli/clawbridge-agent.mjs task answer --id <task_id> --option 1 --pretty
node cli/clawbridge-agent.mjs task answer --id <task_id> --option 1,3 --question 0 --pretty
node cli/clawbridge-agent.mjs task answer --id <task_id> --text "Custom profile: RelWithDebInfo + LTO" --pretty

# 4. 在原任务同一会话内续发结构化斜杠命令或追问（支持自动重激活已 completed 任务）
node cli/clawbridge-agent.mjs task message --id <task_id> --prompt "/learn 提炼本次重构规范" --pretty
```

### 4.2 退出码（Exit Codes）与错误码对照表

| 退出码 (`exitCode`) | 含义 | 关联 `error.code` |
|---:|---|---|
| `0` | 成功 | 无（`ok: true`） |
| `1` | 未预期内部错误 | `INTERNAL_ERROR` |
| `2` | 入参、本地配置缺失或远程不支持的桌面专属斜杠命令 | `INVALID_ARGS`, `UNKNOWN_COMMAND`, `PROMPT_FILE_NOT_FOUND`, `MISSING_CONFIG`, `UNSUPPORTED_SLASH_COMMAND` |
| `3` | 令牌无效或角色混用 | `AUTH_FAILED`, `AUTH_TIMEOUT`, `UNAUTHENTICATED`, `AUTH_RATE_LIMITED`, `INVALID_ROLE`, `AGENT_CHANNEL_DISABLED`, `AGENT_CHANNEL_MISCONFIGURED` |
| `4` | 中继网络异常或协议校验超时 | `RELAY_CONNECT_FAILED`, `REQUEST_TIMEOUT`, `VERSION_MISMATCH`, `INVALID_JSON`, `PROTOCOL_ERROR` |
| `5` | 本机 Agent 服务离线 | `HOST_OFFLINE`, `HOST_DISCONNECTED` |
| `6` | 本机 Antigravity 未登录或不可用 | `ANTIGRAVITY_NOT_LOGGED_IN`, `ANTIGRAVITY_NOT_RUNNING`, `ANTIGRAVITY_NOT_INSTALLED`, `ANTIGRAVITY_LAUNCH_TIMEOUT`, `ANTIGRAVITY_RPC_ERROR` |
| `7` | 项目/任务不存在、忙碌或路径越界 | `PROJECT_NOT_FOUND`, `PROJECT_ALREADY_EXISTS`, `PROJECT_BUSY`, `WORKSPACE_PATH_FORBIDDEN`, `TASK_NOT_FOUND` |
| `8` | 任务执行失败/取消，`task answer` 目标已结束或未在等回答，或对 `waiting_input` 任务误调 `task message` | `TASK_FAILED`, `TASK_CANCELLED`, `TASK_ALREADY_FINISHED`, `TASK_NOT_WAITING_INPUT`, `TASK_WAITING_INPUT`, `ANTIGRAVITY_TASK_ERROR`, `ANTIGRAVITY_MODAL_BLOCKED` |

#### 4.2.1 关键业务退出码（`2` / `7` / `8`）精确排障速查

| 退出码 | 典型 `error.code` | 触发场景说明 | 标准恢复动作 |
|---:|---|---|---|
| **`2`** | `UNSUPPORTED_SLASH_COMMAND` | `task send` 或 `task message` 的行首前缀使用了桌面 Electron 本地拦截命令（`/feedback`、`/btw`、`/help`）或 `agy` TUI 命令（`/usage`、`/mcp`、`/skills`） | 从行首移除该命令；查状态改调 `clawbridge-agent status`，管插件改用 `/plugin`（或 `$plugin`），CLI 帮助运行 `clawbridge-agent --help`。 |
| **`7`** | `TASK_NOT_FOUND` | `task status` / `task output` / `task answer` / `task message` / `task cancel` 传入的 `--id` 在 `tasks.json` 中不存在 | 先调用 `clawbridge-agent tasks list --limit 20` 获取准确的 `taskId`。 |
| **`7`** | `PROJECT_BUSY` | ① 对仍有 `queued` / `running` / `waiting_input` / `waiting_approval` 任务的项目执行 `projects delete`；<br>② 调用 `task message` 时目标任务尚在 `queued` 未创建会话，或当前单并发槽位正被另一活跃任务占用 | 先通过 `clawbridge-agent status` 查看 `queue.activeTaskId`，等待活跃任务完成、对其执行 `task answer` 或调用 `task cancel --id <activeTaskId>` 释放槽位。 |
| **`8`** | `TASK_ALREADY_FINISHED` | 调用 `task answer` 时目标任务已处于 `completed` / `failed` / `cancelled` 终态 | 无需再次回答，直接调用 `clawbridge-agent task output --id <task_id>` 取回结果。 |
| **`8`** | `TASK_NOT_WAITING_INPUT` | 调用 `task answer` 时目标任务正在 `running`/`queued`（未停在 `ask_question`），或传入的 `--question-id` 已被手机端/自动超时策略先行回答 | 重新执行 `clawbridge-agent task status --id <task_id>` 同步最新状态与 `questionId`。 |
| **`8`** | `TASK_WAITING_INPUT` | 目标任务正停在 `ask_question`（`waiting_input`），却误调了普通会话续发命令 `task message` | 先执行 `clawbridge-agent task answer --id <task_id> --option <N>`（或 `--text "..."`）解除挂起问题，待恢复 `running`/`completed` 后再执行 `task message`。 |

### 4.3 命令速查与 JSON 入出参示例

#### (1) `status` —— 查询本机在线状态、版本、默认自动回答配置与反重力运行/登录状态
- `data.hostVersion` 来自本机 `package.json` 的 `version` 字段；`data.autoAnswerRecommendedMinutes` 反映当前 Host 全局超时自动回答分钟数（`0` = 关闭），`data.queue.waitingInputCount` 反映当前等待输入任务数。
```bash
node cli/clawbridge-agent.mjs status --pretty
```
```json
{
  "ok": true,
  "command": "status",
  "reqId": "00000000-0000-4000-8000-000000000101",
  "ts": "2026-12-07T12:00:00.000Z",
  "data": {
    "hostOnline": true,
    "hostVersion": "1.0.0",
    "hostDeviceId": "ag-host-example-01",
    "hostname": "WIN-EXAMPLE",
    "platform": "win32",
    "uptimeSec": 120,
    "workspaceRootDir": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects",
    "dataDir": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent",
    "auditLogsDir": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\logs",
    "autoAnswerRecommendedMinutes": 0,
    "antigravity": {
      "running": true,
      "pid": 12345,
      "httpPort": 60605,
      "lsVersion": "2.38.0",
      "loggedIn": true,
      "authReason": null,
      "userName": "Example User",
      "planName": "Pro",
      "exeInstalled": true
    },
    "queue": {
      "activeTaskId": null,
      "queuedCount": 0,
      "queuedTaskIds": [],
      "waitingInputCount": 0,
      "totalPersistedTasks": 1,
      "completedCount": 1,
      "failedCount": 0,
      "cancelledCount": 0
    }
  },
  "exitCode": 0
}
```

#### (2) `projects list` —— 列出全部项目（名称、路径、最近状态）
```bash
node cli/clawbridge-agent.mjs projects list --pretty
```
```json
{
  "ok": true,
  "command": "projects.list",
  "reqId": "00000000-0000-4000-8000-000000000102",
  "ts": "2026-12-07T12:01:00.000Z",
  "data": {
    "workspaceRootDir": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects",
    "total": 1,
    "projects": [
      {
        "name": "demo-app",
        "path": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "projectId": "00000000-0000-4000-8000-000000000201",
        "withinWorkspaceRoot": true,
        "existsOnDisk": true,
        "recentStatus": "idle",
        "activeTaskId": null,
        "conversationCount": 1,
        "lastUpdatedAt": "2026-12-07T12:00:30.000Z"
      }
    ]
  },
  "exitCode": 0
}
```

#### (3) `projects create --name <名> [--path <子路径>]` —— 新建项目
```bash
node cli/clawbridge-agent.mjs projects create --name demo-app --pretty
```
```json
{
  "ok": true,
  "command": "projects.create",
  "reqId": "00000000-0000-4000-8000-000000000103",
  "ts": "2026-12-07T12:02:00.000Z",
  "data": {
    "name": "demo-app",
    "path": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "projectId": "00000000-0000-4000-8000-000000000201",
    "withinWorkspaceRoot": true,
    "createdAt": "2026-12-07T12:02:00.000Z"
  },
  "exitCode": 0
}
```

#### (4) `projects delete --name <名> [--permanent]` —— 安全删除项目
```bash
# 默认进回收站（%APPDATA%\clawbridge-agent\recycle-bin\）
node cli/clawbridge-agent.mjs projects delete --name demo-app --pretty

# 显式永久删除
node cli/clawbridge-agent.mjs projects delete --name demo-app --permanent --pretty
```
```json
{
  "ok": true,
  "command": "projects.delete",
  "reqId": "00000000-0000-4000-8000-000000000104",
  "ts": "2026-12-07T12:03:00.000Z",
  "data": {
    "name": "demo-app",
    "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "deleted": true,
    "permanent": false,
    "mode": "recycle_bin",
    "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-07T12-03-00-000Z_demo-app_a1b2c3",
    "deletedAt": "2026-12-07T12:03:00.000Z"
  },
  "exitCode": 0
}
```

#### (5) `projects purge [--name <名>] [--all]` —— 查看并永久清理回收站项目副本
- **列出模式**（不传 `--name` 和 `--all`）：扫描本机 `%APPDATA%\clawbridge-agent\recycle-bin\` 中的软删除副本，只读返回清单（不会删除文件，也不写 `deletions.jsonl`）。
- **按名清理**（`--name <名>`）：按项目名（大小写不敏感）或 `entryId` 永久删除对应回收站副本，并记录至 `%APPDATA%\clawbridge-agent\logs\deletions.jsonl`（`mode: "permanent"`）。未找到目标时返回 `PROJECT_NOT_FOUND`（退出码 `7`）并记录失败审计。
- **全部清理**（`--all`）：永久删除回收站内全部副本，并为每个副本向 `deletions.jsonl` 写入一条 `mode: "permanent"` 记录。
- **参数互斥**：`--name` 与 `--all` 不可同时指定（返回 `INVALID_ARGS`，退出码 `2`）。
- **旧版 Host 兼容**：若本机 Host 尚未支持 `projects.purge`，CLI 会显式返回 `ok: false`、`error.code: "UNKNOWN_COMMAND"`、退出码 `2`（提示需要升级 Host），绝不伪造成功。

```bash
# 查看回收站待清理副本
node cli/clawbridge-agent.mjs projects purge --pretty

# 按名称永久清理指定副本
node cli/clawbridge-agent.mjs projects purge --name demo-app --pretty

# 永久清空回收站内所有副本
node cli/clawbridge-agent.mjs projects purge --all --pretty
```
```json
{
  "ok": true,
  "command": "projects.purge",
  "reqId": "00000000-0000-4000-8000-000000000105",
  "ts": "2026-12-07T12:04:00.000Z",
  "data": {
    "action": "list",
    "recycleBinDir": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin",
    "total": 1,
    "entries": [
      {
        "entryId": "2026-12-07T12-03-00-000Z_demo-app_a1b2c3",
        "projectName": "demo-app",
        "projectId": "00000000-0000-4000-8000-000000000201",
        "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "deletedAt": "2026-12-07T12:03:00.000Z",
        "deletedBy": "agent-cli-01",
        "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-07T12-03-00-000Z_demo-app_a1b2c3"
      }
    ]
  },
  "exitCode": 0
}
```
```json
{
  "ok": true,
  "command": "projects.purge",
  "reqId": "00000000-0000-4000-8000-000000000106",
  "ts": "2026-12-07T12:05:00.000Z",
  "data": {
    "action": "purge_name",
    "name": "demo-app",
    "purgedCount": 1,
    "purged": [
      {
        "entryId": "2026-12-07T12-03-00-000Z_demo-app_a1b2c3",
        "projectName": "demo-app",
        "projectId": "00000000-0000-4000-8000-000000000201",
        "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-07T12-03-00-000Z_demo-app_a1b2c3",
        "deletedAt": "2026-12-07T12:03:00.000Z",
        "purgedAt": "2026-12-07T12:05:00.000Z"
      }
    ]
  },
  "exitCode": 0
}
```

#### (6) `task send --project <名> --prompt <文本或@文件> [--prompt-file <文件>] [--prompt-text <文本>] [--title <标题>] [--model <模型>] [--auto-answer-minutes <分钟>]` —— 下发异步任务（支持结构化 `/swarm`、`/goal`、`$skill`、`@path`）

**提示词读取语义、结构化指令解析与超时自动回答参数**：
- `--prompt <text>` **当不以 `@` 开头时永远按字面文本发送**：即使当前工作目录恰好存在与 `<text>` 同名的文件，也绝不会隐式读取磁盘文件。
- **从调用端本地文件读取提示词**必须显式使用 `--prompt @<file>` 或 `--prompt-file <file>`；文件不存在或 `@` 后为空均返回错误（`PROMPT_FILE_NOT_FOUND` / `INVALID_ARGS`，退出码 `2`）。
- `--prompt-text <text>` 与 `--input-json '{"prompt": "..."}'` **始终严格保持字面文本**（即使文本开头本身就是 `@` 也不会尝试读取本地文件）。
- **行首结构化指令与同步拦截**：行首空白分隔前缀中的 `/swarm`、`/goal`、系统 `/` 命令、`$skill名`、`/workflow名` 以及正文非反引号内真实存在的工作区 `@相对路径` 会通过双步 ConnectRPC 注入为原生结构化作用域项，并在响应 `activatedCommands`、`swarmState`、`goalState` 中实时回显（句中提及 `/swarm` 保持普通文本零误触发）。若整条提示词以 `@` 开头引用远端工作区文件（如 `@src/App.tsx ...`），请改用 `--prompt-text` 或 `--input-json` 避免被本地 CLI 识别为 `@<local-file>`。若行首使用了仅限桌面 UI / `agy` TUI 的命令（`/feedback`、`/btw`、`/help`、`/usage`、`/mcp`、`/skills`），会在入队前**同步拒绝并返回 `UNSUPPORTED_SLASH_COMMAND`（退出码 `2`）**，绝不产生孤儿空会话。
- `--auto-answer-minutes <minutes>`（可选，`>= 0` 的有限数字；非法值返回 `INVALID_ARGS`，退出码 `2`）：覆盖本任务的 `waiting_input` 超时自动选 `(Recommended)` 分钟数（`0` = 关闭；不传则继承 Host 的 `autoAnswerRecommendedMinutes`）。

```bash
# 字面文本提示词
node cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "在项目根目录新建 hello.txt 并写入 Hello" \
  --pretty

# 结构化激活 /swarm、/goal、$skill 与远端 @path 上下文，并设置 5 分钟超时自动选推荐项
node cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal $ui-ux-pro-max 优化 @src/App.tsx 并补充测试" \
  --auto-answer-minutes 5 \
  --pretty

# 显式从本地磁盘文件读取提示词（两种等价写法）
node cli/clawbridge-agent.mjs task send --project demo-app --prompt @./prompt.txt --pretty
node cli/clawbridge-agent.mjs task send --project demo-app --prompt-file ./prompt.txt --pretty
```
```json
{
  "ok": true,
  "command": "task.send",
  "reqId": "00000000-0000-4000-8000-000000000107",
  "ts": "2026-12-07T12:06:00.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "status": "queued",
    "queuePosition": 1,
    "activeTaskId": null,
    "autoAnswerMinutes": 0,
    "activatedCommands": ["/swarm", "/goal", "$ui-ux-pro-max"],
    "swarmState": null,
    "goalState": {
      "active": true,
      "state": "STATE_ACTIVE",
      "completed": false,
      "cancelled": false,
      "markerFound": false,
      "marker": null,
      "continuationCount": 0
    },
    "createdAt": "2026-12-07T12:06:00.000Z"
  },
  "exitCode": 0
}
```

#### (7) `task message --id <task_id> --prompt <文本或@文件> [--prompt-file <文件>] [--prompt-text <文本>] [--model <模型>]` —— 向已有任务原会话续发结构化指令或追问
- **功能说明**：无需新建会话，直接复用目标任务已绑定的 `conversationId`，通过 `LanguageServerService/SendUserCascadeMessage`（`deliveryStrategy: "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION"`）向同一上下文追加结构化斜杠命令（如 `/learn`、`/compact`、`/goal`、`$skill`、`@相对路径`）或普通追问。
- **生命周期衔接**：
  - **已结束任务重激活**：若目标任务处于 `completed`、`failed` 或 `cancelled` 终态且当前单并发槽位空闲，自动重新拍取工作区快照、将任务状态切回 `running` 并合并历史 `filesChanged` 与 `activatedCommands`（若另一任务正占用 `activeTaskId`，返回 `PROJECT_BUSY`，退出码 `7`）；
  - **运行中任务无缝排队注入**：若目标任务正在 `running`，直接以 `NEXT_INVOCATION` 策略注入下一轮输入并重置空闲确认计数。
- **确定性错误与退出码**：
  - 退出码 **`2`**（`INVALID_ARGS` / `PROMPT_FILE_NOT_FOUND` / `UNSUPPORTED_SLASH_COMMAND`）：缺少 `--id` 或 `--prompt`、本地提示词文件不存在，或行首包含 `/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 等不支持远程下发的命令；
  - 退出码 **`7`**（`TASK_NOT_FOUND` / `PROJECT_BUSY`）：任务 ID 不存在、任务仍在 `queued` 尚未创建会话，或单并发执行槽位正被其他任务占用；
  - 退出码 **`8`**（`TASK_WAITING_INPUT`）：目标任务当前正停在 `ask_question`（`waiting_input`），Host 会阻止用普通聊天消息冲乱挂起工具步，并明确提示先执行 `clawbridge-agent task answer --id <task_id> ...`。

```bash
# 向已完成或运行中的任务续发 /learn + @README.md 结构化指令
node cli/clawbridge-agent.mjs task message \
  --id task_example01_00000001 \
  --prompt "/learn 总结 @README.md 中的构建约定" \
  --pretty

# 从本地文件读取追问内容并指定本轮模型
node cli/clawbridge-agent.mjs task message \
  --id task_example01_00000001 \
  --prompt-file ./followup.md \
  --model flash \
  --pretty
```
```json
{
  "ok": true,
  "command": "task.message",
  "reqId": "00000000-0000-4000-8000-000000000113",
  "ts": "2026-12-07T12:10:00.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "previousStatus": "completed",
    "status": "running",
    "delivered": true,
    "deliveryStrategy": "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION",
    "activatedCommands": ["/swarm", "/goal", "$ui-ux-pro-max", "/learn"],
    "turnActivatedCommands": ["/learn"],
    "activatedSkills": [],
    "attachedPaths": ["README.md"],
    "swarmState": null,
    "goalState": null,
    "updatedAt": "2026-12-07T12:10:00.000Z"
  },
  "exitCode": 0
}
```

#### (8) `task status --id <task_id>` —— 查任务进度、`activatedCommands` / `swarmState` / `goalState` 与完整 `pendingQuestion`
> 建议云端轮询间隔设为 `>= 4s`（适配中继单 IP 每分钟 20 次新连接频控保护）。

- **结构化状态可观测字段（`task status` 与 `task output` 均固定返回）**：
  - `activatedCommands`（`string[]`）：本任务累计激活的行首结构化命令/技能列表（普通纯文本任务为 `[]`）；
  - `swarmState`（`object | null`）：原生 `/swarm` 落盘后返回蜂群成员数、活跃 Worker 数、看板消息序号与 `[done]` 状态（非蜂群任务为 `null`）；
  - `goalState`（`object | null`）：激活 `/goal` 后返回 `STATE_ACTIVE` / `STATE_COMPLETED` / `STATE_CANCELLED`、完成标记与续跑次数（非目标任务为 `null`）。
- 当远端停在 `ask_question` 时，`status` 为 `"waiting_input"`，`pendingQuestion` 返回完整题干与 1..N 编号选项（非 `waiting_input` 时 `pendingQuestion` 为 `null`）：

```bash
node cli/clawbridge-agent.mjs task status --id task_example01_00000001 --pretty
```
```json
{
  "ok": true,
  "command": "task.status",
  "reqId": "00000000-0000-4000-8000-000000000108",
  "ts": "2026-12-07T12:06:10.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "status": "waiting_input",
    "queuePosition": null,
    "stepCount": 3,
    "replyPreview": "",
    "activatedCommands": ["/swarm", "/goal", "$ui-ux-pro-max"],
    "swarmState": null,
    "goalState": {
      "active": true,
      "state": "STATE_ACTIVE",
      "completed": false,
      "cancelled": false,
      "markerFound": false,
      "marker": null,
      "continuationCount": 0
    },
    "pendingQuestion": {
      "questionId": "traj_00000000-0000-4000-8000-000000000401_step_2",
      "trajectoryId": "00000000-0000-4000-8000-000000000401",
      "stepIndex": 2,
      "toolCallId": "call_example_ask_01",
      "allowFreeText": true,
      "detectedAt": "2026-12-07T12:06:08.000Z",
      "autoAnswerMinutes": 0,
      "autoAnswerAt": null,
      "questions": [
        {
          "questionIndex": 0,
          "question": "Which build profile should we use?",
          "isMultiSelect": false,
          "allowFreeText": true,
          "recommendedOption": 1,
          "options": [
            {
              "index": 1,
              "id": "1",
              "title": "Release optimized",
              "description": "LTO + O3",
              "label": "Release optimized — LTO + O3",
              "rawText": "(Recommended) Release optimized — LTO + O3",
              "isRecommended": true
            },
            {
              "index": 2,
              "id": "2",
              "title": "Debug symbols",
              "description": "Fast incremental",
              "label": "Debug symbols — Fast incremental",
              "rawText": "Debug symbols — Fast incremental",
              "isRecommended": false
            }
          ]
        }
      ]
    },
    "waitingInputSince": "2026-12-07T12:06:08.000Z",
    "autoAnswerMinutes": 0,
    "autoAnswered": false,
    "autoAnsweredCount": 0,
    "createdAt": "2026-12-07T12:06:00.000Z",
    "startedAt": "2026-12-07T12:06:01.000Z",
    "finishedAt": null,
    "updatedAt": "2026-12-07T12:06:08.000Z",
    "warning": null,
    "error": null
  },
  "exitCode": 0
}
```

#### (9) `task output --id <task_id>` —— 取回完整回复、变更文件清单、`activatedCommands` / `swarmState` / `goalState`、`pendingQuestion` 与 `answerHistory`
- 当任务处于 `waiting_input` 时，`task output`（`isFinal: false`）同样返回完整 `pendingQuestion`；任务完成后（`isFinal: true`），`pendingQuestion` 置为 `null`，并持久化保留 `activatedCommands`、`swarmState`、`goalState`、`autoAnswered`、`autoAnsweredCount` 与 `answerHistory[]` 回答审计链。

```bash
node cli/clawbridge-agent.mjs task output --id task_example01_00000001 --pretty
```
```json
{
  "ok": true,
  "command": "task.output",
  "reqId": "00000000-0000-4000-8000-000000000109",
  "ts": "2026-12-07T12:06:25.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "status": "completed",
    "isFinal": true,
    "activatedCommands": ["/swarm", "/goal", "$ui-ux-pro-max"],
    "swarmState": {
      "active": true,
      "isBusy": false,
      "swarmId": "00000000-0000-4000-8000-000000000301",
      "title": "Release Build Optimization",
      "createdAt": "2026-12-07T12:06:02.000Z",
      "hasPlan": false,
      "memberCount": 3,
      "nonCoordinatorMembers": ["builder", "verifier"],
      "daemonMemberIds": [],
      "activeWorkerCount": 0,
      "unkilledWorkerCount": 0,
      "boardMessageCount": 5,
      "latestBoardSeq": 5,
      "hasDonePost": true,
      "coordinatorDonePost": true,
      "coordinatorUnreadWakeup": false,
      "recentActivityMs": 10000,
      "totalWorkerTranscriptLines": 22
    },
    "goalState": {
      "active": false,
      "state": "STATE_COMPLETED",
      "completed": true,
      "cancelled": false,
      "markerFound": true,
      "marker": "<!-- GOAL_COMPLETE -->",
      "continuationCount": 1
    },
    "pendingQuestion": null,
    "waitingInputSince": null,
    "replyText": "已按 Release optimized 配置完成构建并写入 hello.txt",
    "messages": [
      {
        "stepIndex": 3,
        "role": "assistant",
        "text": "已按 Release optimized 配置完成构建并写入 hello.txt",
        "createdAt": "2026-12-07T12:06:17.000Z"
      }
    ],
    "toolActions": [
      {
        "stepIndex": 1,
        "tool": "ask_question"
      },
      {
        "stepIndex": 2,
        "tool": "write_file"
      }
    ],
    "filesChanged": [
      {
        "path": "hello.txt",
        "absolutePath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app\\hello.txt",
        "changeType": "created",
        "sizeBytes": 5,
        "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
      }
    ],
    "harvestedAt": "2026-12-07T12:06:18.000Z",
    "autoAnswered": false,
    "autoAnsweredCount": 0,
    "answerHistory": [
      {
        "answeredAt": "2026-12-07T12:06:12.000Z",
        "questionId": "traj_00000000-0000-4000-8000-000000000401_step_2",
        "trajectoryId": "00000000-0000-4000-8000-000000000401",
        "stepIndex": 2,
        "questionIndex": 0,
        "question": "Which build profile should we use?",
        "mode": "option",
        "selectedOptionNumbers": [1],
        "selectedOptionIds": ["1"],
        "selectedOptionTitles": ["Release optimized"],
        "selectedOptionLabels": ["Release optimized — LTO + O3"],
        "freeText": null,
        "autoAnswered": false,
        "selectionRule": "manual",
        "waitedMs": 4000,
        "configuredAutoAnswerMinutes": 0,
        "answeredBy": "agent-cli-01",
        "answers": [
          {
            "questionIndex": 0,
            "question": "Which build profile should we use?",
            "mode": "option",
            "selectedOptionNumbers": [1],
            "selectedOptionIds": ["1"],
            "selectedOptionTitles": ["Release optimized"],
            "selectedOptionLabels": ["Release optimized — LTO + O3"],
            "freeText": null
          }
        ]
      }
    ],
    "warning": null,
    "error": null
  },
  "exitCode": 0
}
```

#### (10) `task answer --id <task_id> [--option <N> | --text <freeText>] [--question <idx>] [--question-id <qid>]` —— 无头回答 `waiting_input` 问题

- **单选 / 多选选项**：`--option 1`（1-based 序号 `1..N`）；当 `isMultiSelect: true` 时支持逗号分隔多选 `--option 1,3`。
- **自定义自由文本**：`--text "Custom profile: RelWithDebInfo + LTO"`。
- **子题索引与并发保护**：`--question <idx>` 指定 0-based 子题序号（默认 `0`）；`--question-id <qid>` 可选校验当前 `questionId` 未发生切换。
- **多问题问卷批量回答**：`--input-json '{"id":"<task_id>","answers":[{"questionIndex":0,"option":[1,3]},{"questionIndex":1,"text":"self-hosted-runner"}]}'`。
- **确定性错误退出码**：`2`（`INVALID_ARGS` / 旧版 Host `UNKNOWN_COMMAND`）、`7`（`TASK_NOT_FOUND`）、`8`（`TASK_ALREADY_FINISHED` / `TASK_NOT_WAITING_INPUT`）。

```bash
node cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1 --pretty
node cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1,3 --question 0 --pretty
node cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --text "Custom profile: RelWithDebInfo + LTO" --pretty
```
```json
{
  "ok": true,
  "command": "task.answer",
  "reqId": "00000000-0000-4000-8000-000000000110",
  "ts": "2026-12-07T12:06:12.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "previousStatus": "waiting_input",
    "status": "running",
    "answered": true,
    "answerRecord": {
      "answeredAt": "2026-12-07T12:06:12.000Z",
      "questionId": "traj_00000000-0000-4000-8000-000000000401_step_2",
      "trajectoryId": "00000000-0000-4000-8000-000000000401",
      "stepIndex": 2,
      "questionIndex": 0,
      "question": "Which build profile should we use?",
      "mode": "option",
      "selectedOptionNumbers": [1],
      "selectedOptionIds": ["1"],
      "selectedOptionTitles": ["Release optimized"],
      "selectedOptionLabels": ["Release optimized — LTO + O3"],
      "freeText": null,
      "autoAnswered": false,
      "selectionRule": "manual",
      "waitedMs": 4000,
      "configuredAutoAnswerMinutes": 0,
      "answeredBy": "agent-cli-01",
      "answers": [
        {
          "questionIndex": 0,
          "question": "Which build profile should we use?",
          "mode": "option",
          "selectedOptionNumbers": [1],
          "selectedOptionIds": ["1"],
          "selectedOptionTitles": ["Release optimized"],
          "selectedOptionLabels": ["Release optimized — LTO + O3"],
          "freeText": null
        }
      ]
    }
  },
  "exitCode": 0
}
```

#### (11) `task cancel --id <task_id>` —— 取消排队、运行中或等待回答中的任务
```bash
node cli/clawbridge-agent.mjs task cancel --id task_example01_00000002 --pretty
```
```json
{
  "ok": true,
  "command": "task.cancel",
  "reqId": "00000000-0000-4000-8000-000000000111",
  "ts": "2026-12-07T12:07:00.000Z",
  "data": {
    "taskId": "task_example01_00000002",
    "previousStatus": "queued",
    "status": "cancelled",
    "cancelled": true,
    "cancelledAt": "2026-12-07T12:07:00.000Z",
    "cancelRpcResult": null
  },
  "exitCode": 0
}
```

#### (12) `tasks list [--project <名>] [--limit <n>]` —— 查询本机持久化历史任务列表
- **数据源**：读取本机 `%APPDATA%\clawbridge-agent\tasks.json` 中的持久化任务记录。
- **过滤与排序**：支持 `--project <名>`（大小写不敏感）过滤，按创建时间倒序（最新任务优先）返回。
- **分页上限**：`--limit <n>` 默认为 **`20`**，必须为 `>= 1` 的正整数（Host 端上限为 `500`；非法值如 `0`、`-1`、`abc`、`1.5` 返回 `INVALID_ARGS`，退出码 `2`）。同样支持 `--input-json '{"project":"demo-app","limit":10}'`。
- **旧版 Host 兼容**：若连接到尚未实现 `tasks.list` 的旧版 Host，CLI 会明确返回 `ok: false`、`error.code: "UNKNOWN_COMMAND"`、退出码 `2` 并指出 Host 不支持该命令，绝不假装成功。

```bash
# 查看最近 20 条任务
node cli/clawbridge-agent.mjs tasks list --pretty

# 按项目过滤并限制返回前 5 条
node cli/clawbridge-agent.mjs tasks list --project demo-app --limit 5 --pretty
```
```json
{
  "ok": true,
  "command": "tasks.list",
  "reqId": "00000000-0000-4000-8000-000000000112",
  "ts": "2026-12-07T12:08:00.000Z",
  "data": {
    "total": 1,
    "totalMatched": 1,
    "limit": 5,
    "project": "demo-app",
    "tasks": [
      {
        "taskId": "task_example01_00000001",
        "id": "task_example01_00000001",
        "project": "demo-app",
        "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "title": "[Agent] 在项目根目录新建 hello.txt 并写入 Hello",
        "status": "completed",
        "createdAt": "2026-12-07T12:06:00.000Z",
        "startedAt": "2026-12-07T12:06:01.000Z",
        "finishedAt": "2026-12-07T12:06:18.000Z",
        "updatedAt": "2026-12-07T12:06:18.000Z"
      }
    ]
  },
  "exitCode": 0
}
```

### 4.4 外部 AI Agent 轮询与 `waiting_input` 交互范式（Bash & Python）

#### Bash 轮询与回答示例

```bash
#!/usr/bin/env bash
set -euo pipefail

CLI="node ./cli/clawbridge-agent.mjs"
$CLI status >/dev/null
$CLI projects create --name demo-app || true

SEND_JSON="$($CLI task send --project demo-app --prompt-file ./task-spec.md)"
TASK_ID="$(node -e 'console.log(JSON.parse(process.argv[1]).data.taskId)' "$SEND_JSON")"

while true; do
  sleep 5
  STATUS_JSON="$($CLI task status --id "$TASK_ID")"
  STATE="$(node -e 'console.log(JSON.parse(process.argv[1]).data.status)' "$STATUS_JSON")"

  if [[ "$STATE" == "waiting_input" ]]; then
    QID="$(node -e 'console.log(JSON.parse(process.argv[1]).data.pendingQuestion.questionId)' "$STATUS_JSON")"
    REC="$(node -e 'console.log(JSON.parse(process.argv[1]).data.pendingQuestion.questions[0]?.recommendedOption ?? "")' "$STATUS_JSON")"
    if [[ -n "$REC" ]]; then
      $CLI task answer --id "$TASK_ID" --question-id "$QID" --option "$REC" >/dev/null
    else
      $CLI task answer --id "$TASK_ID" --question-id "$QID" --text "Use standard production defaults" >/dev/null
    fi
    continue
  fi

  if [[ "$STATE" == "completed" || "$STATE" == "failed" || "$STATE" == "cancelled" ]]; then
    break
  fi
done

$CLI task output --id "$TASK_ID" --pretty
```

#### Python 轮询与回答示例

```python
import json, subprocess, time

CLI_CMD = ["node", "./cli/clawbridge-agent.mjs"]

def call_agent_cli(*args: str) -> dict:
    proc = subprocess.run([*CLI_CMD, *args], capture_output=True, text=True)
    payload = json.loads(proc.stdout)
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"CLI error (exit={proc.returncode}): {payload.get('error')}")
    return payload["data"]

call_agent_cli("status")
task_id = call_agent_cli("task", "send", "--project", "demo-app", "--prompt", "配置构建方案并验证")["taskId"]

while True:
    time.sleep(5)
    st = call_agent_cli("task", "status", "--id", task_id)
    if st["status"] == "waiting_input" and st.get("pendingQuestion"):
        pq = st["pendingQuestion"]
        answers = [
            {"questionIndex": q["questionIndex"], "option": q["recommendedOption"]}
            if q.get("recommendedOption")
            else {"questionIndex": q["questionIndex"], "text": "Proceed with standard defaults"}
            for q in pq["questions"]
        ]
        call_agent_cli(
            "task",
            "answer",
            "--input-json",
            json.dumps({"id": task_id, "questionId": pq["questionId"], "answers": answers}),
        )
        continue
    if st["status"] in ("completed", "failed", "cancelled"):
        break

out = call_agent_cli("task", "output", "--id", task_id)
print("Reply:", out["replyText"], "AnswerHistory:", out["answerHistory"])
```

---

## 5. 自测与验收命令（Self-Test）

1. **轻量本地 Mock 自测（零 Windows / Antigravity / 外网依赖，跨平台）**：
   ```bash
   cd ClawBridge/agent
   npm install
   npm run selftest:mock
   ```
   使用内置进程内 Mock Protocol v1 Relay（`ws://127.0.0.1:<ephemeral>`）+ 临时目录占位配置（不读取用户本机真实配置）+ 本地隔离 Mock Antigravity Hub + SQLite `conversation_summaries.db` + 真实 `host/index.mjs`、管理器与驱动运行全套校验（Suites `(a)`–`(h)` + 57 项参数校验：含令牌编解码、`MISSING_CONFIG`、`--prompt` 字面量边界、工作区沙箱、`status.hostVersion` / `autoAnswerRecommendedMinutes`、`tasks list`、`projects purge`、`waiting_input` 双接口 `pendingQuestion`、`task answer` 选项/多选/自由文本/多题 `answers[]` 与 `2`/`7`/`8` 退出码、超时自动选 `(Recommended)` 与 `AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION` 安全护栏、以及 Suite `(h)` 行首 `/swarm /goal` / `$skill` / `/workflow` / `@path` 结构化载荷、句中 `/swarm` 零误触发、`/usage` 等 `UNSUPPORTED_SLASH_COMMAND` 退出码 `2`、`/swarm` Turn-1 休眠与 `/goal` `goal_stop` 续跑护栏、`task message` 终态重激活与 `TASK_WAITING_INPUT` 退出码 `8` 校验）。全部通过后输出 `MOCK_SELFTEST_PASSED`，退出码为 `0`。

2. **完整端到端验收套件（需要真实 Windows Host + Antigravity + 同级 `../relay` 与 `../bridge` 或线上环境）**：
   ```bash
   cd ClawBridge/agent

   # (A) 完整 6 阶段本地 WSS + Windows 计划任务 + 真实 Antigravity 验收
   #     要求存在同级 ../relay 与 ../bridge（或设置 CLAWBRIDGE_RELAY_DIR / CLAWBRIDGE_BRIDGE_DIR）；
   #     在独立 clawbridge-agent 仓库中缺失这两个目录时会以退出码 2 退出并提示改用 selftest:mock 或 --external。
   npm run selftest

   # (B) 外部调用端针对已部署中继与运行中 Windows Host 的 E2E 验收
   CLAWBRIDGE_AGENT_RELAY_URL="wss://relay.example.com" \
   CLAWBRIDGE_AGENT_TOKEN="cbag1_<example-caller-token>" \
   node ./scripts/selftest-e2e.mjs --external
   ```
