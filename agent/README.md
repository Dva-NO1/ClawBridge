# ClawBridge Agent Edition (`clawbridge-agent`)

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

**通过自建 ClawBridge 中继，远程以纯 JSON CLI / 程序化方式安全驱动 Windows 主机上的 Antigravity IDE —— 零中继改动、零入站端口开放、原生支持 `/swarm` 多智能体与技能透传。**

> 返回仓库首页：[../README.md](../README.md) ｜ VPS 中继部署指南：[../relay/README.md](../relay/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md) ｜ 深入架构原理与运维手册：[./docs/AGENT_EDITION_GUIDE.md](./docs/AGENT_EDITION_GUIDE.md)

---

## 1. 项目简介

`clawbridge-agent` 为外部 **AI Agent、MCP Server、CI/CD 流水线与自动化脚本** 提供了一套标准化远程控制接口，用于经由现有的 ClawBridge WebSocket 中继（Protocol v1）安全操控 Windows 桌面端的 **Antigravity**：

- **零中继 / 零移动端改动**：复用现有 ClawBridge Protocol v1 中继的独立配对转发通道，Host 端使用 `ag-host-<uuid>` ⇄ `ag-caller-<uuid>` 独立配对，与手机端通道完全隔离、互不可见。
- **纯 JSON 输入输出 + 确定性退出码**：CLI 全部子命令输出统一结构化 JSON，并按错误类别返回确定性退出码（`0`–`8`），便于被任意 Agent 框架或 MCP 工具直接解析调用。
- **完整任务生命周期与工作区防护**：支持项目列出/新建/软删/回收站彻底清理，异步任务下发（单并发持久化 FIFO 队列）、状态轮询、完整回复与工作区文件 SHA-256 变更提取、任务取消与历史列表查询。
- **蜂群 `/swarm` 与技能透传**：支持将 `/swarm`、`$技能`、`@文件` 提示词无损透传至远端 Antigravity，并在任务轮询期间自动追踪派生的子智能体状态。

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
│  执行对话、文件读写与 /swarm   │   校验登录态、工作区与任务状态    │  cbhost1_* + 沙箱 + 审计日志 │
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
>   "maxTaskRuntimeMs": 7200000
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
| *(目录位置)* | `CLAWBRIDGE_AGENT_DATA_DIR` | `%APPDATA%\clawbridge-agent` | 指定 Host 配置文件、`tasks.json`、`recycle-bin\` 与 `logs\` 的根目录。 |

#### B. 外部调用端 Caller 凭证文件（`~/.clawbridge-agent/caller.json`）与环境变量

> Windows Host 执行完安装脚本后，会在 `%APPDATA%\clawbridge-agent\caller-credentials.json` 自动生成一份可直接复制到外部云主机保存为 `~/.clawbridge-agent/caller.json` 的凭证文件。

| JSON 字段名 | 对应环境变量 | 对应 CLI 参数 | 默认值与说明 |
| :--- | :--- | :--- | :--- |
| `relayUrl` | `CLAWBRIDGE_AGENT_RELAY_URL` | `--relay <url>` | **必填**。与 Windows Host 连接的同一个中继地址。 |
| `callerToken`（或 `token`） | `CLAWBRIDGE_AGENT_TOKEN` | `--token <cbag1_...>` | **必填**。`cbag1_` 开头的外部调用端专用令牌（内含 `callerDeviceId`、`callerDeviceToken` 与 256-bit `appSecret`）。请妥善保密，泄露时在 Host 执行 `-RotateTokens` 即可立即作废。 |
| `callerId` | `CLAWBRIDGE_CALLER_ID` | `--caller-id <id>` | 默认 `cli-<主机名>`。调用方身份标识，会原样记录到电脑端 `logs/commands.jsonl` 与删除审计 `deletedBy` 字段，方便区分多台云端 Agent。 |
| `timeoutMs` | `CLAWBRIDGE_AGENT_TIMEOUT_MS` | `--timeout <ms>` | 默认 `65000`（最低 `3000`）。单次 CLI RPC 请求等待响应的最大毫秒数（`task send` 异步秒回，不会受任务长耗时阻塞）。 |
| `trustSelfSigned` | `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` | `--trust-self-signed` | 默认 `false`。当连接免域名自签 IP 证书中继（如 `wss://203.0.113.10:8443`）时设为 `true`。 |
| *(配置文件路径)* | `CLAWBRIDGE_CALLER_CONFIG` | — | 显式指定 Caller JSON 凭证文件路径（未设时默认读 `~/.clawbridge-agent/caller.json`）。 |

---

## 3. 命令手册

### 3.1 全局参数

| 参数 | 环境变量 / 配置字段 | 说明 |
| :--- | :--- | :--- |
| `--relay <url>` | `CLAWBRIDGE_AGENT_RELAY_URL` / `relayUrl` | 中继 WebSocket 地址（如 `wss://relay.example.com`），**必填**；缺失时返回 `MISSING_CONFIG`（退出码 `2`） |
| `--token <cbag1_...>` | `CLAWBRIDGE_AGENT_TOKEN` / `token` / `callerToken` | Caller 专用令牌（`cbag1_...`），**必填**；缺失时返回 `MISSING_CONFIG`（退出码 `2`） |
| `--caller-id <id>` | `CLAWBRIDGE_CALLER_ID` / `callerId` | 调用方标识（默认 `cli-<hostname>`），写入审计日志与 `deletedBy` |
| `--timeout <ms>` | `CLAWBRIDGE_AGENT_TIMEOUT_MS` / `timeoutMs` | 单次 RPC 请求超时毫秒数（下限 `3000`，默认 `65000`） |
| `--insecure` / `--trust-self-signed` | `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` / `trustSelfSigned` | 跳过 TLS 证书校验（**仅限本地测试自签证书，存在安全风险，详见[安全说明](#5-安全说明)**） |
| `--input-json <json-or->` | — | 以 JSON 对象传入子命令参数；传 `-` 时从 `stdin` 读取 |
| `--pretty` | — | 格式化缩进输出 JSON |
| `--help` / `-h` | — | 输出 JSON 格式帮助信息（命令列表、环境变量示例与退出码表） |

---

### 3.2 命令详解与输出样例

> 说明：以下输出均为脱敏后的**示例 JSON**。除 `--pretty` 外，CLI 默认输出单行压缩 JSON。

#### (1) `status` — 查询 Host 在线状态、版本与 Antigravity 运行/登录态

```bash
node ./cli/clawbridge-agent.mjs status --pretty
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

> `--permanent` 模式下 `permanent` 为 `true`、`mode` 为 `"permanent"`、`recyclePath` 为 `null`。若尝试删除 `workspaceRootDir` 之外的项目，返回 `WORKSPACE_PATH_FORBIDDEN`（退出码 `7`）；若项目有正在运行或排队的任务，返回 `PROJECT_BUSY`（退出码 `7`）。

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

按名称清理输出示例（`--all` 时 `action` 为 `"purge_all"`）：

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

> `--name` 与 `--all` 互斥，同时传入返回 `INVALID_ARGS`（退出码 `2`）；目标不存在返回 `PROJECT_NOT_FOUND`（退出码 `7`）；若对端为未升级的旧版 Host，返回 `UNKNOWN_COMMAND`（退出码 `2`）。

---

#### (6) `task send` — 异步派发任务至持久化 FIFO 队列

```bash
# 字面文本提示词
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "在项目根目录创建 hello.txt 并写入 Hello" \
  --model flash \
  --pretty

# 从本地文件读取提示词（两种写法等价）
node ./cli/clawbridge-agent.mjs task send --project demo-app --prompt @./prompt.txt --pretty
node ./cli/clawbridge-agent.mjs task send --project demo-app --prompt-file ./prompt.txt --pretty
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

> 可选参数：`--title <title>`（默认 `[Agent] <prompt 前 48 字符>`）、`--model <model>`（Host 端未传时默认为 `pro`）、`--prompt-text <text>`（严格字面文本，不解析 `@` 文件前缀）。

---

#### (7) `task status` — 轮询任务进度与状态

```bash
node ./cli/clawbridge-agent.mjs task status --id task_example01_00000001 --pretty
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

> `status` 可能值：`queued`、`running`、`waiting_approval`（远端触发交互弹窗或人工确认阻塞）、`completed`、`failed`、`cancelled`。建议外网轮询间隔设为 `>= 4s` 以避免触发中继单 IP 新连接频控。

---

#### (8) `task output` — 获取任务完整回复、工具调用与变更文件清单

```bash
node ./cli/clawbridge-agent.mjs task output --id task_example01_00000001 --pretty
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

> 若任务终态为 `failed` 或 `cancelled`，CLI 会将 `ok` 置为 `false`、返回非零退出码 `8`（携带 `error` 与 `data`）：
>
> ```json
> {
>   "ok": false,
>   "command": "task.output",
>   "reqId": "00000000-0000-4000-8000-000000000110",
>   "ts": "2026-12-06T12:07:05.000Z",
>   "error": {
>     "code": "TASK_CANCELLED",
>     "message": "任务已被调用方 (agent-cli-01) 取消"
>   },
>   "data": {
>     "taskId": "task_example01_00000002",
>     "status": "cancelled",
>     "isFinal": true,
>     "replyText": "",
>     "messages": [],
>     "toolActions": [],
>     "filesChanged": [],
>     "harvestedAt": null,
>     "error": {
>       "code": "TASK_CANCELLED",
>       "message": "任务已被调用方 (agent-cli-01) 取消"
>     }
>   },
>   "exitCode": 8
> }
> ```

---

#### (9) `task cancel` — 取消排队中或运行中的任务

```bash
node ./cli/clawbridge-agent.mjs task cancel --id task_example01_00000002 --pretty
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

> 若任务已处于 `completed`、`failed` 或 `cancelled`，返回 `cancelled: false` 及 `note` 说明。

---

#### (10) `tasks list` — 查询持久化历史任务列表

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
        "title": "[Agent] 在项目根目录创建 hello.txt 并写入 Hello",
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

> 若 `--limit` 为 `0`、负数、小数或非数字，返回 `INVALID_ARGS`（退出码 `2`）；若对端为尚未支持该指令的旧版 Host，返回 `UNKNOWN_COMMAND`（退出码 `2`）。

---

### 3.3 退出码与错误码对照表

| 退出码 (`exitCode`) | 类别常量 | 关联 `error.code` |
| :---: | :--- | :--- |
| `0` | `OK` | 无（`ok: true`） |
| `1` | `INTERNAL_ERROR` | `INTERNAL_ERROR` |
| `2` | `INVALID_ARGS` | `INVALID_ARGS`, `UNKNOWN_COMMAND`, `PROMPT_FILE_NOT_FOUND`, `MISSING_CONFIG` |
| `3` | `AUTH_ERROR` | `AUTH_FAILED`, `AUTH_TIMEOUT`, `UNAUTHENTICATED`, `AUTH_RATE_LIMITED`, `INVALID_ROLE`, `AGENT_CHANNEL_DISABLED`, `AGENT_CHANNEL_MISCONFIGURED` |
| `4` | `NETWORK_ERROR` | `RELAY_CONNECT_FAILED`, `REQUEST_TIMEOUT`, `VERSION_MISMATCH`, `INVALID_JSON`, `PROTOCOL_ERROR` |
| `5` | `HOST_OFFLINE` | `HOST_OFFLINE`, `HOST_DISCONNECTED` |
| `6` | `ANTIGRAVITY_UNAVAILABLE` | `ANTIGRAVITY_NOT_LOGGED_IN`, `ANTIGRAVITY_NOT_RUNNING`, `ANTIGRAVITY_NOT_INSTALLED`, `ANTIGRAVITY_LAUNCH_TIMEOUT`, `ANTIGRAVITY_RPC_ERROR` |
| `7` | `RESOURCE_OR_SANDBOX_ERROR` | `PROJECT_NOT_FOUND`, `PROJECT_ALREADY_EXISTS`, `PROJECT_BUSY`, `WORKSPACE_PATH_FORBIDDEN`, `TASK_NOT_FOUND` |
| `8` | `TASK_EXECUTION_ERROR` | `TASK_FAILED`, `TASK_CANCELLED`, `ANTIGRAVITY_TASK_ERROR`, `ANTIGRAVITY_MODAL_BLOCKED` |

---

## 4. `/swarm` 与技能透传说明

通过 `task send` 远程驱动 Antigravity 时，必须清楚区分 **本地 CLI 提示词读取规则** 与 **远端 Antigravity 语义令牌透传**：

### 4.1 提示词参数读取规则（防误读本地文件）

| 参数形式 | 行为说明 | 示例 |
| :--- | :--- | :--- |
| `--prompt "<文本>"` | **永远为字面量文本**（只要不以 `@` 开头）。即使调用端当前工作目录存在同名文件（如 `hello.txt`），也绝不会隐式读取磁盘文件 | `--prompt "hello.txt"` → 发送字面字符串 `"hello.txt"` |
| `--prompt @<file>` | 仅当字符串以 `@` 开头时，从**调用端本地磁盘**读取 `<file>` 内容；文件不存在或 `@` 后为空均返回错误（退出码 `2`） | `--prompt @./prompt.txt` |
| `--prompt-file <file>` | 显式从**调用端本地磁盘**读取 `<file>` 内容 | `--prompt-file ./prompt.txt` |
| `--prompt-text "<文本>"` | **严格保持字面量**，即使文本开头是 `@` 也不会读取本地文件 | `--prompt-text "@src/index.ts 请加类型注解"` |
| `--input-json '{...}'` | JSON 中的 `prompt` 字段**严格保持字面量**，不会触发 `@` 文件读取 | `--input-json '{"project":"demo-app","prompt":"@README.md 检查拼写"}'` |

### 4.2 在 Prompt 中透传 `/swarm`、`$skill`、`@path` 给远端 Antigravity

当你在 `prompt` 中包含以下令牌时，`clawbridge-agent` 会将其作为提示词正文通过 `CreateConversation` 原样发送给 Windows 主机上的 Antigravity：

- **`/swarm`**：激活远端 Antigravity 多智能体蜂群模式（并行拆分与协作）；Host 端还会通过 `conversation_summaries.db` 的 `parent_conversation_id` 监控所有派生子智能体（`runningSubagents`），等待所有蜂群子任务收敛完成后才将主任务标记为 `completed`。
- **`$技能名`**：调用远端 Antigravity 已安装的对应 Skill（如 `$ui-ux-pro-max`、`$frontend-design`）。
- **`@路径`**：在远端项目工作区内引用指定文件或目录上下文。

**正确透传示例：**

```bash
# 1. 在 prompt 中同时透传 /swarm、$skill 与项目内 @path（不以 @ 开头，--prompt 安全字面透传）
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt "/swarm 使用 $ui-ux-pro-max 优化 @src/App.tsx 的响应式布局并补充测试"

# 2. 若整条 prompt 恰巧需要以 @ 开头引用远端文件，请用 --prompt-text（或 --input-json），避免被本地 CLI 解析为 @<local-file>
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt-text "@src/App.tsx 请分析此组件的性能瓶颈"

# 3. 多行复杂 /swarm 任务，推荐写入本地文件后用 --prompt-file 投递
node ./cli/clawbridge-agent.mjs task send \
  --project demo-app \
  --prompt-file ./swarm-task.md
```

---

### 4.3 AI 助手（如 Claude Code / Codex / Muse / 云端 Agent）自动派发任务标准范式

外部 AI 助手在驱动本工具时，**严禁在单条命令上死等任务跑完**，应遵循「检查在线 → 创建/确认项目 → 异步 `task send` 拿 `taskId` → 每 5 秒 `task status` 轮询 → `task output` 取回回复与变更文件清单」五步标准闭环。

#### 范例一：Shell 脚本自动化派活与轮询回收（可直接供 AI Agent 执行）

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

  if [[ "$STATE" == "completed" || "$STATE" == "failed" || "$STATE" == "cancelled" ]]; then
    break
  fi
  if [[ "$STATE" == "waiting_approval" ]]; then
    echo "Warning: Remote Antigravity is waiting for manual approval modal on desktop!" >&2
  fi
done

# 5. 取回最终回复与 SHA-256 变更文件列表（若任务失败，此步退出码为 8 并输出具体 error）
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

# 1. 检查状态 -> 2. 派发任务 -> 3. 轮询完成 -> 4. 读取产出
status = call_agent_cli("status")
sent = call_agent_cli("task", "send", "--project", "demo-app", "--prompt", "编写单元测试并运行验证")
task_id = sent["taskId"]

while True:
    time.sleep(5)
    st = call_agent_cli("task", "status", "--id", task_id)
    if st["status"] in ("completed", "failed", "cancelled"):
        break

result = call_agent_cli("task", "output", "--id", task_id)
print("Antigravity 回复:", result["replyText"])
print("新增/修改文件:", result["filesChanged"])
```

---

## 5. 安全说明

1. **双令牌与端到端应用密钥模型**：
   - **独立角色令牌**：Host 持有 `cbhost1_<payload>`（包含 `hostDeviceId`、`hostDeviceToken` 与 `callerSecretSha256`），Caller 持有 `cbag1_<payload>`（包含 `callerDeviceId`、`callerDeviceToken` 与 `appSecret`）。
   - **双层校验**：中继层分别对双方 `deviceToken` 进行 SHA-256 鉴权并按 `pairId` 单播隔离；Host 端对每条 `agent.request` 额外使用 `crypto.timingSafeEqual` 对 `SHA-256(appSecret)` 与 `callerSecretSha256` 进行常量时间比对。
   - **角色混用拦截**：将 `cbhost1_*` 当作 Caller 令牌或伪造载荷时，`token-codec.mjs` 与 Host 会立即拒绝并返回 `AUTH_FAILED`（退出码 `3`）。
2. **工作区根目录强沙箱（Workspace Jail）**：
   - `projects create` 与 `projects delete` 严格限制在 `workspaceRootDir`（默认 `%USERPROFILE%\Desktop\AntigravityProjects`）的直属或子级目录内。
   - 严禁设置磁盘根目录为 `workspaceRootDir`，严禁包含 `..`、UNC 路径（`\\...`）、Windows 保留设备名或通过符号链接/目录联接（symlink/junction）逃逸至工作区外；任何针对工作区外现有项目的删除请求均会被硬拦截并返回 `WORKSPACE_PATH_FORBIDDEN`（退出码 `7`）。
   - `projects purge` 同样经过 `fs.realpathSync` 校验，仅允许删除 `<dataDir>\recycle-bin\` 内的非符号链接直属子目录。
3. **回收站软删与结构化审计日志**：
   - `projects delete` 默认采用软删除，将项目移动至 `%APPDATA%\clawbridge-agent\recycle-bin\<timestamp>_<slug>_<hex>` 并保存 `manifest.json`（记录原路径、操作者与时间），支持后续排查或通过 `projects purge` 彻底清理。
   - 所有命令、删除（含被拦截的越界删除与回收站彻底清理）以及守护进程生命周期事件均落盘写入：
     - `%APPDATA%\clawbridge-agent\logs\commands.jsonl`
     - `%APPDATA%\clawbridge-agent\logs\deletions.jsonl`
     - `%APPDATA%\clawbridge-agent\logs\service.log`
   - 审计日志器内置自动脱敏，会对 `cbag1_*`、`cbhost1_*`、64 位十六进制密钥及 `token`/`secret`/`password`/`csrf` 字段替换为 `[REDACTED]`。
4. **`--insecure` / `--trust-self-signed` 风险提示**：
   - 启用 `--insecure`、`--trust-self-signed` 或 `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` 会将 WebSocket TLS 的 `rejectUnauthorized` 设为 `false`，即**关闭对服务端 TLS 证书的信任校验**。
   - 这会使传输通道暴露在中间人攻击（MITM）之下，导致令牌与指令内容有泄露或被篡改风险。**该选项仅限本地回环或内网自签名测试环境使用，切勿在公网/生产中继环境启用。**

---

## 6. 开发与自测

### 6.1 轻量本地 Mock 自测（推荐，零依赖跨平台）

```bash
npm install
npm run selftest:mock
```

- **用途与特点**：内置进程内 Mock Protocol v1 中继（`ws://127.0.0.1:<ephemeral>`）、临时隔离目录与自动生成的测试占位凭证，**完全不读取本机真实配置或环境变量**，无需 Windows 计划任务、Antigravity IDE 或外网连接即可在任意平台运行。
- **覆盖范围**：
  1. 双令牌编解码与 SHA-256 常量时间校验、角色混用拦截；
  2. CLI `--help` 与参数校验（含缺失 `CLAWBRIDGE_AGENT_RELAY_URL` / `CLAWBRIDGE_AGENT_TOKEN` 触发 `MISSING_CONFIG` 退出码 `2`、`INVALID_ARGS`、`PROMPT_FILE_NOT_FOUND`）；
  3. `--prompt` 字面量边界回归测试（同名文件不误读、`@file` / `--prompt-file` / `--prompt-text` 行为）；
  4. 真实 `host/index.mjs` 子进程集成测试（`status.hostVersion`、`AUTH_FAILED`、`tasks list` 分页与过滤、`projects purge`、`UNKNOWN_COMMAND` 及停止后 `HOST_OFFLINE`）；
  5. 真实 `ProjectManager` + `TaskManager` + `AuditLogger`（配合 Mock Driver）验证工作区沙箱越界拦截、`recycle-bin` 与 `deletions.jsonl` 审计；
  6. 旧版 Host 兼容与畸形响应 `PROTOCOL_ERROR` 防护。
- **预期输出**：全部用例通过，末尾打印 `MOCK_SELFTEST_PASSED`，退出码为 `0`。

### 6.2 完整端到端自测（`npm run selftest` 与 `--external`）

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

## 7. 目录结构（位于主仓库 `agent/` 目录）

```text
agent/
├── cli/
│   └── clawbridge-agent.mjs          # 外部 AI Agent 调用端 CLI（纯 JSON I/O + 确定性退出码）
├── docs/
│   └── AGENT_EDITION_GUIDE.md        # 详细架构原理、接口规范与运维指南
├── host/
│   ├── index.mjs                     # Windows 出站 WSS 守护进程（心跳保活、重连与指令分发）
│   ├── antigravity-driver.mjs        # 本地 ConnectRPC + SQLite/Transcript 驱动与文件快照差分
│   ├── audit-logger.mjs              # 结构化审计日志（commands.jsonl / deletions.jsonl / service.log）
│   ├── config.mjs                    # Host 配置加载与环境变量解析
│   ├── project-manager.mjs           # 工作区沙箱项目管理与回收站软删/清理
│   ├── task-manager.mjs              # 持久化单并发 FIFO 任务队列与 tasks.json 管理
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
│   ├── errors.mjs                    # 统一 AgentError 与退出码映射表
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

## 8. 常见问题与排查

| 现象 / 退出码 | 常见原因 | 排查与解决方法 |
| :--- | :--- | :--- |
| **`MISSING_CONFIG`（退出码 `2`）** | 未配置 `CLAWBRIDGE_AGENT_RELAY_URL` 或 `CLAWBRIDGE_AGENT_TOKEN`，且 `~/.clawbridge-agent/caller.json` 不存在 | 检查环境变量是否 `export`，或把 Windows 上生成的 `%APPDATA%\clawbridge-agent\caller-credentials.json` 复制到调用端 `~/.clawbridge-agent/caller.json`。 |
| **`AUTH_FAILED`（退出码 `3`）** | ① 误把 `cbhost1_...`（Host 令牌）填给了 Caller；<br>② Host 执行过 `-RotateTokens` 导致旧 `cbag1_...` 令牌失效；<br>③ 中继重启时丢失了未持久化的临时状态 | 重新从 Windows Host 的 `%APPDATA%\clawbridge-agent\caller-credentials.json` 复制最新 `callerToken`（以 `cbag1_` 开头）；若仍报错，在 Windows 执行 `install-agent-service.ps1 -RelayUrl ... -RotateTokens` 重新配对。 |
| **`RELAY_CONNECT_FAILED` / `self-signed certificate`（退出码 `4`）** | ① VPS 防火墙未放行中继端口；<br>② 中继使用 `deploy.sh` 免域名自签 IP 证书，但调用端未开启自签信任 | ① 在调用端执行 `curl -vk https://<中继地址>/healthz` 验证连通性；<br>② 若中继是公网 IP 自签证书，Host 安装时加 `-TrustSelfSigned`，Caller 设置 `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1`（或 `caller.json` 设 `"trustSelfSigned": true`）。 |
| **轮询时偶发 `429 Too Many Requests`（退出码 `4`）** | 轮询间隔过短（如 `< 2s`），触发了中继单 IP 每分钟 20 次连接上限 | 将 `task status` 轮询间隔调至 **`>= 4 秒`**，或在 VPS `/etc/clawbridge-relay/relay.env` 中增大 `RELAY_MAX_CONN_PER_MIN_PER_IP=120`。 |
| **`HOST_OFFLINE`（退出码 `5`）** | Windows 电脑关机/休眠，或本机 `ClawBridgeAgentHost` 计划任务未运行 | 在 Windows PowerShell 运行 `Get-ScheduledTask -TaskName "ClawBridgeAgentHost"` 检查状态，并查看 `%APPDATA%\clawbridge-agent\logs\service.log` 最后几行连接日志。 |
| **`ANTIGRAVITY_NOT_LOGGED_IN`（退出码 `6`）** | 电脑上的 Antigravity IDE 未登录账号或 Google OAuth 登录态已过期 | 在电脑桌面打开 Antigravity IDE 完成一次账号登录，无需重启 `ClawBridgeAgentHost` 即可立即恢复。 |
| **`WORKSPACE_PATH_FORBIDDEN` / `PROJECT_BUSY`（退出码 `7`）** | 试图在 `workspaceRootDir` 之外新建/删除项目，或删除尚有运行中任务的项目 | 检查 `status` 返回的 `workspaceRootDir`；删除忙碌项目前先执行 `task cancel --id <activeTaskId>`。 |
| **`ANTIGRAVITY_MODAL_BLOCKED` / `waiting_approval`（退出码 `8`）** | 任务在桌面端触发了需要人工点击确认的系统/权限弹窗 | 在桌面查看 Antigravity 窗口处理弹窗，或调用 `task cancel --id <taskId>` 取消该任务并在提示词中约束在工作区内操作。 |

---

## 9. 许可证

本项目基于 [MIT License](./LICENSE) 开源发布。
