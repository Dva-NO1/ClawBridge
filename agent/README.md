# ClawBridge Agent Edition (`clawbridge-agent`)

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

**通过自建 ClawBridge 中继，远程以纯 JSON CLI / 程序化方式安全驱动 Windows 主机上的 Antigravity IDE —— 零中继改动、零入站端口开放、原生支持 `/swarm` 多智能体、技能透传与 `ask_question`（`waiting_input` / `task answer`）无头问答交互。**

> 返回仓库首页：[../README.md](../README.md) ｜ VPS 中继部署指南：[../relay/README.md](../relay/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md) ｜ 深入架构原理与运维手册：[./docs/AGENT_EDITION_GUIDE.md](./docs/AGENT_EDITION_GUIDE.md)

---

## 1. 项目简介

`clawbridge-agent` 为外部 **AI Agent、MCP Server、CI/CD 流水线与自动化脚本** 提供了一套标准化远程控制接口，用于经由现有的 ClawBridge WebSocket 中继（Protocol v1）安全操控 Windows 桌面端的 **Antigravity**：

- **零中继 / 零移动端改动**：复用现有 ClawBridge Protocol v1 中继的独立配对转发通道，Host 端使用 `ag-host-<uuid>` ⇄ `ag-caller-<uuid>` 独立配对，与手机端通道完全隔离、互不可见。
- **纯 JSON 输入输出 + 确定性退出码**：CLI 全部子命令输出统一结构化 JSON，并按错误类别返回确定性退出码（`0`–`8`），便于被任意 Agent 框架或 MCP 工具直接解析调用。
- **完整任务生命周期与工作区防护**：支持项目列出/新建/软删/回收站彻底清理，异步任务下发（单并发持久化 FIFO 队列）、状态轮询、完整回复与工作区文件 SHA-256 变更提取、任务取消与历史列表查询。
- **一等 `waiting_input` 状态、`task answer` 无头回答与超时自动回答策略**：当远端 Antigravity 调用内置 `ask_question` 工具询问构建选项或设计决策时，`task status` 与 `task output` 均实时暴露 `status: "waiting_input"` 及完整 `pendingQuestion`（题干、1..N 编号选项、`(Recommended)` 推荐标记、多选与自由文本支持）；外部 Agent 可通过 `task answer`（`--option` / `--text` / `--input-json` `answers[]`）零桌面 UI 无头提交回答，亦可按需开启超时自动选 `(Recommended)` 策略并保留完整 `answerHistory` 审计记录。
- **原生结构化 `/swarm`、`/goal`、`$skill`、`@path` 协议与 `task message` 会话续发**：通过双步 ConnectRPC（无 `prompt` `CreateConversation` + 动态 `GetSlashCommands` / `GetAllWorkflows` + 结构化 `SendUserCascadeMessage`）100% 原生激活远端 `/swarm` 蜂群（生成 `.system_generated/swarm/`）与 `/goal` 服务端 `goal_stop` 强校验续跑钩子，支持通过 `task message` 向已有会话续发指令，并在 `task status` / `task output` 中实时暴露 `activatedCommands`、`swarmState` 与 `goalState`（内置严格行首前缀防误触发规则与桌面专属命令前置报错拦截）。

### 系统架构

```text
┌──────────────────────────────┐        WSS (Protocol v1)        ┌─────────────────────────────┐
│  外部调用端 (Caller)          │ ──────────────────────────────▶ │  ClawBridge Relay 中继       │
│  MCP / AI Agent / 脚本        │   cbag1_<example-caller-token>  │  wss://relay.example.com    │
│  cli/clawbridge-agent.mjs    │   Relay SHA-256 + appSecret     │  按 pairId 隔离转发，零改动   │
└──────────────────────────────┘                                 └──────────────┬──────────────┘
                                                                                │ WSS 主动外连 (无入站端口)
                                                                                ▼
┌──────────────────────────────┐     ConnectRPC + SQLite/Logs    ┌─────────────────────────────┐
│  本机 Antigravity LS          │ ◀─────────────────────────────  │  Windows 常驻宿主 (Host)     │
│  language_server.exe (Hub)   │   http://127.0.0.1:<httpPort>   │  host/index.mjs             │
│  对话 / 文件读写 / ask_question│   登录态、轨迹等待步与交互回填   │  cbhost1_* + 沙箱 + 审计日志 │
└──────────────────────────────┘                                 └─────────────────────────────┘
```

---

## 2. 快速开始

### 2.1 前置条件

| 组件 | 要求 |
| :--- | :--- |
| **Windows 被控端（Host）** | Windows 10/11、已安装并登录 **Antigravity**（本机桌面端保持有效登录会话）、**Node.js >= 22.5**（Host 端依赖内置 `node:sqlite` 读取会话状态） |
| **外部调用端（Caller）** | Windows / Linux / macOS 均可、**Node.js >= 20** |
| **ClawBridge 中继（Relay）** | 一个可访问的 ClawBridge Protocol v1 中继地址（例如 `wss://relay.example.com`） |

---

### 2.2 Host 安装与配对（Windows 被控端）

1. 在 Windows 主机获取本仓库并进入 `agent/` 子目录（若将 `agent/` 单独复制到了其他目录，进入对应目录即可）：

```powershell
git clone https://github.com/Dva-NO1/ClawBridge.git
cd ClawBridge\agent
```

2. 一键安装依赖、向中继注册独立双令牌配对，并安装静默开机自启计划任务 `ClawBridgeAgentHost`：

```powershell
# A. 若使用正规域名证书中继：
powershell -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
  -RelayUrl "wss://relay.example.com" `
  -WorkspaceRoot "$env:USERPROFILE\Desktop\AntigravityProjects"

# B. 若使用 relay/deploy/deploy.sh 默认免域名公网 IPv4 自签 TLS 中继，附加 -TrustSelfSigned：
powershell -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
  -RelayUrl "wss://203.0.113.10:8443" `
  -WorkspaceRoot "$env:USERPROFILE\Desktop\AntigravityProjects" `
  -TrustSelfSigned
```

> 若未传入 `-RelayUrl`，脚本会读取环境变量 `$env:CLAWBRIDGE_AGENT_RELAY_URL`；两者皆为空时会报错中止。

安装脚本会自动完成以下工作：
1. 执行 `npm install --omit=dev --no-audit --no-fund` 安装运行依赖；
2. 调用 `scripts/provision-pair.mjs` 在指定中继上创建独立的 `ag-host-<uuid>` ⇄ `ag-caller-<uuid>` 配对并签发双端令牌；
3. 将 Host 配置写入 `%APPDATA%\clawbridge-agent\config.json`（格式参考 [`config.example.json`](./config.example.json)）；
4. 将外部调用端凭证导出至 `%APPDATA%\clawbridge-agent\caller-credentials.json`；
5. 注册并启动后台无黑窗 Windows 计划任务 `ClawBridgeAgentHost`（通过 `scripts/run-hidden.vbs` 启动，完全独立于手机版 `ClawBridge` 计划任务）。

#### 常用运维命令（Host 侧）

```powershell
# 轮换并作废旧令牌（重新生成双端配对与密钥）
powershell -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
  -RelayUrl "wss://relay.example.com" `
  -RotateTokens

# 仅执行配对脚本（不注册计划任务，例如配合手动运行 `npm run host`）
node .\scripts\provision-pair.mjs --relay wss://relay.example.com --workspace-root "$env:USERPROFILE\Desktop\AntigravityProjects"

# 卸载计划任务与后台进程（默认保留 tasks.json、recycle-bin 与审计日志）
powershell -ExecutionPolicy Bypass -File .\scripts\uninstall-agent-service.ps1

# 卸载并一并清除 %APPDATA%\clawbridge-agent 全部本地数据
powershell -ExecutionPolicy Bypass -File .\scripts\uninstall-agent-service.ps1 -PurgeData
```

---

### 2.3 Caller 安装与凭证配置（外部调用端）

1. 在外部机器（云服务器、AI Agent 容器或本地控制端）拉取仓库并安装依赖（仅依赖 `ws` 一个轻量包）：

```bash
git clone https://github.com/Dva-NO1/ClawBridge.git
cd ClawBridge/agent
npm install --omit=dev
# 可选：链接为系统全局命令 `clawbridge-agent`
# npm link
```

2. 从 Windows Host 的 `%APPDATA%\clawbridge-agent\caller-credentials.json` 中复制 `callerToken`（以 `cbag1_` 开头），并配置环境变量（参考 [`.env.example`](./.env.example)）：

```bash
export CLAWBRIDGE_AGENT_RELAY_URL="wss://relay.example.com"
export CLAWBRIDGE_AGENT_TOKEN="cbag1_<example-caller-token>"
export CLAWBRIDGE_CALLER_ID="agent-cli-01"
```

3. 或者使用 JSON 配置文件免去每次导出环境变量。CLI 按以下优先级自动查找配置文件：
   1. `CLAWBRIDGE_CALLER_CONFIG` 环境变量指定的路径
   2. `~/.clawbridge-agent/caller.json`
   3. `%APPDATA%\clawbridge-agent\caller-credentials.json`（Windows 默认导出路径）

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

> Host 侧手动配置模板请参考 [`config.example.json`](./config.example.json)：
> ```json
> {
>   "relayUrl": "wss://relay.example.com",
>   "hostToken": "cbhost1_<example-host-token>",
>   "hostDeviceId": "ag-host-example-01",
>   "hostDeviceToken": "<64-hex-host-device-token>",
>   "callerDeviceId": "ag-caller-example-01",
>   "callerSecretSha256": "<64-hex-sha256-of-app-secret>",
>   "trustSelfSigned": false,
>   "workspaceRootDir": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects",
>   "antigravityExePath": "C:\\Users\\<your-user>\\AppData\\Local\\Programs\\antigravity\\Antigravity.exe",
>   "launchTimeoutMs": 45000,
>   "maxTaskRuntimeMs": 7200000,
>   "autoAnswerRecommendedMinutes": 0
> }
> ```

4. 验证连通性：

```bash
node ./cli/clawbridge-agent.mjs status --pretty
```

---

### 2.4 凭证文件与环境变量逐项说明（Host 端 + Caller 端全量对照）

#### A. Windows 电脑端 Host 配置文件（`%APPDATA%\clawbridge-agent\config.json`）与环境变量

| JSON 字段名 | 对应覆盖环境变量 | 默认值 | 详细说明 |
| :--- | :--- | :--- | :--- |
| `relayUrl` | `CLAWBRIDGE_AGENT_RELAY_URL` | 必填（无硬编码默认服务器） | 外网中继地址（如 `wss://203.0.113.10:8443` 或 `wss://relay.yourdomain.com`）。自动将 `https://` 规范化为 `wss://`。 |
| `hostToken` | `CLAWBRIDGE_AGENT_HOST_TOKEN` | `install-agent-service.ps1` 自动签发 | `cbhost1_` 开头的本机专用令牌（内含 `hostDeviceId`、`hostDeviceToken` 与 `callerSecretSha256`）。不可用于 Caller 端。 |
| `hostDeviceId` | *(从 `hostToken` 解析)* | `ag-host-<uuid>` | 本机在中继上注册的独立 Bridge 设备 ID（与手机版 `ClawBridge` 的设备 ID 完全隔离）。 |
| `hostDeviceToken` | *(从 `hostToken` 解析)* | 64 位十六进制随机串 | 中继签发给本机 Host 的连接鉴权密钥（中继侧仅存其 SHA-256 哈希）。 |
| `callerDeviceId` | — | `ag-caller-<uuid>` | 与本机绑定的外部调用端设备 ID 记录。 |
| `callerSecretSha256` | *(从 `hostToken` 解析)* | 64 位十六进制 SHA-256 | 外部调用端应用层密钥 `appSecret` 的 SHA-256 摘要，Host 在每条请求到达时执行常量时间校验。 |
| `workspaceRootDir` | `CLAWBRIDGE_AGENT_WORKSPACE_ROOT` | `%USERPROFILE%\Desktop\AntigravityProjects` | 受管工作区沙箱根目录。`projects create` 与 `projects delete` **只允许操作该目录之下的子目录**，严禁越界。 |
| `antigravityExePath` | `CLAWBRIDGE_ANTIGRAVITY_EXE` | `%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe` | 本机 Antigravity 主程序路径；当检测到 Antigravity 未运行时，Host 会自动后台拉起该程序。 |
| `trustSelfSigned` | `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` | `false` | 连接 `deploy.sh` 免域名公网 IP 自签 TLS 证书中继时设为 `true`；正规域名证书保持 `false`。 |
| `launchTimeoutMs` | — | `45000` | 自动拉起 `Antigravity.exe` 后等待本地 Hub 就绪的最大超时毫秒数（45 秒）。 |
| `maxTaskRuntimeMs` | — | `7200000` | 单个任务最长允许执行时间（默认 2 小时，超时自动调用 `CancelCascadeInvocation` 中止并标记失败）。 |
| `autoAnswerRecommendedMinutes` | `CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES` | `0`（关闭） | `waiting_input` 全局超时自动选 `(Recommended)` 分钟数（`>= 0` 有限数字；单任务可用 `task send --auto-answer-minutes <min>` 覆盖；若题目无 `(Recommended)` 选项则触发 `AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION` 安全护栏，绝不盲猜）。 |
| *(目录位置)* | `CLAWBRIDGE_AGENT_DATA_DIR` | `%APPDATA%\clawbridge-agent` | 指定 Host 配置文件、`tasks.json`、`recycle-bin\` 与 `logs\` 的根目录。 |

#### B. 外部调用端 Caller 凭证文件（`~/.clawbridge-agent/caller.json`）与环境变量

> Windows Host 执行完安装脚本后，会在 `%APPDATA%\clawbridge-agent\caller-credentials.json` 自动生成一份可直接复制到外部云主机保存为 `~/.clawbridge-agent/caller.json` 的凭证文件。

| JSON 字段名 | 对应环境变量 | 对应 CLI 参数 | 默认值与说明 |
| :--- | :--- | :--- | :--- |
| `relayUrl` | `CLAWBRIDGE_AGENT_RELAY_URL` | `--relay <url>` | **必填**。与 Windows Host 连接的同一个中继地址。 |
| `callerToken`（或 `token`） | `CLAWBRIDGE_AGENT_TOKEN` | `--token <cbag1_...>` | **必填**。`cbag1_` 开头的外部调用端专用令牌（内含 `callerDeviceId`、`callerDeviceToken` 与 256-bit `appSecret`）。请妥善保密，泄露时在 Host 执行 `-RotateTokens` 即可立即作废。 |
| `callerId` | `CLAWBRIDGE_CALLER_ID` | `--caller-id <id>` | 默认 `cli-<主机名>`。调用方身份标识，会原样记录到电脑端 `logs/commands.jsonl`、`answerRecord.answeredBy` 与删除审计 `deletedBy` 字段。 |
| `timeoutMs` | `CLAWBRIDGE_AGENT_TIMEOUT_MS` | `--timeout <ms>` | 默认 `65000`（最低 `3000`）。单次 CLI RPC 请求等待响应的最大毫秒数（`task send` 异步秒回，不会受任务长耗时阻塞）。 |
| `trustSelfSigned` | `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` | `--trust-self-signed` | 默认 `false`。当连接免域名自签 IP 证书中继（如 `wss://203.0.113.10:8443`）时设为 `true`。 |
| *(配置文件路径)* | `CLAWBRIDGE_CALLER_CONFIG` | — | 显式指定 Caller JSON 凭证文件路径（未设时默认读 `~/.clawbridge-agent/caller.json`）。 |

---

### 2.5 5 分钟全流程实操演练（派发 `/swarm /goal` → 查状态 → 回答 `waiting_input` → `task message` 追问）

完成上述凭证配置后，外部 AI Agent 或开发者可直接按以下 6 步复制执行，完整走通所有核心能力：

```bash
# 第 1 步：确认 Host 在线并创建受管工作区项目（已存在时可跳过）
node ./cli/clawbridge-agent.mjs status --pretty
node ./cli/clawbridge-agent.mjs projects create --name demo-app --pretty

# 第 2 步：异步派发任务 —— 行首原生激活 /swarm + /goal + $skill，引用工作区 @文件，并按需设置超时自动选 (Recommended) 分钟数（默认 0 关闭）
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal $ui-ux-pro-max 按 @README.md 完成模块初始化并询问构建配置" \
  --auto-answer-minutes 5 \
  --pretty
# -> 从返回 JSON 的 data.taskId 取出任务 ID（例如 task_example01_00000001）

# 第 3 步：轮询任务状态（建议间隔 >= 4s）—— 实时查看 activatedCommands / swarmState / goalState
# 若远端 Antigravity 调用了 ask_question，data.status 会变为 "waiting_input" 并返回完整 data.pendingQuestion（task output 亦同步返回）
node ./cli/clawbridge-agent.mjs task status --id task_example01_00000001 --pretty

# 第 4 步：当 status === "waiting_input" 时，无头提交回答（三选一，零桌面 UI 操作）：
#   4a. 单选题（按 1..N 编号选择，例如选第 1 项）：
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1 --pretty
#   4b. 多选题（当 pendingQuestion.questions[0].isMultiSelect === true 时，逗号分隔多选）：
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1,3 --pretty
#   4c. 自定义自由文本回答（「其他」方案）：
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --text "采用 RelWithDebInfo + LTO 构建" --pretty

# 第 5 步：在同一会话上下文内追加追问或新结构化指令（支持运行中排队注入，或将已 completed 任务自动重激活为 running）
# 注意：若任务当前正处于 waiting_input，请务必先执行第 4 步 task answer，否则会返回退出码 8 (TASK_WAITING_INPUT)
node ./cli/clawbridge-agent.mjs task message \
  --id task_example01_00000001 \
  --prompt "/learn 总结本次构建配置约定并更新 @README.md" \
  --pretty

# 第 6 步：任务 completed 后取回完整回复、activatedCommands / swarmState / goalState、answerHistory 审计记录与文件 SHA-256 变更清单
node ./cli/clawbridge-agent.mjs task output --id task_example01_00000001 --pretty
```

---

## 3. 命令手册

### 3.1 全局参数

| 参数 | 环境变量 / 配置字段 | 说明 |
| :--- | :--- | :--- |
| `--relay <url>` | `CLAWBRIDGE_AGENT_RELAY_URL` / `relayUrl` | 中继 WebSocket 地址（如 `wss://relay.example.com`），**必填**；缺失时返回 `MISSING_CONFIG`（退出码 `2`） |
| `--token <cbag1_...>` | `CLAWBRIDGE_AGENT_TOKEN` / `token` / `callerToken` | Caller 专用令牌（`cbag1_...`），**必填**；缺失时返回 `MISSING_CONFIG`（退出码 `2`） |
| `--caller-id <id>` | `CLAWBRIDGE_CALLER_ID` / `callerId` | 调用方标识（默认 `cli-<hostname>`），写入审计日志、`answeredBy` 与 `deletedBy` |
| `--timeout <ms>` | `CLAWBRIDGE_AGENT_TIMEOUT_MS` / `timeoutMs` | 单次 RPC 请求超时毫秒数（下限 `3000`，默认 `65000`） |
| `--insecure` / `--trust-self-signed` | `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` / `trustSelfSigned` | 跳过 TLS 证书校验（**仅限本地/自签证书中继，存在安全风险，详见[安全说明](#6-安全说明)**） |
| `--input-json <json-or->` | — | 以 JSON 对象传入子命令参数；传 `-` 时从 `stdin` 读取 |
| `--pretty` | — | 格式化缩进输出 JSON |
| `--help` / `-h` | — | 输出 JSON 格式帮助信息（命令列表、环境变量示例与退出码表） |

---

### 3.2 命令详解与输出样例

> 说明：以下输出均为脱敏后的**示例 JSON**。除 `--pretty` 外，CLI 默认输出单行压缩 JSON。

#### (1) `status` — 查询 Host 在线状态、版本、默认自动回答配置与 Antigravity 运行/登录态

```bash
node ./cli/clawbridge-agent.mjs status --pretty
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

> 若 Antigravity 正在运行但未登录或凭证已失效，Host 会如实返回 `ok: false`、`error.code: "ANTIGRAVITY_NOT_LOGGED_IN"`（退出码 `6`），并在 `error.details` 中附带 `hostVersion`、`antigravity` 与 `queue` 状态，绝不伪造在线成功。

---

#### (2) `projects list` — 列出受管工作区与已注册项目

```bash
node ./cli/clawbridge-agent.mjs projects list --pretty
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

---

#### (3) `projects create` — 在工作区根目录内创建并注册项目

```bash
node ./cli/clawbridge-agent.mjs projects create --name demo-app [--path <subpath>] --pretty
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

> 若 `--path` 试图越界工作区根目录（如 `..\escape`），Host 会拒绝并返回 `WORKSPACE_PATH_FORBIDDEN`（退出码 `7`）。

---

#### (4) `projects delete` — 删除工作区项目（默认移入回收站）

```bash
# 默认软删：移至 %APPDATA%\clawbridge-agent\recycle-bin\ 并生成 manifest.json
node ./cli/clawbridge-agent.mjs projects delete --name demo-app --pretty

# 显式永久删除（不经过回收站）
node ./cli/clawbridge-agent.mjs projects delete --name demo-app --permanent --pretty
```

默认软删输出示例：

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

> `--permanent` 模式下 `permanent` 为 `true`、`mode` 为 `"permanent"`、`recyclePath` 为 `null`。若尝试删除 `workspaceRootDir` 之外的项目，返回 `WORKSPACE_PATH_FORBIDDEN`（退出码 `7`）；若项目有处于 `queued`、`running`、`waiting_input` 或 `waiting_approval` 的活跃任务，返回 `PROJECT_BUSY`（退出码 `7`）。

---

#### (5) `projects purge` — 查看或永久清理回收站项目副本

```bash
# 列出回收站内所有软删除副本（只读，不写入 deletions.jsonl）
node ./cli/clawbridge-agent.mjs projects purge --pretty

# 按项目名（大小写不敏感）或 entryId 永久清理指定副本
node ./cli/clawbridge-agent.mjs projects purge --name demo-app --pretty

# 永久清空回收站内全部副本
node ./cli/clawbridge-agent.mjs projects purge --all --pretty
```

列出模式输出示例：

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

按名称清理输出示例（`--all` 时 `action` 为 `"purge_all"`）：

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

> `--name` 与 `--all` 互斥，同时传入返回 `INVALID_ARGS`（退出码 `2`）；目标不存在返回 `PROJECT_NOT_FOUND`（退出码 `7`）；若对端为未升级的旧版 Host，返回 `UNKNOWN_COMMAND`（退出码 `2`）。

---

#### (6) `task send` — 异步派发任务至持久化 FIFO 队列（支持结构化 `/swarm`、`/goal`、`$skill`、`@path` 与可选 `--auto-answer-minutes`）

```bash
# 结构化激活原生 /swarm + /goal + @工作区文件
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal 按 @README.md 在项目根目录创建 hello.txt 并写入 Hello" \
  --model flash \
  --pretty

# 从本地文件读取提示词，并为此任务配置 5 分钟超时自动选择 (Recommended) 选项
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt-file ./prompt.txt \
  --auto-answer-minutes 5 \
  --pretty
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
    "activatedCommands": ["/swarm", "/goal"],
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

> **可选参数、行首指令预检与超时自动回答策略（默认关闭 = `0`）**：
> - `--title <title>`（默认 `[Agent] <prompt 前 48 字符>`）、`--model <model>`（Host 端未传时默认为 `pro`）、`--prompt-text <text>`（严格字面文本，不解析 `@` 文件前缀）。
> - **桌面专属命令前置拦截**：若行首前缀包含仅限桌面 UI 或 `agy` TUI 的命令（`/feedback`、`/btw`、`/help`、`/usage`、`/mcp`、`/skills`），Host 在入队前同步拒绝并返回 `UNSUPPORTED_SLASH_COMMAND`（退出码 `2`），零孤儿空会话。
> - `--auto-answer-minutes <min>`（或 `--input-json '{"autoAnswerMinutes": 5}'`）：`>= 0` 的有限数字（非法值返回 `INVALID_ARGS`，退出码 `2`）。优先级为：**单任务 `--auto-answer-minutes` > Host 环境变量 `CLAWBRIDGE_AGENT_AUTO_ANSWER_MINUTES` > Host `config.json` `autoAnswerRecommendedMinutes` > 默认 `0`**。
> - **安全护栏（`AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION`）**：当 `autoAnswerMinutes > 0` 且任务停在 `waiting_input` 超时后，仅当所有待答问题均含有明确的 `(Recommended)` 选项时，Host 才会自动提交推荐项并记录 `autoAnswered: true`、`autoAnsweredCount` 与 `answerHistory`（`selectionRule: "recommended_option"`、`answeredBy: "host:auto_timeout_policy"`）；若题目**没有** `(Recommended)` 选项，Host **绝不盲猜**，保持 `waiting_input` 并写入 `warning: "AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION"`。

---

#### (7) `task message` — 向已有任务原会话续发结构化斜杠命令、技能或追问

```bash
# 向已完成（自动重激活为 running）或运行中（NEXT_INVOCATION 排队注入）的任务会话追加结构化指令
node ./cli/clawbridge-agent.mjs task message \
  --id task_example01_00000001 \
  --prompt "/learn 总结 @README.md 中的构建与发布约定" \
  --pretty

# 从本地文件读取追问内容并指定本轮模型
node ./cli/clawbridge-agent.mjs task message \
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
    "activatedCommands": ["/swarm", "/goal", "/learn"],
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

> **`task message` 状态衔接与确定性错误退出码**：
> - 对已处于 `completed` / `failed` / `cancelled` 的任务，若当前单并发槽位空闲会自动重激活为 `running` 并合并多轮 `filesChanged` 快照差分与 `activatedCommands`；若其他任务正在占用单并发槽位（或本任务仍在 `queued` 尚未创建会话），返回 `PROJECT_BUSY`（退出码 **`7`**）。
> - 行首含 `/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 等不支持远程下发的命令时，立即返回 `UNSUPPORTED_SLASH_COMMAND`（退出码 **`2`**）。
> - 若目标任务正停在 `ask_question`（`waiting_input`），返回 `TASK_WAITING_INPUT`（退出码 **`8`**），明确引导调用方先使用 `clawbridge-agent task answer --id <task_id> ...` 回答挂起问题。

---

#### (8) `task status` — 轮询任务进度、`activatedCommands` / `swarmState` / `goalState` 与完整 `pendingQuestion`

```bash
node ./cli/clawbridge-agent.mjs task status --id task_example01_00000001 --pretty
```

当远端 Antigravity 调用 `ask_question` 等待回答时，`status` 返回 `"waiting_input"` 且携带完整 `pendingQuestion`（非 `waiting_input` 时 `pendingQuestion` 为 `null`）：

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
    "activatedCommands": ["/swarm", "/goal"],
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

> `status` 可能值：`queued`、`running`、**`waiting_input`**（远端触发 `ask_question` 等待回答，可通过 `task answer` 无头提交）、`waiting_approval`（远端触发系统权限/桌面确认弹窗阻塞）、`completed`、`failed`、`cancelled`。建议外网轮询间隔设为 `>= 4s` 以避免触发中继单 IP 新连接频控。

---

#### (9) `task output` — 获取任务完整回复、工具调用、变更文件清单、`activatedCommands` / `swarmState` / `goalState`、`pendingQuestion` 与 `answerHistory`

- **双接口统一暴露 `activatedCommands`、`swarmState`、`goalState` 与 `pendingQuestion`**：当任务正处于 `waiting_input` 时调用 `task output`，`isFinal` 为 `false`，且 `data.pendingQuestion` 返回与 `task status` **完全相同的完整问题结构**（非 `waiting_input` 时为 `null`）。
- **完整回答审计链**：`task output` 始终包含 `autoAnswered`、`autoAnsweredCount` 与 `answerHistory[]`（按时间记录历次人工/Agent `task answer` 或超时自动选推荐项的完整明细）。

```bash
node ./cli/clawbridge-agent.mjs task output --id task_example01_00000001 --pretty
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
    "activatedCommands": ["/swarm", "/goal"],
    "swarmState": {
      "active": true,
      "isBusy": false,
      "swarmId": "00000000-0000-4000-8000-000000000301",
      "title": "Build Profile Setup",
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

> 若任务终态为 `failed` 或 `cancelled`，CLI 会将 `ok` 置为 `false`、返回非零退出码 `8`（携带 `error` 与 `data`）。

---

#### (10) `task answer` — 无头回答 `waiting_input` 待决问题（单选 / 多选 / 自由文本 / 多题问卷）

```bash
# A. 按 1-based 选项序号回答单选题
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1 --pretty

# B. 逗号分隔回答多选题（需题目 isMultiSelect: true），可选 --question <0-based题号> 与 --question-id <并发校验ID>
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --option 1,3 --question 0 --pretty

# C. 提交「其他」自定义自由文本回答
node ./cli/clawbridge-agent.mjs task answer --id task_example01_00000001 --text "Custom profile: RelWithDebInfo + LTO" --pretty

# D. 通过 --input-json 一次回答多问题问卷（answers[]）
node ./cli/clawbridge-agent.mjs task answer \
  --input-json '{"id":"task_example01_00000001","answers":[{"questionIndex":0,"option":[1,3]},{"questionIndex":1,"text":"self-hosted-runner"}]}' \
  --pretty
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

> **`task answer` 确定性错误退出码**：
> - 退出码 **`2`**（`INVALID_ARGS` / 旧版 Host `UNKNOWN_COMMAND`）：缺少 `--id`、未传 `--option` 且未传 `--text`、单选同时传 `--option` 与 `--text`、选项序号越界（`< 1` 或 `> options.length`）、对单选题传多个选项、空 `--text` 或非法 `--question`。
> - 退出码 **`7`**（`TASK_NOT_FOUND`）：任务 ID 不存在。
> - 退出码 **`8`**（`TASK_ALREADY_FINISHED` / `TASK_NOT_WAITING_INPUT`）：任务已结束（`completed` / `failed` / `cancelled` 返回 `TASK_ALREADY_FINISHED`），或任务未处于 `waiting_input` / 问题已被外部先行回答 / `--question-id` 不一致（返回 `TASK_NOT_WAITING_INPUT`）。

---

#### (11) `task cancel` — 取消排队中、运行中或等待回答中的任务

```bash
node ./cli/clawbridge-agent.mjs task cancel --id task_example01_00000002 --pretty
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

> 若任务已处于 `completed`、`failed` 或 `cancelled`，返回 `cancelled: false` 及 `note` 说明。

---

#### (12) `tasks list` — 查询持久化历史任务列表

```bash
# 查看最近 20 条任务（默认 --limit 20，按创建时间倒序）
node ./cli/clawbridge-agent.mjs tasks list --pretty

# 按项目名（大小写不敏感）过滤并限制数量（正整数 1..500）
node ./cli/clawbridge-agent.mjs tasks list --project demo-app --limit 5 --pretty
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
        "title": "[Agent] 在项目根目录创建 hello.txt 并写入 Hello",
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

> 若 `--limit` 为 `0`、负数、小数或非数字，返回 `INVALID_ARGS`（退出码 `2`）；若对端为尚未支持该指令的旧版 Host，返回 `UNKNOWN_COMMAND`（退出码 `2`）。

---

### 3.3 退出码与错误码对照表

| 退出码 (`exitCode`) | 类别常量 | 关联 `error.code` |
| :---: | :--- | :--- |
| `0` | `OK` | 无（`ok: true`） |
| `1` | `INTERNAL_ERROR` | `INTERNAL_ERROR` |
| `2` | `INVALID_ARGS` | `INVALID_ARGS`, `UNKNOWN_COMMAND`, `PROMPT_FILE_NOT_FOUND`, `MISSING_CONFIG`, `UNSUPPORTED_SLASH_COMMAND` |
| `3` | `AUTH_ERROR` | `AUTH_FAILED`, `AUTH_TIMEOUT`, `UNAUTHENTICATED`, `AUTH_RATE_LIMITED`, `INVALID_ROLE`, `AGENT_CHANNEL_DISABLED`, `AGENT_CHANNEL_MISCONFIGURED` |
| `4` | `NETWORK_ERROR` | `RELAY_CONNECT_FAILED`, `REQUEST_TIMEOUT`, `VERSION_MISMATCH`, `INVALID_JSON`, `PROTOCOL_ERROR` |
| `5` | `HOST_OFFLINE` | `HOST_OFFLINE`, `HOST_DISCONNECTED` |
| `6` | `ANTIGRAVITY_UNAVAILABLE` | `ANTIGRAVITY_NOT_LOGGED_IN`, `ANTIGRAVITY_NOT_RUNNING`, `ANTIGRAVITY_NOT_INSTALLED`, `ANTIGRAVITY_LAUNCH_TIMEOUT`, `ANTIGRAVITY_RPC_ERROR` |
| `7` | `RESOURCE_OR_SANDBOX_ERROR` | `PROJECT_NOT_FOUND`, `PROJECT_ALREADY_EXISTS`, `PROJECT_BUSY`, `WORKSPACE_PATH_FORBIDDEN`, `TASK_NOT_FOUND` |
| `8` | `TASK_EXECUTION_ERROR` | `TASK_FAILED`, `TASK_CANCELLED`, `TASK_ALREADY_FINISHED`, `TASK_NOT_WAITING_INPUT`, `TASK_WAITING_INPUT`, `ANTIGRAVITY_TASK_ERROR`, `ANTIGRAVITY_MODAL_BLOCKED` |

---

## 4. 远程指令与符号支持矩阵、结构化透传规则与 AI Agent 轮询范式

通过 `task send` 或 `task message` 远程驱动 Antigravity 时，必须清楚区分 **本地 CLI 提示词读取规则** 与 **远端 Antigravity 结构化指令/作用域协议**：

### 4.1 提示词参数读取规则（防误读本地文件）

| 参数形式 | 行为说明 | 示例 |
| :--- | :--- | :--- |
| `--prompt "<文本>"` | **永远为字面量文本**（只要不以 `@` 开头）。即使调用端当前工作目录存在同名文件（如 `hello.txt`），也绝不会隐式读取磁盘文件 | `--prompt "hello.txt"` → 发送字面字符串 `"hello.txt"` |
| `--prompt @<file>` | 仅当字符串以 `@` 开头时，从**调用端本地磁盘**读取 `<file>` 内容；文件不存在或 `@` 后为空均返回错误（退出码 `2`） | `--prompt @./prompt.txt` |
| `--prompt-file <file>` | 显式从**调用端本地磁盘**读取 `<file>` 内容 | `--prompt-file ./prompt.txt` |
| `--prompt-text "<文本>"` | **严格保持字面量**，即使文本开头是 `@` 也不会读取本地文件 | `--prompt-text "@src/index.ts 请加类型注解"` |
| `--input-json '{...}'` | JSON 中的 `prompt` 字段**严格保持字面量**，不会触发 `@` 文件读取 | `--input-json '{"project":"demo-app","prompt":"@README.md 检查拼写"}'` |

### 4.2 严格行首前缀规则与远程指令 / 符号支持矩阵（Remote Command & Symbol Support Matrix）

> **为什么不再直接走 `CreateConversation(prompt)` 纯文本？**  
> `ConversationService/CreateConversation` 的 `prompt` 字段仅接受 `Content { text, media }`，无法挂载结构化 `ContextScopeItem`（纯文本 `/swarm /goal` 既不会创建 `.system_generated/swarm/`，也不会激活服务端 `goal_stop` 钩子）。`clawbridge-agent` 现统一采用**无 `prompt` 创建会话 + 动态查询 `GetSlashCommands` / `GetAllWorkflows` + 调用 `SendUserCascadeMessage` 注入结构化 `TextOrScopeItem[]`**，严格执行**索引 0 行首空白分隔前缀规则**（一旦进入普通正文、标题、引用或代码段，**句中 `/swarm`、`/goal` 一律保持字面文本，零误触发**）。

| 指令 / 符号类别 | 桌面端手打 | Agent CLI (`task send` & `task message`) | 手机端 (`chat.send`) | 触发位置规则 | 底层 ConnectRPC 载荷与平台级生效证据 | 不支持原因 / 替代方案与运行护栏（无空白项） |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **1. `/swarm`**（原生多智能体蜂群） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中或反引号内 `/swarm` 绝不触发；自动按首次出现顺序去重） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`, `native_swarm`）｜**证据**：`<brain>/<cid>/.system_generated/swarm/{swarm.json,members.json,board.jsonl}` 及各子成员独立 `transcript.jsonl` 产生 | 三端全量原生支持；Host 内置递归子代追踪与 Turn-1 `swarm_wait` 空闲防早退护栏（排除常驻 `monitor*`/`narrator*` 守护成员），等待 `[done]` 收敛后标记完成 |
| **2. `/goal`**（长时目标强校验续跑） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（句中 `/goal` 绝不触发） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`, `icon: "timer"`）｜**证据**：`<ADDITIONAL_METADATA>` 注入 + Go 服务端 `goal_stop` 钩子自动拦截未输出 `<!-- GOAL_COMPLETE -->` 的回合强制续跑 | 三端全量原生支持；Host 同时核验检查点 `GoalState` 与当前轮次 `/goal` 元数据及完成标记，防止短轮次提前判完 |
| **3. 其他 8 个服务端内置系统命令**（`/plan`、`/grill-me`、`/boost`、`/teamwork`、`/learn`、`/compact`、`/schedule`、`/browser`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀**（支持多命令组合或单独发送 `/compact`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SYSTEM`；其中 `/compact` 触发服务端 `CORTEX_STEP_TYPE_CHECKPOINT` 上下文压缩） | 三端全量原生支持，无需替代方案（驱动自动解析 `MODEL_PLACEHOLDER_*` 模型配置避免 `GetSlashCommands` HTTP 500） |
| **4. 服务端技能型 `/` 命令与 `$skillName` 引用**（`/automation`、`/plugin` 及全部已安装全局/工作区/插件 Skill，无论写 `/skill名` 还是 `$skill名`） | ✅ 支持（原生输 `/skill名`） | ✅ 支持（`/skill名` 与 `$skill名` 同效） | ✅ 支持（`/` 与 `$` 候选栏均支持） | **严格行首空白分隔前缀**（桌面原生仅认 `/skill名`；Host/Bridge 自动将行首 `$skill名` 映射为同款 `SLASH_COMMAND_TYPE_SKILL`） | `SlashCommandScopeItem`（`SLASH_COMMAND_TYPE_SKILL`）｜**证据**：`GetSlashCommands` 动态拉取并注入 `<SKILL>` 元数据 | 三端全量原生支持；手机端与 Agent CLI 兼容 `$skill名` 语法糖（未知 `$token` 安全保留为普通文本） |
| **5. 旧版工作流 `/workflow名`**（`.agents/workflows/*.md`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | **严格行首空白分隔前缀** | `RecipeScopeItem`（`GetAllWorkflows` → `item.recipe`）｜**证据**：注入 `[Workflow]` 元数据 | 三端全量原生支持；亦可用 `$migrate-workflows` 将旧版工作流升级为标准 `SKILL.md` |
| **6. 工作区文件 / 目录引用 `@相对路径`**（如 `@README.md`、`@docs`） | ✅ 支持 | ✅ 支持（行首 `@` 用 `--prompt-text`） | ✅ 支持（输入 `@` 弹文件候选） | **消息任意非代码块位置**，仅限工作区内真实存在的路径 | `PathScopeItem`（`item.file` / `item.directory` + `workspaceUrisToRelativePaths`）｜**证据**：`USER_INPUT` 挂载真实文件/目录作用域并在 `<ADDITIONAL_METADATA>` 生成 `[File]`/`[Directory]` | 三端全量原生支持；若路径不存在、越界工作区（`../outside`）或为邮箱/`@coordinator`，自动保留为普通字面文本 |
| **7. 桌面本地 UI 拦截型命令**（`/feedback`、`/btw`、`/help`） | 🖥️ 仅桌面手打支持 | ❌ 不支持（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持（琥珀色「仅桌面端」芯片；发送报错 `unsupported_slash_command`） | 行首前缀出现时前置拦截（句中讨论正常发送） | **无服务端载荷**｜**原因**：逆向 `ui_main.js` 证实三者均在 Electron 前端本地拦截打开弹窗或侧栏问答面板（`intent.type=4`），`LanguageServerService/GetSlashCommands` 无对应服务端定义 | **替代方案**：旁路提问可新建独立会话；查帮助运行 `clawbridge-agent --help` 或用 `$antigravity-guide`；产品反馈在桌面窗口提交 |
| **8. `agy` 终端 TUI 专属命令**（`/usage`、`/mcp`、`/skills`） | ❌ 桌面 GUI 不支持 | ❌ 不支持作为会话指令（报错 `UNSUPPORTED_SLASH_COMMAND`，退出码 `2`） | ❌ 不支持作为会话指令（显示「仅桌面端」琥珀色芯片；发送报错拦截） | 行首前缀出现时前置拦截（句中提及正常发送） | **无服务端载荷**｜**原因**：Language Server v2.38 `GetSlashCommands` 无此三项（仅 `@mcp`、`@plugins`、`@rules` 作为 `@` 提及存在） | **替代方案**：配额直接在手机端首页四池看板查看（或 `clawbridge-agent status`）；已安装 Skill 通过输入 `$` 候选栏实时查看；插件用 `/plugin` |

```bash
# 1. 在行首同时激活原生 /swarm、/goal、$skill 并挂载项目内 @path（不以 @ 开头，--prompt 安全字面透传）
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm /goal $ui-ux-pro-max 优化 @src/App.tsx 的响应式布局并补充测试"

# 2. 若整条 prompt 恰巧需要以 @ 开头引用远端文件，请用 --prompt-text（或 --input-json），避免被本地 CLI 解析为 @<local-file>
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt-text "@src/App.tsx 请分析此组件的性能瓶颈"

# 3. 向已有任务原会话续发结构化指令
node ./cli/clawbridge-agent.mjs task message \
  --id <task_id> \
  --prompt "/learn 汇总本次改造经验并检查 @README.md"
```

---

### 4.3 AI 助手（如 Claude Code / Codex / Muse / 云端 Agent）自动派发任务与 `waiting_input` 交互标准范式

外部 AI 助手在驱动本工具时，**严禁在单条命令上死等任务跑完**，应遵循「检查在线 → 创建/确认项目 → 异步 `task send` 拿 `taskId` → 每 5 秒 `task status` 轮询（遇到 `waiting_input` 读取 `pendingQuestion` 并调用 `task answer`） → `task output` 取回回复、回答审计与变更文件清单」标准闭环。

#### 范例一：Shell 脚本自动化派活、`waiting_input` 决策与回收（可直接供 AI Agent 执行）

```bash
#!/usr/bin/env bash
set -euo pipefail

CLI="node /path/to/ClawBridge/agent/cli/clawbridge-agent.mjs"

# 1. 检查电脑在线且 Antigravity 已登录（退出码非 0 直接中止）
$CLI status >/dev/null

# 2. 创建项目（若项目已存在可忽略退出码 7 或先查 projects list）
$CLI projects create --name auto-task-demo || true

# 3. 异步派发任务，提取返回的 taskId
SEND_JSON="$($CLI task send --project auto-task-demo --prompt-file ./task-spec.md)"
TASK_ID="$(node -e 'console.log(JSON.parse(process.argv[1]).data.taskId)' "$SEND_JSON")"
echo "Dispatched taskId=${TASK_ID}"

# 4. 每 5 秒轮询一次状态（避免触发中继每分钟 20 次新连接频控）
while true; do
  sleep 5
  STATUS_JSON="$($CLI task status --id "$TASK_ID")"
  STATE="$(node -e 'console.log(JSON.parse(process.argv[1]).data.status)' "$STATUS_JSON")"
  STEPS="$(node -e 'console.log(JSON.parse(process.argv[1]).data.stepCount)' "$STATUS_JSON")"
  echo "[poll] status=${STATE} stepCount=${STEPS}"

  if [[ "$STATE" == "waiting_input" ]]; then
    QID="$(node -e 'console.log(JSON.parse(process.argv[1]).data.pendingQuestion.questionId)' "$STATUS_JSON")"
    QUESTION="$(node -e 'console.log(JSON.parse(process.argv[1]).data.pendingQuestion.questions[0].question)' "$STATUS_JSON")"
    REC_OPT="$(node -e 'console.log(JSON.parse(process.argv[1]).data.pendingQuestion.questions[0]?.recommendedOption ?? "")' "$STATUS_JSON")"
    echo "[waiting_input] ${QID}: ${QUESTION}"

    if [[ -n "$REC_OPT" ]]; then
      $CLI task answer --id "$TASK_ID" --question-id "$QID" --option "$REC_OPT" >/dev/null
    else
      $CLI task answer --id "$TASK_ID" --question-id "$QID" --text "Use standard production defaults" >/dev/null
    fi
    continue
  fi

  if [[ "$STATE" == "completed" || "$STATE" == "failed" || "$STATE" == "cancelled" ]]; then
    break
  fi
  if [[ "$STATE" == "waiting_approval" ]]; then
    echo "Warning: Remote Antigravity is waiting for manual approval modal on desktop!" >&2
  fi
done

# 5. 取回最终回复、answerHistory 审计记录与 SHA-256 变更文件列表
$CLI task output --id "$TASK_ID" --pretty
```

#### 范例二：Python 调用封装（供 Python Agent / MCP Server 集成）

```python
import json, subprocess, time

CLI_CMD = ["node", "/path/to/ClawBridge/agent/cli/clawbridge-agent.mjs"]

def call_agent_cli(*args: str) -> dict:
    proc = subprocess.run([*CLI_CMD, *args], capture_output=True, text=True)
    payload = json.loads(proc.stdout)
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"CLI error (exit={proc.returncode}): {payload.get('error')}")
    return payload["data"]

def decide_answers(pending_question: dict) -> list[dict]:
    answers = []
    for q in pending_question["questions"]:
        q_idx = q["questionIndex"]
        if q.get("recommendedOption"):
            answers.append({"questionIndex": q_idx, "option": q["recommendedOption"]})
        elif q["options"]:
            answers.append({"questionIndex": q_idx, "option": q["options"][0]["index"]})
        else:
            answers.append({"questionIndex": q_idx, "text": "Proceed with default configuration"})
    return answers

# 1. 检查状态 -> 2. 派发任务 -> 3. 轮询（遇到 waiting_input 自动回答） -> 4. 读取产出
call_agent_cli("status")
sent = call_agent_cli("task", "send", "--project", "demo-app", "--prompt", "配置构建方案并运行单元测试")
task_id = sent["taskId"]

while True:
    time.sleep(5)
    st = call_agent_cli("task", "status", "--id", task_id)
    if st["status"] == "waiting_input" and st.get("pendingQuestion"):
        pq = st["pendingQuestion"]
        call_agent_cli(
            "task",
            "answer",
            "--input-json",
            json.dumps({"id": task_id, "questionId": pq["questionId"], "answers": decide_answers(pq)}),
        )
        continue
    if st["status"] in ("completed", "failed", "cancelled"):
        break

result = call_agent_cli("task", "output", "--id", task_id)
print("Antigravity 回复:", result["replyText"])
print("问答审计记录:", result["answerHistory"])
print("新增/修改文件:", result["filesChanged"])
```

---

## 5. 技术架构说明：`ask_question` 无头检测与交互原理

1. **为什么顶层运行状态无法识别 `ask_question` 等待？**
   当 Antigravity 模型调用 `ask_question` 暂停时，`CascadeRunStatus`（`"CASCADE_RUN_STATUS_RUNNING"`）、`ConversationService/GetConversation` 的 `state.runState`（`"RUN_STATE_RUNNING"`）以及 SQLite `conversation_summaries.db` 的 `not_fully_idle`（`1`）**全部维持在运行态**（Protobuf 顶层枚举中无 `WAITING` 状态）。真正的挂起状态位于步骤级 `CortexStepStatus`（`"CORTEX_STEP_STATUS_WAITING"`）。
2. **`GetAllCascadeTrajectories`（`waitingSteps`）实时探测与 `stepIndex` 定位**：
   `host/antigravity-driver.mjs` 通过本地 ConnectRPC `POST /exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories`（附带 `GetCascadeTrajectory` 回退及双 CSRF 头）检查 `trajectorySummaries[conversationId].waitingSteps[]`。挂起期间 `transcript.jsonl` 仅记录了发出调用的 `PLANNER_RESPONSE` 步骤（`N`），而交互回填必须使用实际处于 `CORTEX_STEP_STATUS_WAITING` 的工具执行步（`N + k`）的 `trajectoryId` 与 `stepIndex`。
3. **为什么 `SendUserCascadeMessage` 不能解除 `ask_question`，必须使用 `HandleCascadeUserInteraction`？**
   处于 `CORTEX_STEP_STATUS_WAITING` 时，模型轮次在工具调用中途挂起，等待绑定到 `(trajectoryId, stepIndex)` 的 `CascadeUserInteraction`（`interaction.askQuestion: { responses, cancelled: false }`）。发送普通聊天消息 `SendUserCascadeMessage` 只会排队新用户消息而无法完成挂起的工具步；调用 `LanguageServerService/HandleCascadeUserInteraction`（预设选项填 `selectedOptionIds: ["1"]` 或 `["1","3"]`，自定义文本填 `writeInResponse: "..."`）可在数毫秒内将该工具步推进至 `DONE` 并无感恢复执行。详见 [`./docs/AGENT_EDITION_GUIDE.md`](./docs/AGENT_EDITION_GUIDE.md)。

---

## 6. 安全说明

1. **双令牌与端到端应用密钥模型**：
   - **独立角色令牌**：Host 持有 `cbhost1_<payload>`（包含 `hostDeviceId`、`hostDeviceToken` 与 `callerSecretSha256`），Caller 持有 `cbag1_<payload>`（包含 `callerDeviceId`、`callerDeviceToken` 与 `appSecret`）。
   - **双层校验**：中继层分别对双方 `deviceToken` 进行 SHA-256 鉴权并按 `pairId` 单播隔离；Host 端对每条 `agent.request` 额外使用 `crypto.timingSafeEqual` 对 `SHA-256(appSecret)` 与 `callerSecretSha256` 进行常量时间比对。
   - **角色混用拦截**：将 `cbhost1_*` 当作 Caller 令牌或伪造载荷时，`token-codec.mjs` 与 Host 会立即拒绝并返回 `AUTH_FAILED`（退出码 `3`）。
2. **工作区根目录强沙箱（Workspace Jail）**：
   - `projects create` 与 `projects delete` 严格限制在 `workspaceRootDir`（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）的直属或子级目录内。
   - 严禁设置磁盘根目录为 `workspaceRootDir`，严禁包含 `..`、UNC 路径（`\\...`）、Windows 保留设备名或通过符号链接/目录联接（symlink/junction）逃逸至工作区外；任何针对工作区外现有项目的删除请求均会被硬拦截并返回 `WORKSPACE_PATH_FORBIDDEN`（退出码 `7`）。
   - `projects purge` 同样经过 `fs.realpathSync` 校验，仅允许删除 `<dataDir>\recycle-bin\` 内的非符号链接直属子目录。
3. **回收站软删、自动回答安全护栏与结构化审计日志**：
   - `projects delete` 默认采用软删除，将项目移动至 `%APPDATA%\clawbridge-agent\recycle-bin\<timestamp>_<slug>_<hex>` 并保存 `manifest.json`（记录原路径、操作者与时间），支持后续排查或通过 `projects purge` 彻底清理。
   - 超时自动回答默认严格关闭（`0`）；显式开启后也绝不对无 `(Recommended)` 标记的问题盲猜选项（触发 `AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION` 护栏），且所有回答均持久写入 `tasks.json` 的 `answerHistory[]`。
   - 所有命令、删除（含被拦截的越界删除与回收站彻底清理）以及守护进程生命周期事件均落盘写入 `%APPDATA%\clawbridge-agent\logs\`（`commands.jsonl` / `deletions.jsonl` / `service.log`），并对令牌与密钥自动脱敏为 `[REDACTED]`。
4. **`--insecure` / `--trust-self-signed` 风险提示**：
   - 启用 `--insecure`、`--trust-self-signed` 或 `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` 会将 WebSocket TLS 的 `rejectUnauthorized` 设为 `false`，即**关闭对服务端 TLS 证书的信任校验**。
   - 这会使传输通道暴露在中间人攻击（MITM）之下，导致令牌与指令内容有泄露或被篡改风险。**该选项仅限本地回环或自签名测试/公网 IP 中继环境使用，切勿在公网正规域名生产中继环境启用。**

---

## 7. 开发与自测

### 7.1 轻量本地 Mock 自测（推荐，零依赖跨平台）

```bash
npm install
npm run selftest:mock
```

- **用途与特点**：内置进程内 Mock Protocol v1 中继（`ws://127.0.0.1:<ephemeral>`）、临时隔离目录与自动生成的测试占位凭证，**完全不读取本机真实配置或环境变量**，无需 Windows 计划任务、Antigravity IDE 或外网连接即可在任意平台运行。
- **覆盖范围**：
  1. 双令牌编解码与 SHA-256 常量时间校验、角色混用拦截；
  2. CLI `--help` 与 57 项参数校验（含缺失 `CLAWBRIDGE_AGENT_RELAY_URL` / `CLAWBRIDGE_AGENT_TOKEN` 触发 `MISSING_CONFIG` 退出码 `2`、`INVALID_ARGS`、`PROMPT_FILE_NOT_FOUND`、`UNSUPPORTED_SLASH_COMMAND`、`task message`、`task answer` 与 `--auto-answer-minutes` 边界校验）；
  3. `--prompt` 字面量边界回归测试（同名文件不误读、`@file` / `--prompt-file` / `--prompt-text` 行为）；
  4. 真实 `host/index.mjs` 子进程集成测试（`status.hostVersion`、`autoAnswerRecommendedMinutes`、`queue.waitingInputCount`、`AUTH_FAILED`、`tasks list`、`projects purge`、`TASK_NOT_FOUND`、`TASK_ALREADY_FINISHED`、`UNKNOWN_COMMAND` 及停止后 `HOST_OFFLINE`）；
  5. 真实 `ProjectManager` + `TaskManager` + `AuditLogger` 验证工作区沙箱越界拦截、`recycle-bin` 与 `deletions.jsonl` 审计；
  6. 旧版 Host 兼容与畸形响应 `PROTOCOL_ERROR` 防护；
  7. **`ask_question`（`waiting_input`）全链路回归套件（Suite `g`）**：`task status` 与 `task output` 双接口 `pendingQuestion` Schema、`PROJECT_BUSY`（`7`）删除保护、`task answer`（`--option` / `--option 1,3` / `--text` / `--input-json` `answers[]`）驱动 `HandleCascadeUserInteraction` 恢复完成、`TASK_NOT_FOUND`（`7`）/ `TASK_ALREADY_FINISHED`（`8`）/ `TASK_NOT_WAITING_INPUT`（`8`）确定性错误码、以及超时自动选 `(Recommended)` 与 `AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION` 安全护栏；
  8. **结构化斜杠命令、`/swarm` + `/goal` 护栏与 `task message` 全链路套件（Suite `h`）**：行首 `/swarm /goal` 去重与双步 `SendUserCascadeMessage` 校验、句中 `/swarm` 零误触发、`/usage` 等桌面专属命令 `UNSUPPORTED_SLASH_COMMAND`（退出码 `2`）拦截、`$skill` / `/workflow` / `@path` 作用域映射、`/swarm` Turn-1 休眠与 `monitor` 守护进程过滤、`/goal` `goal_stop` 续跑护栏、以及 `task message` 终态重激活、运行期注入、`PROJECT_BUSY`（`7`）与 `TASK_WAITING_INPUT`（`8`）校验。
- **预期输出**：全部用例通过，末尾打印 `MOCK_SELFTEST_PASSED`，退出码为 `0`。

### 7.2 完整端到端自测（`npm run selftest` 与 `--external`）

1. **本地 6 阶段全量验收（`npm run selftest` / `node ./scripts/selftest-e2e.mjs`）**：
   - **前置条件**：需要真实 Windows 主机 + 已登录的 Antigravity IDE + 完整 ClawBridge 仓库中的同级 `../relay` 与 `../bridge` 目录（或通过 `CLAWBRIDGE_RELAY_DIR`、`CLAWBRIDGE_BRIDGE_DIR` 环境变量指定）。
   - **独立仓库说明**：在单独克隆的 `clawbridge-agent` 仓库中直接运行 `npm run selftest`，脚本会检测到缺少 `../relay` 或 `../bridge`，打印明确提示并直接以退出码 `2` 退出，请改用 `npm run selftest:mock` 或 `--external` 模式。
2. **外部调用端在线 E2E 验收（`--external`）**：
   - 适用于已部署好中继并运行着 Windows Host 的场景，从任意外部节点验证 `status` → `projects create` → `task send` → `task status` → `task output` → `projects delete` 全链路：

```bash
CLAWBRIDGE_AGENT_RELAY_URL="wss://relay.example.com" \
CLAWBRIDGE_AGENT_TOKEN="cbag1_<example-caller-token>" \
node ./scripts/selftest-e2e.mjs --external
```

---

## 8. 目录结构（位于主仓库 `agent/` 目录）

```text
agent/
├── cli/
│   └── clawbridge-agent.mjs          # 外部 AI Agent 调用端 CLI（纯 JSON I/O + 确定性退出码）
├── docs/
│   └── AGENT_EDITION_GUIDE.md        # 详细架构原理、ask_question 协议细节、接口规范与运维指南
├── host/
│   ├── index.mjs                     # Windows 出站 WSS 守护进程（心跳保活、重连与指令分发）
│   ├── antigravity-driver.mjs        # 本地 ConnectRPC 驱动（双步结构化 /swarm & /goal 作用域、ask_question 探测与交互回填）
│   ├── audit-logger.mjs              # 结构化审计日志（commands.jsonl / deletions.jsonl / service.log）
│   ├── config.mjs                    # Host 配置加载与环境变量解析（含 autoAnswerRecommendedMinutes）
│   ├── project-manager.mjs           # 工作区沙箱项目管理与回收站软删/清理
│   ├── task-manager.mjs              # 持久化单并发 FIFO 队列、task.message 续发、waiting_input / task.answer 与超时自动回答
│   └── workspace-jail.mjs            # 工作区根目录严格路径 confinement 校验
├── scripts/
│   ├── install-agent-service.ps1     # Windows 计划任务一键安装与自动配对脚本
│   ├── uninstall-agent-service.ps1   # Windows 计划任务卸载脚本
│   ├── provision-pair.mjs            # Protocol v1 独立配对与双端令牌签发工具
│   ├── run-hidden.vbs                # Windows 无黑窗后台启动包装器
│   ├── selftest-mock.mjs             # 离线轻量 Mock 自测套件（`npm run selftest:mock`）
│   └── selftest-e2e.mjs              # 6 阶段全量验收与 `--external` 在线 E2E 脚本
├── shared/
│   ├── dns-resolver.mjs              # OS 优先 + DoH 兜底的 DNS 解析器
│   ├── errors.mjs                    # 统一 AgentError 与退出码映射表（0..8）
│   └── token-codec.mjs               # cbag1_* / cbhost1_* 双令牌编解码与 SHA-256 校验
├── .env.example                      # 环境变量配置模板（占位符）
├── .gitignore                        # 忽略 node_modules、真实凭证、日志与运行时状态
├── config.example.json               # Host 端 config.json 配置模板（占位符）
├── LICENSE                           # MIT License
├── package.json                      # 包元信息、CLI bin 与自测脚本入口
├── package-lock.json                 # 依赖锁文件
└── README.md                         # 项目主文档
```

---

## 9. 常见问题与排查

| 现象 / 退出码 | 常见原因 | 排查与解决方法 |
| :--- | :--- | :--- |
| **`MISSING_CONFIG`（退出码 `2`）** | 未配置 `CLAWBRIDGE_AGENT_RELAY_URL` 或 `CLAWBRIDGE_AGENT_TOKEN`，且 `~/.clawbridge-agent/caller.json` 不存在 | 检查环境变量是否 `export`，或把 Windows 上生成的 `%APPDATA%\clawbridge-agent\caller-credentials.json` 复制到调用端 `~/.clawbridge-agent/caller.json`。 |
| **`UNSUPPORTED_SLASH_COMMAND`（退出码 `2`）** | `task send` 或 `task message` 的行首前缀包含了桌面 UI 本地拦截命令（`/feedback`、`/btw`、`/help`）或 `agy` TUI 专属命令（`/usage`、`/mcp`、`/skills`） | 这些命令无服务端 ConnectRPC 定义；查状态请用 `clawbridge-agent status`，插件管理请改用 `/plugin`（或 `$plugin`）。 |
| **`AUTH_FAILED`（退出码 `3`）** | ① 误把 `cbhost1_...`（Host 令牌）填给了 Caller；<br>② Host 执行过 `-RotateTokens` 导致旧 `cbag1_...` 令牌失效；<br>③ 中继重启时丢失了未持久化的临时状态 | 重新从 Windows Host 的 `%APPDATA%\clawbridge-agent\caller-credentials.json` 复制最新 `callerToken`（以 `cbag1_` 开头）；若仍报错，在 Windows 执行 `install-agent-service.ps1 -RelayUrl ... -RotateTokens` 重新配对。 |
| **`RELAY_CONNECT_FAILED` / `self-signed certificate`（退出码 `4`）** | ① VPS 防火墙未放行中继端口；<br>② 中继使用 `deploy.sh` 免域名自签 IP 证书，但调用端未开启自签信任 | ① 在调用端执行 `curl -vk https://<中继地址>/healthz` 验证连通性；<br>② 若中继是公网 IP 自签证书，Host 安装时加 `-TrustSelfSigned`，Caller 设置 `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1`（或 `caller.json` 设 `"trustSelfSigned": true`）。 |
| **轮询时偶发 `429 Too Many Requests`（退出码 `4`）** | 轮询间隔过短（如 `< 2s`），触发了中继单 IP 每分钟 20 次连接上限 | 将 `task status` 轮询间隔调至 **`>= 4 秒`**，或在 VPS `/etc/clawbridge-relay/relay.env` 中增大 `RELAY_MAX_CONN_PER_MIN_PER_IP=120`。 |
| **`HOST_OFFLINE`（退出码 `5`）** | Windows 电脑关机/休眠，或本机 `ClawBridgeAgentHost` 计划任务未运行 | 在 Windows PowerShell 运行 `Get-ScheduledTask -TaskName "ClawBridgeAgentHost"` 检查状态，并查看 `%APPDATA%\clawbridge-agent\logs\service.log` 最后几行连接日志。 |
| **`ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`）** | 电脑上的 Antigravity IDE 未登录账号或 Google OAuth 登录态已过期 | 在电脑桌面打开 Antigravity IDE 完成一次账号登录，无需重启 `ClawBridgeAgentHost` 即可立即恢复。 |
| **`WORKSPACE_PATH_FORBIDDEN` / `PROJECT_BUSY` / `TASK_NOT_FOUND`（退出码 `7`）** | ① 路径越出 `workspaceRootDir`；<br>② 传入的任务 `--id` 不存在（`TASK_NOT_FOUND`）；<br>③ 删除尚有活跃任务（含 `waiting_input`）的项目，或在另一任务占用单并发槽位 / 本任务仍在 `queued` 时调用 `task message`（`PROJECT_BUSY`） | ① 检查 `status` 返回的 `workspaceRootDir`；<br>② 运行 `tasks list` 核对真实 `taskId`；<br>③ 遇到 `PROJECT_BUSY` 时先等待/回答或 `task cancel --id <activeTaskId>` 释放活跃槽位后再操作。 |
| **`waiting_input`（退出码 `0`）** | 远端 Antigravity 调用了 `ask_question` 工具等待结构化选项或自由文本澄清 | 读取 `task status` 或 `task output` 中的 `pendingQuestion`，执行 `task answer --id <taskId> --option <1..N>` 或 `--text "<自由文本>"` 即可无头继续运行。 |
| **`TASK_ALREADY_FINISHED` / `TASK_NOT_WAITING_INPUT` / `TASK_WAITING_INPUT`（退出码 `8`）** | 调用 `task answer` 时任务已完成或未停在 `waiting_input`；或对正处于 `waiting_input` 的任务误调了 `task message` | 先调用 `task status --id <taskId>` 核对当前状态：若处于 `waiting_input` 请先用 `task answer` 作答，若处于 `running` / `completed` 再用 `task message` 续发指令。 |
| **`ANTIGRAVITY_MODAL_BLOCKED` / `waiting_approval`（退出码 `8`）** | 任务在桌面端触发了需要人工点击确认的系统/权限弹窗 | 在桌面查看 Antigravity 窗口处理弹窗，或调用 `task cancel --id <taskId>` 取消该任务并在提示词中约束在工作区内操作。 |

---

## 10. 许可证

本项目基于 [MIT License](./LICENSE) 开源发布。
