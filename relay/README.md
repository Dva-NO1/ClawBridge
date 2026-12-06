# ClawBridge VPS 中继服务（`relay/`）详细部署与使用指南

> 返回仓库首页：[../README.md](../README.md) ｜ AI 自动化部署手册：[../docs/AGENT_DEPLOY.md](../docs/AGENT_DEPLOY.md)

`relay/` 是 ClawBridge 的跨网加密转发服务。当你需要**不在同一局域网**（例如手机用 5G 流量控制家里电脑，或云端 AI Agent 远程驱动本地电脑 Antigravity）时部署它；若你只在同一个路由器 Wi-Fi 下使用手机与电脑，可完全跳过本组件。

中继服务只做三件事：**设备 SHA-256 令牌鉴权**、**6 位一次性配对绑定**、**配对通道内加密帧透传（手机离线时最多暂存 200 条通知）**。它不解析聊天正文、不保存历史对话、不接触你的 OpenAI / Google 账号凭证。

---

## 1. 前置条件

| 项目 | 具体要求 |
| :--- | :--- |
| **服务器配置** | 任意具备**独立公网 IPv4 地址**的云服务器（VPS / 轻量应用服务器），最低 **1 vCPU / 512 MB 内存 / 10 GB 磁盘**（运行内存占用约 `25 ~ 35 MB`） |
| **操作系统** | **Ubuntu 22.04 / 24.04 LTS** 或 **Debian 12**（一键脚本基于 `apt` 与 `systemd`；其他 Linux 发行版可手动用 Node.js 启动） |
| **运行权限** | `root` 用户，或具备 `sudo` 权限的普通用户 |
| **Node.js 版本** | **Node.js >= 20**（若服务器尚未安装，`deploy.sh` 会自动安装 Node.js 20 LTS） |
| **域名要求** | **可选，不强制**。默认支持**免域名公网 IPv4 + 自签 TLS 证书**直连；若你已有域名，也支持 Nginx + Let's Encrypt 或 Caddy 自动签发正规证书 |
| **云安全组 / 防火墙放行端口** | 见下表（**必须在云厂商网页控制台「安全组 / 防火墙」入站规则中放行**，否则外部无法连入） |

### 端口放行对照表

| 部署模式 | 云安全组必须放行的入站端口 | 用途说明 |
| :--- | :--- | :--- |
| **模式 A：免域名公网 IPv4 直连（默认推荐）** | **`TCP 8443`**（若用 `--port` 自定义则放行对应端口） | Node.js 原生加载 10 年期自签 TLS 证书，直接对外提供 `wss://<VPS_IP>:8443` |
| **模式 B：Nginx + Let's Encrypt 域名模式** | **`TCP 80`** 与 **`TCP 443`** | `80` 用于 Let's Encrypt HTTP-01 验证与跳转，`443` 对外提供 `wss://<域名>`，反代本机 `127.0.0.1:8787` |
| **模式 C：Caddy 自动证书域名模式** | **`TCP 80`** 与 **`TCP 443`** | Caddy 自动申请/续期证书并反代本机 `127.0.0.1:8787` |
| **模式 D：仅本地 HTTP 后端（自备反代/隧道）** | 按你自己的前端反代配置决定 | 中继仅监听 `127.0.0.1:8787`（明文 WS），由你已有的 Nginx/Caddy/Cloudflare 负责外层 TLS |

---

## 2. 部署步骤（命令写全）

`relay/deploy/deploy.sh` 为**幂等脚本**：重复执行不会清空已配对设备状态（`/var/lib/clawbridge-relay/state.json`），在公网 IP 不变时也会自动复用已有自签证书（不会导致客户端证书失配）。

### 2.1 拉取仓库代码

通过 SSH 登录 VPS 后执行：

```bash
sudo apt-get update -y && sudo apt-get install -y git curl ca-certificates
git clone https://github.com/Dva-NO1/ClawBridge.git /opt/ClawBridge-src
cd /opt/ClawBridge-src/relay/deploy
```

> 若后续更新代码，只需执行 `git -C /opt/ClawBridge-src pull --ff-only` 后重新运行下方 `deploy.sh` 即可。

### 2.2 选择一种模式执行一键部署

#### 方式一：免域名公网 IPv4 直连模式（小白首选，无需买域名、无需配 DNS）

```bash
cd /opt/ClawBridge-src/relay/deploy
sudo bash deploy.sh
```

- 脚本会自动探测本机公网 IPv4、签发包含该 IP SAN 的 10 年期 TLS 证书（保存在 `/etc/clawbridge-relay/tls/`）、安装依赖到 `/opt/clawbridge-relay`、注册并启动 `clawbridge-relay.service`。
- 若云主机处于 NAT 环境或自动探测到的内网 IP 不对，请显式指定公网 IP 与端口：
  ```bash
  sudo bash deploy.sh --ip 203.0.113.10 --port 8443
  ```
- 如需强制轮换重新生成自签 TLS 证书，附加 `--regen-cert`：
  ```bash
  sudo bash deploy.sh --ip 203.0.113.10 --port 8443 --regen-cert
  ```

#### 方式二：自有域名 + Nginx + Let's Encrypt 正规证书模式

1. 先在你的域名服务商后台添加一条 **`A` 记录**，将 `relay.yourdomain.com` 解析到 VPS 公网 IPv4（如使用 Cloudflare，建议先开启灰云「仅 DNS」以便 Certbot 验证，或开启橙云并将 SSL/TLS 设为 `Full (Strict)`）。
2. 执行部署命令：
   ```bash
   cd /opt/ClawBridge-src/relay/deploy
   sudo bash deploy.sh --domain relay.yourdomain.com --email you@yourdomain.com
   ```

#### 方式三：自有域名 + Caddy 自动 HTTPS 模式

```bash
cd /opt/ClawBridge-src/relay/deploy
sudo bash deploy.sh --domain relay.yourdomain.com --proxy caddy
```

#### 方式四：仅部署本地后端（供已有 Nginx / Caddy / 隧道接入）

```bash
cd /opt/ClawBridge-src/relay/deploy
sudo bash deploy.sh --proxy none --host 127.0.0.1 --port 8787
```

反代配置模板可直接参考 [`deploy/nginx-relay.conf.example`](./deploy/nginx-relay.conf.example) 或 [`deploy/Caddyfile.example`](./deploy/Caddyfile.example)（核心要求：必须透传 WebSocket 头 `Upgrade` 与 `Connection: upgrade`，并将长连接超时 `proxy_read_timeout` / `proxy_send_timeout` 调至 `3600s`）。

---

## 3. 配置项逐项说明

生产部署默认将环境变量写入 `/etc/clawbridge-relay/relay.env`（权限 `600`，模板见 [`.env.example`](./.env.example)），由 `/etc/systemd/system/clawbridge-relay.service` 加载：

| 环境变量名 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `RELAY_HOST` | `127.0.0.1`（`deploy.sh` 免域名模式下设为 `0.0.0.0`） | 监听网卡地址。直接对外提供原生 TLS 时必须为 `0.0.0.0`；置于本机 Nginx/Caddy 后方时应设为 `127.0.0.1` 仅允许本机反代访问。 |
| `RELAY_PORT` | `8787`（`deploy.sh` 免域名模式下设为 `8443`） | 监听 TCP 端口号。 |
| `RELAY_STATE_FILE` | `./data/state.json`（生产环境为 `/var/lib/clawbridge-relay/state.json`） | 持久化状态文件路径，保存已注册设备的 `tokenHash`（仅 SHA-256 哈希，无明文 token）、配对关系 `pairs` 及每个配对最多 200 条离线通知队列。 |
| `RELAY_TLS_CERT` | 空（不启用原生 TLS） | PEM 证书公钥文件路径（如 `/etc/clawbridge-relay/tls/cert.pem`）。与 `RELAY_TLS_KEY` 同时非空时，服务自动启用原生 HTTPS/WSS（TLS 1.2+）。 |
| `RELAY_TLS_KEY` | 空（不启用原生 TLS） | PEM 证书私钥文件路径（如 `/etc/clawbridge-relay/tls/key.pem`，权限应为 `600`）。 |
| `RELAY_MAX_CONN_PER_MIN_PER_IP` | `20` | 单个客户端 IP 每分钟允许发起的最大 WebSocket 新建连接数（防暴力扫描频控）。Agent 版高频并发调用场景可调高至 `120`。 |

修改 `/etc/clawbridge-relay/relay.env` 后，执行以下命令生效：

```bash
sudo systemctl restart clawbridge-relay.service
```

---

## 4. 部署验证与各端连接地址填写指南

### 4.1 在 VPS 本机与外部电脑验证中继是否正常

1. **检查 systemd 服务状态**：
   ```bash
   sudo systemctl is-active clawbridge-relay.service
   # 预期输出：active
   ```
2. **检查本机健康探针 `/healthz`**：
   ```bash
   # 免域名公网 IPv4 模式（原生自签 TLS，默认 8443）：
   curl -fkS https://127.0.0.1:8443/healthz

   # 域名反代模式或纯后端模式（本机 HTTP 8787）：
   curl -fsS http://127.0.0.1:8787/healthz
   ```
   **预期输出**（看到 `"ok":true` 即服务正常）：
   ```json
   {"ok":true,"service":"clawbridge-relay","v":1,"tls":true,"uptimeSec":12}
   ```
3. **从你的本地电脑验证公网防火墙是否已放通**（最关键一步）：
   ```bash
   # 免域名 IP 模式（将 203.0.113.10:8443 换成你的真实 VPS IP 与端口）：
   curl -fkS https://203.0.113.10:8443/healthz

   # 域名模式：
   curl -fsS https://relay.yourdomain.com/healthz
   ```
   若本机能通、自己电脑 `curl` 超时，100% 是云厂商网页后台「安全组 / 防火墙」未放行该 TCP 端口。
4. **运行内置协议全量自测（可选，不影响线上端口）**：
   ```bash
   cd /opt/ClawBridge-src/relay
   npm test
   # 预期末尾输出：RELAY_SELFTEST_PASSED
   ```

### 4.2 部署完成后，各端分别填什么地址？

同一个中继服务可**同时**承载「手机控制电脑（支持多部手机同时在线）」与「外部 AI Agent 远程控制电脑（Agent 版）」，互不干扰：

| 客户端 / 组件 | 免域名 IP 模式填写的地址 | 域名模式填写的地址 | 在哪里填写 & 是否需要额外开关 |
| :--- | :--- | :--- | :--- |
| **Windows 电脑端桌面桥（`bridge/`）** | `wss://203.0.113.10:8443`<br>*(直接填 `203.0.113.10:8443` 也会自动补全)* | `wss://relay.yourdomain.com` | 托盘控制台右侧「外网中继地址」输入框点「保存并应用」（或 `install-bridge.ps1 -RelayUrl ...`）。填公网 IP 时会自动开启自签证书兼容。 |
| **Android 手机端（`android/`）** | `wss://203.0.113.10:8443`<br>*(直接填 `203.0.113.10:8443` 亦可)* | `wss://relay.yourdomain.com` | App 底部「设置 → 外网中继服务器」填入后点「保存中继设置并重连」。填公网 IP 时 App 自动开启自签 TLS 兼容。 |
| **Agent 版电脑端 Host（`agent/host/`）** | `wss://203.0.113.10:8443` | `wss://relay.yourdomain.com` | 安装时传入 `-RelayUrl "wss://..."`；**注意：若为免域名自签 IP 模式，必须同时附加 `-TrustSelfSigned` 参数**。 |
| **Agent 版外部调用端 CLI（`agent/cli/`）** | `wss://203.0.113.10:8443` | `wss://relay.yourdomain.com` | 环境变量 `CLAWBRIDGE_AGENT_RELAY_URL` 或 `caller.json` 的 `relayUrl`；**若为免域名自签 IP 模式，需设 `CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED=1` 或传 `--trust-self-signed`**。 |

### 4.3 日常运维常用命令

```bash
# 查看实时运行日志（所有 token 自动脱敏为 [REDACTED]）
sudo journalctl -u clawbridge-relay.service -f

# 重启中继服务（配对关系保存在 /var/lib/clawbridge-relay/state.json，重启不丢配对）
sudo systemctl restart clawbridge-relay.service

# 备份配对状态文件（迁移服务器时复制此文件即可免重新配对）
sudo cp /var/lib/clawbridge-relay/state.json ~/clawbridge-state.backup.json
```

---

## 5. 常见问题与排查

1. **VPS 上 `deploy.sh` 跑通了，但电脑和手机一直显示「连接中 / 无法连接中继」？**
   - 在你的本地电脑终端运行 `curl -vk https://<VPS_IP>:8443/healthz`。
   - 如果卡在 `Trying <VPS_IP>:8443...` 超时：登录阿里云/腾讯云/AWS 网页控制台，检查实例绑定的**安全组（Security Group）入站规则**是否放行了 `TCP 8443`（注意部分轻量服务器既有系统内 `ufw`，又有云平台网页端「防火墙」，两边都要放行）。
2. **使用 Cloudflare 代理域名后 WebSocket 连不上（报 521 / 525 / 400）？**
   - 登录 Cloudflare 控制台 → **Network** → 确认 **WebSockets** 开关为开启状态。
   - 进入 **SSL/TLS → Overview**：若源站用了 `deploy.sh --domain`（已配 Let's Encrypt 或 Caddy 证书），加密模式必须设为 **Full (strict)**，不要选 `Flexible`（会导致无限重定向或降级断开）。
3. **Agent 版或脚本短时间连续调了二十几次 CLI 后报 `429 Too Many Requests` 或连接被拒？**
   - 中继默认单 IP 频控 `RELAY_MAX_CONN_PER_MIN_PER_IP=20`（每分钟最多新建 20 条连接）。
   - 解决办法：① 将轮询间隔设为 `>= 4 秒`；或 ② 在 `/etc/clawbridge-relay/relay.env` 添加 `RELAY_MAX_CONN_PER_MIN_PER_IP=120` 并执行 `sudo systemctl restart clawbridge-relay.service`。
4. **给 VPS 换了新公网 IP 后自签证书报错？**
   - 在新 IP 的 VPS 上执行 `sudo bash deploy.sh --ip <新公网IP> --port 8443 --regen-cert` 重新签发匹配新 IP 的证书即可。
