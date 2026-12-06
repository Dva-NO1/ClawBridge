# ClawBridge Windows 电脑端桌面桥（`bridge/`）详细安装与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ Android 手机端指南：[../android/README.md](../android/README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md)

`bridge/` 是运行在 Windows 电脑上的后台守护服务与系统托盘控制台（`ClawBridgeDesktop.exe`），供**手机端 App（`android/`）**远程或局域网管理电脑上的 **Antigravity** 与 **Codex CLI**。

> **与 Agent 版的区别与共存说明**：
> - `bridge/` 服务于**人类在手机 App 上交互操作**（看双端额度、看实时对话流、点通知审批、传图传文件、切换模型），Windows 计划任务名为 `ClawBridge`，配置目录为 `%APPDATA%\clawbridge\`。
> - 如果你需要让**另一台云端 AI Agent 通过命令行 JSON 自动给电脑派活**，请使用 [`../agent/`](../agent/README.md)（计划任务名为 `ClawBridgeAgentHost`，配置目录为 `%APPDATA%\clawbridge-agent\`）。两者进程、端口、目录完全独立，可在同一台电脑同时开机运行。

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

### 4.3 开机自启管理、重启与卸载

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
