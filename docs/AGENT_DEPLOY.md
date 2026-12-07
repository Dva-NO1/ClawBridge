# ClawBridge 面向 AI Agent 的一键自动化部署手册 (`AGENT_DEPLOY.md`)

> **文档目标受众**：具备文件读写与终端命令执行能力的自主 AI Agent（如 Antigravity、Claude Code、Codex、OpenClaw、Muse 等）。
> **执行原则**：本文档所有安装脚本均为**幂等设计（Idempotent）**，可安全重复执行；每一步均提供**精确命令**、**机器可判定的成功判据（退出码 + 关键输出字段）**与**确定性排障路径**，无需向人类追问即可独立完成全栈或按需子集部署。

---

## 0. 部署拓扑选择与一键脚本总表

在开始执行前，根据用户任务目标确定需要部署的组件组合：

| 目标场景 | 需要执行的章节 |
| :--- | :--- |
| **仅让外部 AI Agent 远程驱动 Windows 上的 Antigravity** | **第 1 节（中继）** → **第 3 节（Agent 版 Host + Caller）** |
| **仅让手机在同一局域网（Wi-Fi）下控制 Windows 电脑** | **第 2 节（Windows 电脑端）** → **第 4 节（Android 手机端）** 或 **第 5 节（iOS 手机端）** |
| **让手机通过 5G 外网 + 局域网双模式控制 Windows 电脑** | **第 1 节（中继）** → **第 2 节（Windows 电脑端）** → **第 4 节（Android 手机端）** 或 **第 5 节（iOS 手机端）** |
| **全栈部署（Android / iOS 手机 + 外部 AI Agent 同时共享同一中继与同一台电脑）** | **第 1 节 → 第 2 节 → 第 3 节 → 第 4 / 5 节**（各组件端口、进程、配对通道完全隔离，且多部手机可同时在线零互踢） |

### 仓库内置幂等一键脚本清单

| 组件 | 脚本路径（相对仓库根） | 运行环境 | 幂等行为说明 |
| :--- | :--- | :--- | :--- |
| **VPS 中继安装/更新** | `relay/deploy/deploy.sh` | Linux (`root` / `sudo`) | 保留 `/var/lib/clawbridge-relay/state.json` 已有配对；同公网 IP 自动复用现有自签 TLS 证书（传 `--regen-cert` 才重签）；域名模式使用 `--keep-until-expiring` 防限流 |
| **Windows 桌面桥安装** | `bridge/scripts/install-bridge.ps1` | Windows PowerShell | 自动停止旧进程释放 `ClawBridgeDesktop.exe` 文件锁、合并更新 `%APPDATA%\clawbridge\config.json`、重编托盘程序并覆盖注册 `ClawBridge` 计划任务 |
| **Windows 桌面桥卸载** | `bridge/scripts/uninstall-bridge.ps1` | Windows PowerShell | 停止并注销 `ClawBridge` 计划任务（不存在时安全跳过）；传 `-PurgeData` 才清理配置目录 |
| **Agent 版 Host 安装配对** | `agent/scripts/install-agent-service.ps1` | Windows PowerShell | 同一 `RelayUrl` 下若已有有效配对凭证则自动复用（传 `-RotateTokens` 才轮换），覆盖注册 `ClawBridgeAgentHost` 计划任务且绝不触碰手机版 `ClawBridge` |
| **Agent 版 Host 卸载** | `agent/scripts/uninstall-agent-service.ps1` | Windows PowerShell | 仅停止并清理 `ClawBridgeAgentHost` 计划任务与对应守护进程；传 `-PurgeData` 才清理 `tasks.json` 与审计日志 |
| **Agent 版独立配对签发** | `agent/scripts/provision-pair.mjs` | Node.js >= 20 | 仅执行中继配对与双令牌生成，不修改系统计划任务 |
| **iOS 跨端协议与静态安全审计** | `ios/Verification/ProtoAudit/run-proto-audit.mjs` + `ios/Verification/E2EHarness/audit-ios-sources.mjs` | Node.js >= 22.5 + Python 3.10+ | 纯只读隔离审计（自动将临时 `APPDATA` 重定向至 `os.tmpdir()`，零改动本机 `%APPDATA%\clawbridge` 生产配置） |
| **iOS 未签名 Release IPA 打包** | `ios/scripts/build-unsigned-ipa.sh` | macOS (`Xcode 15.2+` + `xcodegen`) | 幂等清理临时 DerivedData、重新生成 `ClawBridge.xcodeproj`、校验 4 份 Plist/Entitlements 与 `arm64` 架构并输出 `.ipa` 及 `.sha256` |
| **桌面桥离线全链路回归自测** | `bridge/src/selftest-{loopback,symbol-manifest,question,slash-commands}.mjs` | Node.js >= 22.5 | 纯进程内临时端口与隔离目录自测（验证双模传输、符号清单、`ask_question` 无头问答与结构化 `/swarm`/`/goal` 作用域，零触碰正式 `%APPDATA%\clawbridge`） |
| **Agent 版离线轻量 Mock 自测** | `agent/scripts/selftest-mock.mjs` (`npm --prefix agent run selftest:mock`) | Node.js >= 22.5 | 进程内 Mock Relay + Mock Hub + SQLite 全套 Suites `(a)`–`(h)` 回归校验，零外网与桌面 UI 依赖 |

---

## 1. 中继服务部署（`relay/` · Linux VPS）

### 1.1 环境检查命令

在目标 Linux VPS 上执行：

```bash
uname -s && . /etc/os-release && echo "OS=${ID} ${VERSION_ID}"
id -u
curl -4 -fsSL --max-time 5 https://api.ipify.org && echo ""
ss -tlnp | grep -E ':(8443|8787|443)\b' || echo "PORTS_FREE"
```

- **通过标准**：
  - `OS` 为 `ubuntu`（20.04+）或 `debian`（11+）；
  - `id -u` 输出 `0`（若非 `0`，确认 `sudo -n true` 退出码为 `0`）；
  - 输出合法的公网 IPv4 地址；
  - 目标端口（默认免域名模式为 `8443`）未被无关服务占用（若已被 `clawbridge-relay` 自身占用则属正常幂等重跑）。

### 1.2 按顺序执行的确切命令

```bash
# 步骤 1：幂等拉取或更新仓库至 /opt/ClawBridge-src
sudo apt-get update -y && sudo apt-get install -y git curl ca-certificates openssl
if [[ -d /opt/ClawBridge-src/.git ]]; then
  sudo git -C /opt/ClawBridge-src pull --ff-only
else
  sudo git clone https://github.com/Dva-NO1/ClawBridge.git /opt/ClawBridge-src
fi

# 步骤 2A（默认推荐：免域名公网 IPv4 自签 TLS 模式，监听 TCP 8443）
cd /opt/ClawBridge-src/relay/deploy
sudo bash deploy.sh --port 8443

# 【替代步骤 2B：若用户明确提供了已解析到本机的域名与邮箱，改用 Nginx + Let's Encrypt 模式】
# sudo bash deploy.sh --domain relay.yourdomain.com --email you@yourdomain.com
```

### 1.3 每一步的成功判据

依次执行以下 3 条校验命令：

```bash
# 判据 1：systemd 服务必须为 active（退出码 0）
sudo systemctl is-active clawbridge-relay.service

# 判据 2：本机健康检查返回 JSON 且包含 "ok":true（免域名模式测 https://127.0.0.1:8443/healthz，域名模式测 http://127.0.0.1:8787/healthz）
curl -fkS https://127.0.0.1:8443/healthz

# 判据 3：运行内置协议回归测试（使用临时端口 18787，不影响线上服务）
node /opt/ClawBridge-src/relay/src/selftest.mjs
```

- **成功标志**：
  1. `systemctl is-active` 输出 `active` 且退出码 `0`；
  2. `/healthz` 返回 `{"ok":true,"service":"clawbridge-relay","v":1,"tls":true,"uptimeSec":...}`；
  3. `selftest.mjs` 末尾输出 `RELAY_SELFTEST_PASSED` 且退出码 `0`；
  4. 记录输出的连接地址供后续客户端使用：
     - 免域名模式：`RELAY_URL="wss://<VPS公网IP>:8443"`（且自签证书标记 `IS_SELF_SIGNED=true`）
     - 域名模式：`RELAY_URL="wss://<域名>"`（`IS_SELF_SIGNED=false`）

### 1.4 失败时的排查路径

1. **`deploy.sh` 报 `Could not auto-detect VPS IPv4`**：
   - 机器无公网网卡直绑或出站受限 → 从外部获知公网 IP 后显式传参：`sudo bash deploy.sh --ip <公网IPv4> --port 8443`。
2. **`systemctl is-active` 非 `active` 或端口冲突 `EADDRINUSE`**：
   - 运行 `sudo journalctl -u clawbridge-relay.service -n 50 --no-pager` 查看具体报错；
   - 若 `8443` 被占用，换空闲端口重跑：`sudo bash deploy.sh --port 9443`。
3. **VPS 本机 `curl https://127.0.0.1:8443/healthz` 成功，但从外部机器 `curl -fkS https://<VPS_IP>:8443/healthz` 连接超时**：
   - 检查系统防火墙：`sudo ufw status`（若 active，执行 `sudo ufw allow 8443/tcp`）及 `sudo iptables -L -n`；
   - 若系统防火墙已放行仍超时，明确告知用户在云服务商控制台（阿里云/腾讯云/AWS 安全组）放行入站 **`TCP 8443`**。
4. **Agent 版高频调用报 `HTTP 429 Too Many Requests`**：
   - 追加频控上限并重启：
     ```bash
     grep -q '^RELAY_MAX_CONN_PER_MIN_PER_IP=' /etc/clawbridge-relay/relay.env \
       && sudo sed -i 's/^RELAY_MAX_CONN_PER_MIN_PER_IP=.*/RELAY_MAX_CONN_PER_MIN_PER_IP=120/' /etc/clawbridge-relay/relay.env \
       || echo "RELAY_MAX_CONN_PER_MIN_PER_IP=120" | sudo tee -a /etc/clawbridge-relay/relay.env
     sudo systemctl restart clawbridge-relay.service
     ```

---

## 2. Windows 电脑端桌面桥部署（`bridge/` · 供手机端连接）

### 2.1 环境检查命令

在 Windows PowerShell 中执行：

```powershell
[Environment]::OSVersion.VersionString
node -v
node -e "import('node:sqlite').then(() => console.log('NODE_SQLITE_OK'))"
Test-Path "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
Test-Path "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe"
Get-Command codex -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
```

- **通过标准**：
  - `node -v` 版本 **>= `v22.5.0`**，且打印 `NODE_SQLITE_OK`；
  - `csc.exe` 路径检查返回 `True`（Windows 10/11 默认内置）；
  - `Antigravity.exe` 返回 `True` 或 `codex` 命令存在（至少满足其一）。

### 2.2 按顺序执行的确切命令

```powershell
# 步骤 1：幂等拉取或更新仓库（建议使用纯英文路径，兼容后续 Android 构建）
if (Test-Path "C:\ClawBridge\.git") {
  git -C "C:\ClawBridge" pull --ff-only
} else {
  git clone https://github.com/Dva-NO1/ClawBridge.git "C:\ClawBridge"
}
Set-Location "C:\ClawBridge"

# 步骤 2：运行幂等安装脚本
# - 若仅有局域网需求，去掉 -RelayUrl 参数即可；
# - 若使用第 1 节部署的中继，将 wss://203.0.113.10:8443 替换为实际 RELAY_URL；
# - 若当前 PowerShell 具备管理员权限，附加 -ConfigureFirewall 自动放行 TCP 18791 / UDP 18792
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$FwFlag = if ($IsAdmin) { @("-ConfigureFirewall") } else { @() }

powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1 `
  -RelayUrl "wss://203.0.113.10:8443" `
  @FwFlag
```

### 2.3 每一步的成功判据

在 PowerShell 执行以下验证命令：

```powershell
# 判据 1：托盘可执行文件与计划任务均已就绪
Test-Path "C:\ClawBridge\bridge\ClawBridgeDesktop.exe"
(Get-ScheduledTask -TaskName "ClawBridge").State

# 判据 2：等待 3 秒后读取运行态与双通道 6 位配对码
Start-Sleep -Seconds 3
node --no-warnings "C:\ClawBridge\bridge\src\index.mjs" --show-pair-code

# 判据 3：执行进程内双模式安全回环自测、符号清单自测、结构化斜杠命令自测与 ask_question 交互桥接自测（使用独立测试端口，不干扰正式进程）
node --no-warnings "C:\ClawBridge\bridge\src\selftest-loopback.mjs"
node --no-warnings "C:\ClawBridge\bridge\src\selftest-symbol-manifest.mjs"
node --no-warnings "C:\ClawBridge\bridge\src\selftest-slash-commands.mjs"
node --no-warnings "C:\ClawBridge\bridge\src\selftest-question.mjs"
```

- **成功标志**：
  1. `Test-Path` 返回 `True`；
  2. `--show-pair-code` 输出 `=== ClawBridge Runtime Status ===`（若配置了真实外网中继，`connected: true` 且 `authenticated: true`；同时输出 `WAN Relay Pairing Info` 与 `LAN Direct Pairing Info` 的 6 位数字 `code`）；
  3. `selftest-loopback.mjs` 打印 `ALL 8 P2 DUAL-MODE LOOPBACK & SECURITY CHECKS PASSED!`、`selftest-symbol-manifest.mjs` 打印 `BRIDGE_SYMBOL_MANIFEST_SELFTEST_PASSED`、`selftest-slash-commands.mjs` 打印 `BRIDGE_SLASH_COMMANDS_SELFTEST_PASSED` 且 `selftest-question.mjs` 打印 `ALL 7 ANTIGRAVITY QUESTION BRIDGE SELF-TEST CHECKS PASSED`，退出码均为 `0`。

### 2.4 失败时的排查路径

1. **`node:sqlite` 报错 `ERR_UNKNOWN_BUILTIN_MODULE`**：
   - 本机 Node.js 版本低于 22.5 → 使用 `winget install OpenJS.NodeJS.LTS` 升级 Node.js 后重开终端重跑。
2. **`runtime-status.json` 中 `connected: false`**：
   - 检查 `%APPDATA%\clawbridge\config.json` 中 `relayUrl` 是否仍为占位符 `wss://relay.example.com`；
   - 若中继为自签 IP 证书，确认 `"trustSelfSigned": true`；
   - 读取最新桌面桥日志定位原因：
     ```powershell
     Get-ChildItem "$env:APPDATA\clawbridge\logs" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | Get-Content -Tail 40
     ```
3. **局域网手机扫不到电脑**：
   - 检查端口监听：`Get-NetTCPConnection -LocalPort 18791 -State Listen`；
   - 若无管理员权限未能自动加防火墙规则，提示用户以管理员身份执行：
     `New-NetFirewallRule -DisplayName "ClawBridge LAN Direct" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 18791; New-NetFirewallRule -DisplayName "ClawBridge LAN Discovery" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 18792`。
4. **手机发送 `/swarm`、`/goal` 未触发原生作用域或报 `unsupported_slash_command`**：
   - 运行 `node --no-warnings "C:\ClawBridge\bridge\src\selftest-slash-commands.mjs"` 验证结构化作用域模块完好，并确认已重启 `ClawBridge` 计划任务加载新代码；
   - 核对消息是否遵守**严格行首空白分隔前缀规则**（句中 `/swarm` 按设计保持普通文本），且未使用 `/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 等桌面/TUI 本地专属命令。
5. **远端触发 `ask_question` 时手机未收到 `waiting_input` / `PendingQuestionCard` 或报 `already_answered`**：
   - 运行 `node --no-warnings "C:\ClawBridge\bridge\src\selftest-question.mjs"` 确认 `GetAllCascadeTrajectories` 与 `HandleCascadeUserInteraction` 桥接自测 7/7 通过，并确认本机 `%USERPROFILE%\.gemini\antigravity\daemon\hub_*.json` 存在有效运行中 Hub；
   - 若 `session.question.ack` 返回 `already_answered`，说明多设备在线场景下另一端已率先完成回答，直接拉取最新 `session.open` 快照同步即可。

---

## 3. Agent 版部署（`agent/` · Windows Host 常驻端 + 外部 AI 调用端）

> **前置依赖**：必须先拥有一个可用的 ClawBridge 中继地址 `RELAY_URL`（见第 1 节）。Agent 版直接复用该中继，**无需改动中继任何配置**。

### 3A. Windows 被控端 Host 部署（运行 Antigravity 的电脑）

#### 3A.1 环境检查命令

```powershell
node -v
node -e "import('node:sqlite').then(() => console.log('NODE_SQLITE_OK'))"
Test-Path "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe"
Get-ChildItem "$env:USERPROFILE\.gemini\antigravity\daemon\hub_*.json" -ErrorAction SilentlyContinue | Select-Object Name, LastWriteTime
```

- **通过标准**：`node >= 22.5`（输出 `NODE_SQLITE_OK`），且 `Antigravity.exe` 存在（建议桌面已打开并登录 Antigravity）。

#### 3A.2 按顺序执行的确切命令

```powershell
Set-Location "C:\ClawBridge\agent"

# 1. 先跑离线轻量 Mock 自测，确认代码与依赖完整（不依赖外网）
npm install --no-audit --no-fund
npm run selftest:mock

# 2. 执行幂等安装与自动配对脚本
# - 若中继为自签公网 IP（如 wss://203.0.113.10:8443），保留 -TrustSelfSigned；
# - 若中继为正规域名证书（如 wss://relay.yourdomain.com），去掉 -TrustSelfSigned
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
  -RelayUrl "wss://203.0.113.10:8443" `
  -WorkspaceRoot "$env:USERPROFILE\Desktop\AntigravityProjects" `
  -TrustSelfSigned
```

#### 3A.3 成功判据

```powershell
# 判据 1：计划任务 ClawBridgeAgentHost 必须处于 Running 状态
(Get-ScheduledTask -TaskName "ClawBridgeAgentHost").State

# 判据 2：服务日志最后几行出现 Authenticated and online on Relay
Start-Sleep -Seconds 3
Get-Content "$env:APPDATA\clawbridge-agent\logs\service.log" -Tail 10

# 判据 3：已生成供外部 AI Agent 使用的凭证文件（包含 cbag1_ 开头的 callerToken）
Test-Path "$env:APPDATA\clawbridge-agent\caller-credentials.json"

# 判据 4：在本机直接用生成的凭证跑一次 status 闭环校验（退出码必须为 0）
node .\cli\clawbridge-agent.mjs status --trust-self-signed --pretty
```

- **成功标志**：
  1. `selftest:mock` 输出 `MOCK_SELFTEST_PASSED`；
  2. 计划任务状态为 `Running`，`service.log` 包含 `Authenticated and online on Relay` 且 `"paired":true`；
  3. `status` 命令退出码为 `0`，输出 JSON 中 `"ok": true`、`"hostOnline": true`、`"autoAnswerRecommendedMinutes": 0`、`"antigravity": { "running": true, "loggedIn": true }`。

---

### 3B. 外部调用端 Caller 部署（云端虚拟机 / AI Agent 所在机器）

#### 3B.1 环境检查命令

```bash
node -v
```

- **通过标准**：`Node.js >= 20.0.0`。

#### 3B.2 按顺序执行的确切命令

1. 拉取仓库并安装 `agent/` 依赖：
   ```bash
   git clone https://github.com/Dva-NO1/ClawBridge.git ~/ClawBridge
   cd ~/ClawBridge/agent
   npm install --omit=dev --no-audit --no-fund
   ```
2. 将 Windows Host 上 `%APPDATA%\clawbridge-agent\caller-credentials.json` 中的 `relayUrl` 与 `callerToken`（`cbag1_...`）写入调用端 `~/.clawbridge-agent/caller.json`（权限 `600`）：
   ```bash
   mkdir -p ~/.clawbridge-agent
   chmod 700 ~/.clawbridge-agent
   cat > ~/.clawbridge-agent/caller.json <<'EOF'
   {
     "relayUrl": "wss://203.0.113.10:8443",
     "callerToken": "cbag1_<替换为Windows端导出的真实callerToken>",
     "callerId": "cloud-agent-01",
     "timeoutMs": 65000,
     "trustSelfSigned": true
   }
   EOF
   chmod 600 ~/.clawbridge-agent/caller.json
   ```
   > 注意：若中继使用正规域名 TLS 证书，务必将 `"trustSelfSigned"` 设为 `false`。

#### 3B.3 成功判据（含全自动跨网端到端任务验证）

```bash
cd ~/ClawBridge/agent

# 判据 1：查询远端电脑与 Antigravity 状态（退出码 0）
node ./cli/clawbridge-agent.mjs status --pretty

# 判据 2：执行端到端全自动验收（新建演示项目 -> 派发创建 hello.txt 任务 -> 轮询完成 -> 校验文件哈希 -> 软删除演示项目）
# 若为自签证书中继需带 CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1；正规证书去掉该变量
CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1 node ./scripts/selftest-e2e.mjs --external
```

- **成功标志**：末尾输出 `EXTERNAL_E2E_SELFTEST_PASSED` 且进程退出码为 `0`。

> **外部 AI Agent 运行期处理结构化斜杠命令、`task message` 追问与 `waiting_input`（`ask_question`）指引**：
> - **原生 `/swarm`、`/goal`、`$skill` 与 `@path`**：在 `task send` 或 `task message` 的消息**行首空白分隔前缀**中写入 `/swarm`、`/goal`、系统 `/` 命令或 `$skill名`（以及正文任意非反引号处写入工作区真实存在的 `@相对路径`），Host 会通过结构化 `SendUserCascadeMessage` 原生激活蜂群与 `goal_stop` 钩子，并在 `task status` / `task output` 中暴露 `activatedCommands`、`swarmState` 与 `goalState`（句中提及 `/swarm` 绝不误触发；`/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 仅限桌面本地界面/TUI，远程调用立即返回 `UNSUPPORTED_SLASH_COMMAND` 退出码 `2`）。
> - **向已有任务原会话续发消息（`task message`）**：运行 `node ./cli/clawbridge-agent.mjs task message --id <taskId> --prompt "<追问或行首/指令>"` 可直接复用原会话上下文继续派活（支持自动重激活已 `completed` 的任务）。
> - **无头回答 `ask_question`（`waiting_input`）**：当轮询 `task status --id <taskId>`（或 `task output --id <taskId>`）返回 `"status": "waiting_input"` 时，`data.pendingQuestion` 会完整列出 `questionId`、`questions[]`、1-based `options[]`（含 `isRecommended` / `recommendedOption`）及 `allowFreeText`。直接调用 `node ./cli/clawbridge-agent.mjs task answer --id <taskId> --option <1..N>`（多选题如 `--option 1,3`，或自由文本 `--text "<自定义回答>"`）即可无头恢复任务继续执行（注意处于 `waiting_input` 时不可误调 `task message`，否则返回 `TASK_WAITING_INPUT` 退出码 `8`）；无人值守批处理亦可在 `task send` 时显式附加 `--auto-answer-minutes <分钟>`（默认 `0` 关闭）。

#### 3.4 Agent 版失败排查路径（按 CLI 退出码精确分流）

| CLI 退出码 | `error.code` | 根因定位与修复命令 |
| :---: | :--- | :--- |
| `2` | `MISSING_CONFIG` / `INVALID_ARGS` / `UNSUPPORTED_SLASH_COMMAND` | 检查 `~/.clawbridge-agent/caller.json` 是否存在且含 `relayUrl` + `callerToken`、`task answer` 参数是否合法，以及行首是否误用了 `/usage`、`/mcp`、`/skills`、`/feedback`、`/btw`、`/help` 等仅限桌面本地的命令。 |
| `3` | `AUTH_FAILED` | ① 检查是否误填了 `cbhost1_`（Host 令牌）；Caller 必须用 `cbag1_` 令牌。<br>② 在 Windows Host 执行 `install-agent-service.ps1 -RelayUrl ... -RotateTokens` 重新生成配对并同步新 `callerToken`。 |
| `4` | `RELAY_CONNECT_FAILED` / `REQUEST_TIMEOUT` | ① 执行 `curl -fkS https://<中继地址>/healthz` 检查网络与防火墙。<br>② 自签 IP 中继确认两端均启用了 `trustSelfSigned`。<br>③ 轮询间隔保持 `>= 4s` 防触发 429 频控。 |
| `5` | `HOST_OFFLINE` | Windows Host 未在线 → 在 Windows 运行 `Start-ScheduledTask -TaskName "ClawBridgeAgentHost"` 并查 `%APPDATA%\clawbridge-agent\logs\service.log`。 |
| `6` | `ANTIGRAVITY_NOT_LOGGED_IN` / `ANTIGRAVITY_LAUNCH_TIMEOUT` | Windows 上的 Antigravity 未登录或卡在首次欢迎页 → 在 Windows 桌面打开 Antigravity 完成一次账号登录即可自动恢复。 |
| `7` | `WORKSPACE_PATH_FORBIDDEN` / `PROJECT_BUSY` / `TASK_NOT_FOUND` | 目标路径不在 `workspaceRootDir` 子目录内、指定的任务 `--id` 不存在，或项目仍有未结束任务（含 `waiting_input`，需先回答或 `task cancel --id <activeTaskId>`）。 |
| `8` | `TASK_ALREADY_FINISHED` / `TASK_NOT_WAITING_INPUT` / `TASK_WAITING_INPUT` / `ANTIGRAVITY_TASK_ERROR` / `ANTIGRAVITY_MODAL_BLOCKED` | ① 若为 `task answer` 报 `TASK_ALREADY_FINISHED` 或 `TASK_NOT_WAITING_INPUT`，说明任务已结束或原问题已被外部处理，重新调用 `task status` 同步最新状态即可；<br>② 若为 `task message` 报 `TASK_WAITING_INPUT`（或任务停在 `waiting_input`），必须先调用 `task answer --id <id> ...` 回答当前挂起问题；<br>③ 若触发系统级确认弹窗 `waiting_approval`（`ANTIGRAVITY_MODAL_BLOCKED`）或 `ANTIGRAVITY_TASK_ERROR`，调用 `task output --id <id>` 查看部分产出与报错详情。 |

---

## 4. Android 手机端部署（`android/` · APK 安装或源码构建）

### 4.1 环境检查命令

```bash
# 若仅通过 ADB 安装现成 Release APK，只需检查 adb：
adb version
adb devices -l

# 若需从源码编译 APK，还需检查 JDK 17 与 Android SDK 35：
java -version
echo "JAVA_HOME=${JAVA_HOME:-UNSET} ANDROID_HOME=${ANDROID_HOME:-UNSET}"
```

- **通过标准**：
  - 若连接了真机，`adb devices` 显示 `<序列号> device`（若为 `unauthorized`，提示用户在手机屏幕点击「允许 USB 调试」）；
  - 若需源码编译，`java -version` 主版本必须为 **`17`**，且 `ANDROID_HOME` 下存在 `platforms/android-35` 与 `build-tools/35.0.0`。

### 4.2 按顺序执行的确切命令

#### 路径 A：直接下载 GitHub Release APK 并通过 ADB 安装（最快，免 SDK）

```bash
curl -fL -o /tmp/clawbridge-latest.apk \
  https://github.com/Dva-NO1/ClawBridge/releases/latest/download/ClawBridge-v2.3.7-android.apk
adb install -r /tmp/clawbridge-latest.apk
adb shell am start -n com.clawbridge.mobile/.MainActivity
```

#### 路径 B：从源码运行单元测试、构建 APK 并安装（注意：Windows 下仓库路径须为纯 ASCII 英文路径）

```bash
cd /path/to/ClawBridge/android

# 1. 运行 Robolectric 单元测试套件验证代码与协议模型完好
./gradlew testDebugUnitTest --no-daemon

# 2. 构建可直接安装的 Debug APK（无需配置签名密钥）
./gradlew assembleDebug --no-daemon

# 3. 若连接了手机，一键覆盖安装并拉起首页
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.clawbridge.mobile/.MainActivity
```

> **如需构建正式混淆签名 Release APK（幂等自动生成自签密钥库）**：
> ```bash
> cd /path/to/ClawBridge/android
> mkdir -p keystore
> if [[ ! -f keystore/release.jks ]]; then
>   keytool -genkeypair -v \
>     -keystore keystore/release.jks \
>     -alias clawbridge \
>     -keyalg RSA -keysize 2048 -validity 10000 \
>     -storepass clawbridge_local_pass \
>     -keypass clawbridge_local_pass \
>     -dname "CN=ClawBridge,O=SelfHosted,C=CN"
> fi
> cat > keystore.properties <<'EOF'
> AGM_RELEASE_STORE_FILE=keystore/release.jks
> AGM_RELEASE_STORE_PASSWORD=clawbridge_local_pass
> AGM_RELEASE_KEY_ALIAS=clawbridge
> AGM_RELEASE_KEY_PASSWORD=clawbridge_local_pass
> EOF
> ./gradlew assembleRelease --no-daemon
> ```

### 4.3 每一步的成功判据

```bash
# 判据 1：APK 产物存在且非空
ls -lh app/build/outputs/apk/debug/app-debug.apk

# 判据 2：若已通过 ADB 安装到真机，验证包路径存在且进程已运行
adb shell pm path com.clawbridge.mobile
adb shell pidof com.clawbridge.mobile
```

- **成功标志**：
  1. `testDebugUnitTest` 与 `assembleDebug`（或 `assembleRelease`）均输出 `BUILD SUCCESSFUL` 且退出码为 `0`；
  2. `pm path` 输出 `package:/data/app/.../base.apk`，`pidof` 输出非空进程号；
  3. 交付用户完成最后一步 6 位码绑定：将第 2 节 `node bridge/src/index.mjs --show-pair-code` 输出的 6 位数字与中继地址（或内网 IP）展示给用户在手机端填入。

### 4.4 失败时的排查路径

1. **Gradle 报 `Unsupported class file major version` 或 Kotlin JVM target 错误**：
   - 当前终端 `JAVA_HOME` 指向了 JDK 8/11 或过高预览版 → 切换 `JAVA_HOME` 至 **JDK 17** 后重跑。
2. **Windows 下报 `AAPT2 aapt2-*-windows.jar ... Non-ASCII character`**：
   - 当前路径包含中文字符 → 在 Gradle 命令追加 `"-Pandroid.overridePathCheck=true"`，或将仓库置于 `C:\ClawBridge` 纯英文目录。
3. **`adb install -r` 报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`**：
   - 手机内已安装旧包使用了不同签名证书（例如之前装了官方 Release 包，现在装本地自编 Debug 包）→ 先执行 `adb uninstall com.clawbridge.mobile` 再执行 `adb install`。
4. **Gradle 报 `SDK location not found`**：
   - 在 `android/local.properties` 写入本机 SDK 路径（如 Linux/macOS `sdk.dir=/Users/xxx/Library/Android/sdk`；Windows 注意双反斜杠转义 `sdk.dir=C\:\\Users\\xxx\\AppData\\Local\\Android\\Sdk`）。

---

## 5. iOS 手机端验证与打包部署（`ios/` · 协议审计 / macOS 构建 / 免 Mac 云端 IPA）

> 面向终端人类用户的侧载指南（AltStore / SideStore / Sideloadly / TrollStore）与配对步骤详见 **[../ios/README.md](../ios/README.md)**。

### 5.1 环境检查命令（Preflight Checks）

1. **本地协议契约与静态安全审计（Windows / Linux / macOS 均支持）**：
   ```bash
   node -v
   node -e "import('node:sqlite').then(() => console.log('NODE_SQLITE_OK'))"
   python3 --version 2>/dev/null || python --version
   ```
   - **通过标准**：`Node.js >= v22.5.0`（输出 `NODE_SQLITE_OK`），且 `python3` 或 `python` 版本 **>= `3.10`**。

2. **本地模拟器测试与无签名 `.ipa` 编译（仅 macOS 需要；无 Mac 时改走 GitHub Actions 云端流水线）**：
   ```bash
   sw_vers
   xcodebuild -version
   xcodegen --version
   xcrun simctl list devices available | grep -i "iPhone" | head -n 5
   ```
   - **通过标准**：`macOS >= 14.0`、`Xcode >= 15.2`、`xcodegen` 已安装（未安装则执行 `brew install xcodegen`），且存在至少一台可用 iPhone 模拟器。

### 5.2 按顺序执行的确切命令

#### 阶段 A：执行跨平台协议向量与 35 项静态安全审计（任意系统必跑）

在仓库根目录执行（纯只读隔离校验，不触碰本机 `%APPDATA%\clawbridge`）：

```bash
npm ci --prefix bridge --no-audit --no-fund
PYTHONDONTWRITEBYTECODE=1 node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all
node ios/Verification/E2EHarness/audit-ios-sources.mjs --ci
```

#### 阶段 B1（macOS 环境）：运行 6 组 SwiftPM 模拟器 XCTest 并一键打包未签名 `.ipa`

```bash
# 1. 移除可能存在的临时 .xcodeproj，确保 xcodebuild 直接解析 ios/Package.swift
rm -rf ios/ClawBridge.xcodeproj

# 2. 运行全部 6 组模拟器单元测试（Protocol / Security / Transport / Core / Platform / UI）
(
  cd ios
  xcodebuild test \
    -scheme ClawBridgeIOS-Package \
    -destination "platform=iOS Simulator,name=iPhone 16" \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance 30 \
    CODE_SIGNING_ALLOWED=NO
)

# 3. 一键生成工程、校验 4 份 Plist/Entitlements、编译 Release arm64 主程序 + 3 扩展并打包 .ipa
bash ios/scripts/build-unsigned-ipa.sh
```

#### 阶段 B2（无 Mac 环境）：通过 GitHub Actions `macos-15` 获取未签名 `.ipa`

仓库已内置 [../.github/workflows/ios-unsigned-ipa.yml](../.github/workflows/ios-unsigned-ipa.yml)（工作流名称 **`Build Unsigned iOS IPA`**）：
- 推送 `ios/**` 变更或在 GitHub Actions 页面手动触发 `workflow_dispatch`；
- 等待 `Protocol Vectors & Static Security Audit`（`ubuntu-latest`）与 `Simulator XCTest (A-F) & Unsigned Release IPA`（`macos-15`）全部通过后，下载 Artifact **`ClawBridge-iOS-v2.3.5-unsigned-ipa`**，交付用户通过 AltStore / SideStore / Sideloadly / TrollStore 安装并输入第 2 节桌面桥生成的 6 位配对码完成绑定。

### 5.3 每一步的成功判据

```bash
# 判据 1：跨平台协议审计退出码为 0，输出 JSON 中 "ok": true 且 "productionClawBridgeUntouched": true
PYTHONDONTWRITEBYTECODE=1 node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all

# 判据 2：iOS 静态安全与源码平衡审计退出码为 0，输出 JSON 中 "ok": true, "total": 35, "passed": 35
node ios/Verification/E2EHarness/audit-ios-sources.mjs --ci

# 判据 3（macOS 打包后）：校验未签名 IPA 压缩包结构完整且伴生 SHA-256 文件一致
unzip -t dist/ClawBridge-iOS-v2.3.5-unsigned.ipa
(cd dist && shasum -a 256 -c ClawBridge-iOS-v2.3.5-unsigned.ipa.sha256)
```

- **成功标志**：
  1. `run-proto-audit.mjs --module all` 退出码 `0`（55 种 Protocol v1 消息类型与 171 条黄金测试向量全部对齐，含 `session.question.answer` / `session.question.ack`）；
  2. `audit-ios-sources.mjs --ci` 退出码 `0`（`35/35` 静态安全、幂等性、v2.3.5 功能对齐与 Swift 括号词法平衡全部通过）；
  3. macOS 或 GitHub Actions `macos-15` 下 `xcodebuild test` 输出 `** TEST SUCCEEDED **`，`build-unsigned-ipa.sh` 输出 `SUCCESS: Unsigned iOS IPA packaged and verified!`，且 `shasum -a 256 -c` 输出 `OK`。

### 5.4 失败时的排查路径

1. **`run-proto-audit.mjs` 报 `Cannot find package 'ws'` 或 `PYTHON_AUDITOR_EXEC_ERROR`**：
   - 未安装 `bridge/` 依赖或未找到 Python → 先在仓库根目录执行 `npm ci --prefix bridge`，并确认 `python3`（或 `python`）在 `PATH` 中可用。
2. **`xcodebuild test -scheme ClawBridgeIOS-Package` 报找不到 `ClawBridgeIOS-Package` Scheme**：
   - `ios/` 目录下已存在 `xcodegen` 生成的 `ClawBridge.xcodeproj`，导致 `xcodebuild` 优先读取了 `.xcodeproj` 而非 `Package.swift` → 先执行 `rm -rf ios/ClawBridge.xcodeproj` 后重跑模拟器测试（后续执行 `build-unsigned-ipa.sh` 会自动重新生成 `.xcodeproj`）。
3. **`build-unsigned-ipa.sh` 报 `ERROR: xcodegen not found`**：
   - 在 macOS 执行 `brew install xcodegen` 安装后重试。
4. **用户使用免费 Apple ID（AltStore / SideStore / Sideloadly）侧载时报 `Maximum App IDs reached`（超出 3 个 App ID 限制）**：
   - 未签名 `.ipa` 内含 `1` 个主 App + `3` 个原生扩展（共 4 个 Bundle ID），而 Apple 免费账号限制同时激活 3 个 App ID → 提示用户在侧载工具弹窗中选择 **「Remove App Extensions（仅安装主 App）」**，主 App 全部核心功能不受影响；如需保留全部扩展，需使用付费 Apple 开发者账号或支持 TrollStore 的系统版本。

---

## 6. 全栈部署总验收速查表

部署完毕后，AI Agent 可按此表做最终逐项自检并向用户输出结构化交付摘要：

| 检查项 | 验收命令 | 期望结果 |
| :--- | :--- | :--- |
| **VPS 中继存活** | `curl -fkS https://<VPS_IP>:8443/healthz` | 返回 `{"ok":true,"service":"clawbridge-relay",...}` |
| **Windows 手机桌面桥在线与专项自测** | `Get-ScheduledTask -TaskName "ClawBridge"` + `node bridge/src/index.mjs --show-pair-code` + `node bridge/src/selftest-{loopback,symbol-manifest,slash-commands,question}.mjs` | `State = Running`，输出有效 6 位配对码，4 项桥端离线自测退出码均为 `0` |
| **Windows Agent Host 在线与 Mock 自测** | `Get-ScheduledTask -TaskName "ClawBridgeAgentHost"` + `npm --prefix agent run selftest:mock` | `State = Running`，`selftest:mock` 输出 `MOCK_SELFTEST_PASSED` |
| **外部 AI Agent 远程派活闭环** | `node agent/cli/clawbridge-agent.mjs status` | `exitCode = 0`，`"hostOnline": true`，`"loggedIn": true` |
| **Android 手机客户端就绪** | `adb shell pm path com.clawbridge.mobile`（或已构建出 APK 产物） | 输出已安装包路径或 APK 文件路径 |
| **iOS 手机客户端审计与打包就绪** | `PYTHONDONTWRITEBYTECODE=1 node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all` + `node ios/Verification/E2EHarness/audit-ios-sources.mjs --ci` | 退出码均为 `0`（`"ok": true`、`35/35` 通过），并产出或由 Actions 下载 `ClawBridge-iOS-v2.3.5-unsigned.ipa` |
