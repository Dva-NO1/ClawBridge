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
- `host/`：Windows 本机常驻守护进程（`index.mjs`）、ConnectRPC 与 SQLite/Transcript 驱动（`antigravity-driver.mjs`）、工作区沙箱（`workspace-jail.mjs`）、任务与项目管理器（`task-manager.mjs`、`project-manager.mjs`）、配置加载器（`config.mjs`）及审计日志（`audit-logger.mjs`）。
- `cli/`：外部 AI Agent 调用端 CLI（`clawbridge-agent.mjs`）。
- `shared/`：Protocol v1 双令牌编解码（`token-codec.mjs`）、错误码与确定性退出码映射（`errors.mjs`）、OS 优先 + DoH 兜底 DNS 解析器（`dns-resolver.mjs`）。
- `scripts/`：Windows 计划任务安装/卸载（`install-agent-service.ps1`、`uninstall-agent-service.ps1`）、静默启动包装（`run-hidden.vbs`）、独立配对签发（`provision-pair.mjs`）、轻量 Mock 自测（`selftest-mock.mjs`）与端到端验收脚本（`selftest-e2e.mjs`）。
- `docs/`：本架构与 CLI 参考文档（`AGENT_EDITION_GUIDE.md`）。
- 根目录模板与元信息：`.env.example`、`config.example.json`、`.gitignore`、`LICENSE`、`package.json`、`package-lock.json`、`README.md`。

---

## 2. 驱动本机 Antigravity 的技术途径与已知限制

### 2.1 选定途径：官方本地 Connect HTTP+JSON 接口 + Transcript/快照差分

直接调用 Antigravity（`language_server.exe`）本地官方 **Connect Protocol v1 (`http://127.0.0.1:<httpPort>`)**：

1. **动态 Hub 发现与自动拉起**：读取 `%USERPROFILE%\.gemini\antigravity\daemon\hub_*.json`，校验 PID 存活与本地 `product.v1.ConversationService/ListConversations` 探针；若 Antigravity 未运行，自动拉起 `Antigravity.exe` 并轮询等待 Hub 就绪。
2. **真实登录态校验**：优先调用 `exa.language_server_pb.LanguageServerService/GetUserStatus`，并在需要时回退调用 `GetAuthStatus`；未登录或凭证失效时如实返回 `ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`），绝不假装成功。
3. **项目与任务全生命周期**：
   - 项目注册与信任：`LanguageServerService/CreateProject` + `SetWorkspaceTrust`（如 Hub 未运行则回退写入 `%USERPROFILE%\.gemini\config\projects\<id>.json`）。
   - 异步投递：`product.v1.ConversationService/CreateConversation`（原子绑定项目 `projectId`、模型、标题与初始提示词）。
   - 状态轮询与产出提取：`ConversationService/GetConversation` + `conversation_summaries.db`（含通过 `parent_conversation_id` 监控 `/swarm` 派生的 `runningSubagents`）+ `transcript.jsonl` / `transcript_full.jsonl` + **任务前后工作区文件 SHA-256 快照差分**。
   - 取消任务：`LanguageServerService/CancelCascadeInvocation` + `ForceStopCascadeTree`。

### 2.2 已知限制与安全边界

1. **登录态彻底过期需桌面重登**：浏览器 OAuth 无法在无头后台代登，调用端会收到 `ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`）。
2. **单并发 FIFO 队列**：同一时刻仅允许 1 个任务在 Antigravity 内执行，其余请求自动进入落盘 FIFO 队列（返回 `queued` 与 `queuePosition`）。
3. **交互弹窗与人工确认不做违规绕过**：触发人工确认阻塞时，`task status` 如实回报 `waiting_approval` 并附带 `ANTIGRAVITY_MODAL_BLOCKED` 警告。
4. **工作区根目录强沙箱（Workspace Jail）**：
   - `projects create` / `projects delete` 严格限制在 `workspaceRootDir`（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）的直属或子级目录内；
   - 禁止将 `workspaceRootDir` 设为磁盘根目录，禁止路径包含 `..`、UNC 路径（`\\...`）、Windows 保留设备名（如 `CON`/`NUL`/`COM1`）以及通过符号链接/目录联接（symlink/junction）逃逸至工作区外；
   - `projects purge` 通过 `fs.realpathSync` 严格限制在 `<dataDir>\recycle-bin\` 非符号链接直属子目录内。

---

## 3. 本机常驻服务安装、轮换令牌与卸载（Windows 主机）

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

如需主动轮换作废旧令牌，附加 `-RotateTokens` 重新执行上述脚本即可；如使用本地自签名测试中继，可附加 `-TrustSelfSigned`（切勿用于公网生产中继）。

若需手动运行或通过环境变量覆盖 Host 配置（参考 [`../.env.example`](../.env.example)）：
- `CLAWBRIDGE_AGENT_RELAY_URL`：中继 WSS 地址（`config.json` 与环境变量均未提供时，`host/index.mjs` 会记录错误并以退出码 `2` 退出）
- `CLAWBRIDGE_AGENT_HOST_TOKEN`：Host 令牌（`cbhost1_...`）
- `CLAWBRIDGE_AGENT_DATA_DIR`：数据与日志目录（默认 `%APPDATA%\clawbridge-agent`）
- `CLAWBRIDGE_AGENT_WORKSPACE_ROOT`：受管工作区根目录（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）
- `CLAWBRIDGE_ANTIGRAVITY_EXE`：自定义 `Antigravity.exe` 路径（默认自动探测 `%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe`）
- `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1`：允许自签名 TLS 证书（仅限本地测试）

### 3.2 本机持久化与审计日志路径

- 任务状态与产出持久化：`%APPDATA%\clawbridge-agent\tasks.json`
- 默认待删项目回收站：`%APPDATA%\clawbridge-agent\recycle-bin\`（含 `manifest.json` 原路径与操作人信息，可通过 `projects purge` 查看或永久清理）
- 全部指令流水日志：`%APPDATA%\clawbridge-agent\logs\commands.jsonl`（自动脱敏 token 与密钥）
- 项目删除与回收站永久清理审计日志：`%APPDATA%\clawbridge-agent\logs\deletions.jsonl`
- 常驻服务运行日志：`%APPDATA%\clawbridge-agent\logs\service.log`

### 3.3 卸载本机服务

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
- `--insecure` / `--trust-self-signed`：关闭 TLS 证书校验（**仅限本地自签名测试中继**，存在中间人攻击风险，严禁在公网生产环境使用）
- `--input-json <json-or->`：以 JSON 对象传参（传 `-` 从 stdin 读取）
- `--pretty`：格式化缩进输出 JSON
- `--help` / `-h`：输出 JSON 格式帮助与退出码说明

### 4.2 退出码（Exit Codes）与错误码对照表

| 退出码 (`exitCode`) | 含义 | 关联 `error.code` |
|---:|---|---|
| `0` | 成功 | 无（`ok: true`） |
| `1` | 未预期内部错误 | `INTERNAL_ERROR` |
| `2` | 入参或本地配置缺失 | `INVALID_ARGS`, `UNKNOWN_COMMAND`, `PROMPT_FILE_NOT_FOUND`, `MISSING_CONFIG` |
| `3` | 令牌无效或角色混用 | `AUTH_FAILED`, `AUTH_TIMEOUT`, `UNAUTHENTICATED`, `AUTH_RATE_LIMITED`, `INVALID_ROLE`, `AGENT_CHANNEL_DISABLED`, `AGENT_CHANNEL_MISCONFIGURED` |
| `4` | 中继网络异常或请求超时 | `RELAY_CONNECT_FAILED`, `REQUEST_TIMEOUT`, `VERSION_MISMATCH`, `INVALID_JSON`, `PROTOCOL_ERROR` |
| `5` | 本机 Agent 服务离线 | `HOST_OFFLINE`, `HOST_DISCONNECTED` |
| `6` | 本机 Antigravity 未登录或不可用 | `ANTIGRAVITY_NOT_LOGGED_IN`, `ANTIGRAVITY_NOT_RUNNING`, `ANTIGRAVITY_NOT_INSTALLED`, `ANTIGRAVITY_LAUNCH_TIMEOUT`, `ANTIGRAVITY_RPC_ERROR` |
| `7` | 项目/任务不存在或路径越界 | `PROJECT_NOT_FOUND`, `PROJECT_ALREADY_EXISTS`, `PROJECT_BUSY`, `WORKSPACE_PATH_FORBIDDEN`, `TASK_NOT_FOUND` |
| `8` | 任务执行失败或已取消 | `TASK_FAILED`, `TASK_CANCELLED`, `ANTIGRAVITY_TASK_ERROR`, `ANTIGRAVITY_MODAL_BLOCKED` |

### 4.3 命令速查与 JSON 入出参示例

#### (1) `status` —— 查询本机在线状态、版本与反重力运行/登录状态
- `data.hostVersion` 来自本机 `package.json` 的 `version` 字段（当本机 Antigravity 运行但未登录返回 `ANTIGRAVITY_NOT_LOGGED_IN` 时，`error.details.hostVersion` 同样会携带该版本）；若连接到尚未升级的旧版 Host，响应中可能不含该字段，CLI 会如实透传而不报错。
```bash
node cli/clawbridge-agent.mjs status --pretty
```
```json
{
  "ok": true,
  "command": "status",
  "reqId": "00000000-0000-4000-8000-000000000101",
  "ts": "2026-12-06T12:00:00.000Z",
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
  "ts": "2026-12-06T12:01:00.000Z",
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
        "lastUpdatedAt": "2026-12-06T12:00:30.000Z"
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
  "ts": "2026-12-06T12:02:00.000Z",
  "data": {
    "name": "demo-app",
    "path": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "projectId": "00000000-0000-4000-8000-000000000201",
    "withinWorkspaceRoot": true,
    "createdAt": "2026-12-06T12:02:00.000Z"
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
  "ts": "2026-12-06T12:03:00.000Z",
  "data": {
    "name": "demo-app",
    "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "deleted": true,
    "permanent": false,
    "mode": "recycle_bin",
    "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-06T12-03-00-000Z_demo-app_a1b2c3",
    "deletedAt": "2026-12-06T12:03:00.000Z"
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
  "ts": "2026-12-06T12:04:00.000Z",
  "data": {
    "action": "list",
    "recycleBinDir": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin",
    "total": 1,
    "entries": [
      {
        "entryId": "2026-12-06T12-03-00-000Z_demo-app_a1b2c3",
        "projectName": "demo-app",
        "projectId": "00000000-0000-4000-8000-000000000201",
        "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "deletedAt": "2026-12-06T12:03:00.000Z",
        "deletedBy": "agent-cli-01",
        "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-06T12-03-00-000Z_demo-app_a1b2c3"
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
  "ts": "2026-12-06T12:05:00.000Z",
  "data": {
    "action": "purge_name",
    "name": "demo-app",
    "purgedCount": 1,
    "purged": [
      {
        "entryId": "2026-12-06T12-03-00-000Z_demo-app_a1b2c3",
        "projectName": "demo-app",
        "projectId": "00000000-0000-4000-8000-000000000201",
        "originalPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
        "recyclePath": "C:\\Users\\<your-user>\\AppData\\Roaming\\clawbridge-agent\\recycle-bin\\2026-12-06T12-03-00-000Z_demo-app_a1b2c3",
        "deletedAt": "2026-12-06T12:03:00.000Z",
        "purgedAt": "2026-12-06T12:05:00.000Z"
      }
    ]
  },
  "exitCode": 0
}
```

#### (6) `task send --project <名> --prompt <文本或@文件> [--prompt-file <文件>] [--prompt-text <文本>] [--title <标题>] [--model <模型>]` —— 下发异步任务

**提示词读取语义与 `/swarm` 透传边界**：
- `--prompt <text>` **当不以 `@` 开头时永远按字面文本发送**：即使当前工作目录恰好存在与 `<text>` 同名的文件，也绝不会隐式读取磁盘文件。
- **从调用端本地文件读取提示词**必须显式使用以下二选一：
  - `--prompt @<file>`（以 `@` 开头声明本地文件路径，例如 `--prompt @./prompt.txt`）；
  - `--prompt-file <file>`（显式文件参数）。
  若指定文件不存在或 `@` 后为空，均返回错误（`PROMPT_FILE_NOT_FOUND` / `INVALID_ARGS`，退出码 `2`）。
- `--prompt-text <text>` 与 `--input-json '{"prompt": "..."}'` **始终严格保持字面文本**（即使文本开头本身就是 `@` 也不会尝试读取本地文件）。
- **透传 `/swarm`、`$skill`、`@path`**：`prompt` 文本会直接通过 `CreateConversation` 传递给远端 Antigravity。若需在提示词中触发远端蜂群协作或技能（例如 `/swarm 使用 $ui-ux-pro-max 优化 @src/App.tsx`），直接使用 `--prompt "/swarm ..."` 或 `--prompt-file` 即可；若整条提示词以 `@` 开头引用远端文件（如 `@src/App.tsx ...`），请改用 `--prompt-text` 或 `--input-json` 避免被本地 CLI 识别为 `@<local-file>`。

```bash
# 字面文本提示词（即使当前目录存在同名文件也按字面发送）
node cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "在项目根目录新建 hello.txt 并写入 Hello" \
  --pretty

# 透传 /swarm、$skill 与远端 @path 上下文
node cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm 使用 $ui-ux-pro-max 优化 @src/App.tsx 并补充测试" \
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
  "ts": "2026-12-06T12:06:00.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "status": "queued",
    "queuePosition": 1,
    "activeTaskId": null,
    "createdAt": "2026-12-06T12:06:00.000Z"
  },
  "exitCode": 0
}
```

#### (7) `task status --id <task_id>` —— 查任务进度与状态
> 建议云端轮询间隔设为 `>= 4s`（适配中继单 IP 每分钟 20 次新连接频控保护）。
```bash
node cli/clawbridge-agent.mjs task status --id task_example01_00000001 --pretty
```
```json
{
  "ok": true,
  "command": "task.status",
  "reqId": "00000000-0000-4000-8000-000000000108",
  "ts": "2026-12-06T12:06:20.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "status": "completed",
    "queuePosition": null,
    "stepCount": 4,
    "replyPreview": "已完成 hello.txt 创建",
    "createdAt": "2026-12-06T12:06:00.000Z",
    "startedAt": "2026-12-06T12:06:01.000Z",
    "finishedAt": "2026-12-06T12:06:18.000Z",
    "updatedAt": "2026-12-06T12:06:18.000Z",
    "warning": null,
    "error": null
  },
  "exitCode": 0
}
```

#### (8) `task output --id <task_id>` —— 取回完整回复与变更文件清单
```bash
node cli/clawbridge-agent.mjs task output --id task_example01_00000001 --pretty
```
```json
{
  "ok": true,
  "command": "task.output",
  "reqId": "00000000-0000-4000-8000-000000000109",
  "ts": "2026-12-06T12:06:25.000Z",
  "data": {
    "taskId": "task_example01_00000001",
    "project": "demo-app",
    "projectPath": "C:\\Users\\<your-user>\\Desktop\\AntigravityProjects\\demo-app",
    "conversationId": "00000000-0000-4000-8000-000000000301",
    "status": "completed",
    "isFinal": true,
    "replyText": "已完成 hello.txt 创建",
    "messages": [
      {
        "stepIndex": 2,
        "role": "assistant",
        "text": "已完成 hello.txt 创建",
        "createdAt": "2026-12-06T12:06:17.000Z"
      }
    ],
    "toolActions": [
      {
        "stepIndex": 1,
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
    "harvestedAt": "2026-12-06T12:06:18.000Z",
    "error": null
  },
  "exitCode": 0
}
```

#### (9) `task cancel --id <task_id>` —— 取消排队或运行中任务
```bash
node cli/clawbridge-agent.mjs task cancel --id task_example01_00000002 --pretty
```
```json
{
  "ok": true,
  "command": "task.cancel",
  "reqId": "00000000-0000-4000-8000-000000000111",
  "ts": "2026-12-06T12:07:00.000Z",
  "data": {
    "taskId": "task_example01_00000002",
    "previousStatus": "queued",
    "status": "cancelled",
    "cancelled": true,
    "cancelledAt": "2026-12-06T12:07:00.000Z",
    "cancelRpcResult": null
  },
  "exitCode": 0
}
```

#### (10) `tasks list [--project <名>] [--limit <n>]` —— 查询本机持久化历史任务列表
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
  "ts": "2026-12-06T12:08:00.000Z",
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
        "createdAt": "2026-12-06T12:06:00.000Z",
        "startedAt": "2026-12-06T12:06:01.000Z",
        "finishedAt": "2026-12-06T12:06:18.000Z",
        "updatedAt": "2026-12-06T12:06:18.000Z"
      }
    ]
  },
  "exitCode": 0
}
```

---

## 5. 自测与验收命令（Self-Test）

1. **轻量本地 Mock 自测（零 Windows / Antigravity / 外网依赖，跨平台）**：
   ```bash
   cd clawbridge-agent
   npm install
   npm run selftest:mock
   ```
   使用内置进程内 Mock Protocol v1 Relay（`ws://127.0.0.1:<ephemeral>`）+ 临时目录占位配置（不读取用户本机真实配置）+ 真实 `host/index.mjs`、管理器与 Mock Driver 运行全套校验（含令牌编解码、`MISSING_CONFIG` 与参数校验、`--prompt` 字面量边界、工作区沙箱、`status.hostVersion`、`tasks list`、`projects purge` 与旧版 Host `UNKNOWN_COMMAND` / `PROTOCOL_ERROR` 兼容回归测试）。全部通过后输出 `MOCK_SELFTEST_PASSED`，退出码为 `0`。

2. **完整端到端验收套件（需要真实 Windows Host + Antigravity + 同级 `../relay` 与 `../bridge` 或线上环境）**：
   ```bash
   cd clawbridge-agent

   # (A) 完整 6 阶段本地 WSS + Windows 计划任务 + 真实 Antigravity 验收
   #     要求存在同级 ../relay 与 ../bridge（或设置 CLAWBRIDGE_RELAY_DIR / CLAWBRIDGE_BRIDGE_DIR）；
   #     在独立 clawbridge-agent 仓库中缺失这两个目录时会以退出码 2 退出并提示改用 selftest:mock 或 --external。
   npm run selftest

   # (B) 外部调用端针对已部署中继与运行中 Windows Host 的 E2E 验收
   CLAWBRIDGE_AGENT_RELAY_URL="wss://relay.example.com" \
   CLAWBRIDGE_AGENT_TOKEN="cbag1_<example-caller-token>" \
   node ./scripts/selftest-e2e.mjs --external
   ```
