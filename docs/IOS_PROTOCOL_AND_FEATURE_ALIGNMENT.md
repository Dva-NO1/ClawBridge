# ClawBridge iOS 版《协议与功能对齐表》（唯一开发与验收口径 v1.1 · 双签核准定稿版）

> **文档性质**：协调者直辖产出（Phase 1 唯一基线口径）  
> **核准状态**：✅ **已由 `verifier-e2e`（#12）与 `verifier-proto`（#17）完成源码级逐字段核对并双签通过（APPROVED）**  
> **执行铁律**：第二阶段开发与验收全程以此 v1.1 定稿表为唯一契约，**严禁自行增删任何协议字段、严禁改动 `relay/` 服务端任何代码与配置、严禁触碰生产大号**  
> **对标基线**：Android 客户端 `v2.3.2`（`android/app/src/main/java/com/clawbridge/mobile/`）、Windows 桌面桥 `v2.3.2`（`bridge/src/`）、自建 WSS 中继 `v1`（`relay/src/server.mjs`）

---

## 一、已锁定的架构红线（不可违背）

1. **连接与中继红线**：
   - **严禁使用 Tailscale** 或任何第三方组网工具。
   - 外网模式直接对接**现有阿里云自建 WSS 中继服务**（地址在 App 内可自由配置与修改，配置规则、裸公网 IPv4 自动识别及自签 TLS 证书兼容方式与安卓版 100% 一致）。
   - 同时完整保留与安卓版一致的**同一 Wi-Fi 局域网直连（LAN Direct：`ws://<LAN_IP>:18791` + UDP `18792` 广播发现）**及**Wi-Fi / 5G·4G 智能随网自动切换**。
2. **功能范围红线**：
   - **不做远程桌面 / 画面流功能**。
   - **不修改 `relay/` 中继服务端任何代码与配置**；**不新增安卓版没有的协议字段**；**不自动 `git push`**。
3. **高风险审批安全底线**：
   - 高风险操作（`riskLevel == "high"`，由桌面桥 `notification-engine.mjs` 硬编码判定，客户端严禁降级）**必须进入 App 内完成审批**。
   - **安全 PIN（4–6 位数字，`SHA-256(saltHex + ":" + pin)`）是强制底线**。
   - iOS 端额外支持 **Face ID / Touch ID（`LocalAuthentication`）解锁审批**，但**前提是用户已完成安全 PIN 设置**（严禁在未配置 PIN 时仅靠生物识别放行；Face ID 取消/失败/锁定时必须无缝回退至 PIN 输入框）。
4. **联调账号隔离纪律**：
   - **全程使用独立测试小号（独立 `deviceId` + 独立沙盒测试桥配对）进行联调测试**。
   - 中继与本机正在运行的生产大号（端口 `18790/18791` 及 `%APPDATA%\clawbridge`）**仅限只读核对，严禁向大号发送任何测试指令、配对请求或解绑操作**。

---

## 二、传输层、双模连接与握手规范

### 2.1 统一消息信封（Protocol v1 Envelope）

所有业务与控制消息（UDP 局域网发现探测包与 `/healthz` HTTP 探针除外）均使用 **UTF-8 JSON 文本帧**（**严禁发送 WebSocket Binary 二进制帧**，中继与局域网服务端收到二进制帧均直接返回 `protocol.error { code: "binary_not_supported" }`）：

```json
{
  "v": 1,
  "type": "string",
  "reqId": "uuid-v4-string",
  "ts": 1796375600000,
  "payload": {}
}
```

- **版本强校验**：收到 `v !== 1` 的帧时，客户端必须立即记录并展示版本不匹配错误（`protocolError`），绝不静默吞掉；发送帧必须固定 `"v": 1`。
- **单帧上限**：`16 MB`（`16 * 1024 * 1024` 字节）；大文件与产物统一采用 `256 KB` 原始字节块 Base64 分片传输（总文件上限 `64 MB`）。

### 2.2 双通道连接方式对比与 iOS 实现映射

| 维度 | 外网中继模式（WAN Relay） | 内网直连模式（LAN Direct） | iOS 实现方案与可行性 |
| :--- | :--- | :--- | :--- |
| **协议与地址** | `wss://<domain-or-ipv4>[:port]`（仅 `127.0.0.1` / `localhost` 允许 `ws://`，公网明文 `ws://` 客户端本地直接拦截报错） | `ws://<lan_ip>:<lanPort>`（默认端口 `18791`） | **原生可行**：`URLSessionWebSocketTask`（WAN/LAN 隔离独立 `URLSession`） |
| **URL 规范化规则** | 去尾斜杠；`https://`→`wss://`，`http://`→`ws://`，无协议头自动补 `wss://`；识别纯公网 IPv4（如 `203.0.113.10:8443`）自动默认开启 `trustSelfSigned` | 支持输入 `192.168.1.50`（自动补 `:18791`）或 `ws://192.168.1.8:18799/` | **原生可行**：`RelayURLNormalizer` 纯函数，与安卓 `SettingsStore.normalizeRelayUrl` & `isIpv4RelayHost` 同测试向量 |
| **TLS 自签证书兼容** | `trustSelfSigned == true` 时接受自签证书（用于免域名公网 IPv4 部署）；`false` 时走系统标准 CA 链校验 | 明文局域网本地 WebSocket（需 `Info.plist` 配置 `NSAllowsLocalNetworking = YES`，外网依然强制 `wss://`） | **原生可行**：自定义 `URLSessionDelegate` 处理 `NSURLAuthenticationMethodServerTrust` + `Info.plist` `NSAppTransportSecurity -> NSAllowsLocalNetworking = true` |
| **DNS 防劫持 / 代理旁路** | 安卓使用 DoH（Cloudflare/AliDNS）；外网走正常网络栈 | 安卓强制 `Proxy.NO_PROXY` + 绑定物理 `WIFI/ETHERNET` 网卡防 VPN / 双卡 5G 抢路由 | **原生可行**：WAN 支持 `NWParameters.PrivacyContext` DoH / 系统 DNS 回退；LAN 配置 `URLSessionConfiguration.connectionProxyDictionary = [:]` 禁用代理，并结合 `NWConnection` `requiredInterfaceType = .wifi / .wiredEthernet` 旁路 VPN 与蜂窝双网加速 |
| **局域网发现** | 不适用 | 1) 已配对优先探测已知 IP `GET http://<ip>:<port>/healthz`（返回 `{"ok":true,"lanEnabled":true,"deviceName":"..."}`）<br>2) 失败则向子网广播地址及 `255.255.255.255:18792` 发 UTF-8 `CLAWBRIDGE_DISCOVER v1`，单播收回 `{"deviceId","deviceName","lanPort","lanEnabled"}` | **原生可行（需权限配置）**：`NWConnection` / BSD `sendto` UDP 广播发现；`Info.plist` 必须声明 `NSLocalNetworkUsageDescription`（触发 iOS 本地网络授权弹窗；若用户拒绝则优雅提示并提供手动输入 IP 直连兜底，无需申请受限 Multicast Entitlement 即可使用单播 IP 直连，广播探测支持子网广播） |
| **智能随网自动切换** | 蜂窝网（5G/4G）且已配置/已配对外网中继时自动切 `WAN` | 连上 `Wi-Fi / 有线` 时自动优先切 `LAN` 快速探测；若外部陌生 Wi-Fi 未发现电脑（~3s）且已配外网中继，自动回退 `WAN` 并记忆当前网络键防反复横跳；手动点顶栏分段开关则在当前网络固定模式，下次换网恢复自动 | **原生可行**：`NWPathMonitor` 监听物理接口变化（穿透 `utun` VPN 识别 `.wifi` / `.wiredEthernet` / `.cellular`），复用与安卓 `decideAutoNetworkAction` 100% 同构的纯状态机 |
| **单路排他原则** | 手机端同一时刻**仅激活一路传输**（`RelayTransport` 或 `LanTransport`），切换时先 `stop()` 旧通道（Close `1000`）再 `start()` 新通道；内外网配对凭证完全独立存储，来回切换永不互清凭证 | 同左 | **原生可行**：`DualModeConnectionCoordinator` Actor 严格保证单活 Socket |

---

## 三、全量协议指令与事件清单（36 类消息逐字段契约）

> **铁律**：以下字段名、枚举值、嵌套层级与 Android `MonitorRepository.kt` / `RelayTransport.kt` / `LanTransport.kt` 及桌面端 `index.mjs` / `lan-server.mjs` / `relay/src/server.mjs` 完全一致，**严禁改名、严禁增删字段**。

### 3.1 连接、鉴权、配对与在线状态帧（15 类）

| # | `type` | 方向 | 通道 | `payload` 精确字段定义 | 行为与错误处理要求 |
| :- | :--- | :--- | :--- | :--- | :--- |
| 1 | `hello` | Phone → Relay | WAN | `{"role":"phone", "deviceId":string, "deviceToken":string, "deviceName":string, "appVersion":string}` | WebSocket `onOpen` 后 `10s` 内首帧必发；未配对时 `deviceToken` 传 `""` |
| 2 | `hello.ack` | Relay → Phone | WAN | 已配对：`{"role":"phone","deviceId":string,"paired":true,"pairId":string,"peerDeviceId":string,"peerOnline":boolean}`<br>未配对：`{"role":"phone","deviceId":string,"paired":false,"peerOnline":false}` | `paired == true` 后立即发送 `client.mode {"mode":"wan"}`；`paired == false` 进入待输入 6 位配对码态 |
| 3 | `hello.error` | Relay → Phone | WAN | `{"code":"auth_timeout"\|"unauthorized"\|"invalid_hello"\|"role_conflict"\|"invalid_token", "message":string}` | 收到 `invalid_token` 时清除本地 WAN 配对凭证并提示重新配对 |
| 4 | `auth` | Phone → Bridge | LAN | `{"deviceId":string, "lanToken":string, "deviceName":string, "mode":"lan"}` | 已配对内网设备连上 `ws://<ip>:18791` 后 `10s` 内首帧必发 |
| 5 | `auth.ack` | Bridge → Phone | LAN | `{"ok":true, "bridgeDeviceId":string, "bridgeDeviceName":string}` | 鉴权成功，更新已知 IP/设备名，启动心跳并上报 `client.mode {"mode":"lan"}` |
| 6 | `auth.error` | Bridge → Phone | LAN | `{"ok":false, "code":"invalid_lan_token"\|"rate_limited"\|"auth_timeout", "message":string, "retryAfterSec"?:number}` | `invalid_lan_token` 清除 Keychain 内 `lanToken`（保留 `knownIp`）；`rate_limited`（Close `4029`）展示 5 分钟锁定倒计时提示 |
| 7 | `pair.request` | Phone → Relay/Bridge | WAN / LAN | WAN：`{"code":string(6位数字), "deviceName":string}`<br>LAN：`{"code":string(6位数字), "deviceId":string, "deviceName":string}` | 提交桌面端显示的 6 位 10 分钟一次性配对码（注：WAN 先发 `hello` 再发 `pair.request`；LAN 未配对时新建连接首帧直接发 `pair.request`） |
| 8 | `pair.result` | Relay/Bridge → Phone | WAN / LAN | WAN 成功：`{"success":true,"pairId":string,"bridgeDeviceId":string,"deviceToken":string(64hex),"bridgeOnline":boolean}`<br>LAN 成功：`{"success":true,"lanToken":string(64hex),"bridgeDeviceId":string,"bridgeDeviceName":string,"bridgeOnline":true}`<br>失败：`{"success":false,"code":string,"message":string}` | 成功后将 `deviceToken` 或 `lanToken` 写入 **iOS Keychain**，标记 `paired=true`；失败展示中文 `message`（LAN 非锁定失败后关闭临时配对连接以便下次重输首帧重连） |
| 9 | `pair.unpair` | Phone → Relay/Bridge | WAN / LAN | `{}` | 用户在设置页主动解绑当前通道（WAN 与 LAN 各自独立解绑按钮） |
| 10 | `pair.unpaired` | Relay/Bridge → Phone | WAN / LAN | `{"ok"?:boolean, "reason"?:string}` | 对端解绑或被新设备顶替（Close `4004`），清空对应通道凭证并回到配对引导页 |
| 11 | `presence` | Relay → Phone | WAN | `{"peer":"bridge", "peerDeviceId":string, "online":boolean, "ts":number}` | 实时更新 `desktopOnline`；当 `online` 变为 `true` 时自动拉取配额、会话列表与模型目录 |
| 12 | `desktop_offline` | Relay → Phone | WAN | `{"reason":"bridge_offline", "requestType":string, "message":string}` | 桌面桥离线时手机发业务帧中继立即回执此帧；客户端置 `desktopOnline=false`、取消发送转圈并提示“桌面桥当前不在线” |
| 13 | `client.mode` | Phone → Bridge | WAN / LAN | `{"mode":"lan"\|"wan"}` | 鉴权成功后上报当前手机接入通道，供桌面控制台高亮显示 |
| 14 | `ping` | Phone → Relay/Bridge | WAN / LAN | `{}`（外层信封带 `"ts": clientNowMs`） | WAN 每 `25s`、LAN 每 `15s` 发送，及从后台切回前台时立即探活 |
| 15 | `pong` | Relay/Bridge → Phone | WAN / LAN | `{"clientTs":number, "serverTs"?:number, "peerOnline"?:boolean}` | 计算 `latencyMs = max(1, nowMs - clientTs)`；WAN 同步刷新 `desktopOnline = peerOnline` |

### 3.2 会话管理、消息收发、模型切换与新建项目帧（13 类）

| # | `type` | 方向 | `payload` 精确字段定义 | 说明 |
| :- | :--- | :--- | :--- | :--- |
| 16 | `session.list.get` | Phone → Bridge | `{}` | 主动刷新全量会话列表 |
| 17 | `session.list` | Bridge → Phone | `{"sessions": SessionSummary[], "cdpAvailable":boolean, "cdpNote"?:string, "ts":number}`<br>其中 `SessionSummary`：`{"id":string, "source":"antigravity"\|"codex"\|"dsh", "title":string, "project":string, "workspacePath":string, "preview":string, "status":"running"\|"waiting_approval"\|"done"\|"error", "stepCount":number, "subagentCount":number, "runningSubagentCount":number, "updatedAt":number, "currentModelId"?:string, "currentModelLabel"?:string}` | 支持 `antigravity`、`codex`、`dsh` 三大引擎来源展示与筛选 |
| 18 | `session.open` | Phone → Bridge | `{"sessionId":string, "source":"antigravity"\|"codex"\|"dsh"}` | 打开并订阅指定会话实时流 |
| 19 | `session.stream` | Bridge → Phone | 模式 A（`mode == "snapshot"`）：`{"ok"?:boolean, "mode":"snapshot", "session":SessionSummary & {"cdpAvailable"?:boolean}, "availableModels":ModelOption[], "messages":ChatMessage[], "subagents":Subagent[], "artifacts":ArtifactItem[], "ts":number, "error"?:string}`<br>模式 B（`mode == "live_tail"`）：`{"mode":"live_tail", "sessionId":string, "source":string, "liveMessage":ChatMessage}` | `ChatMessage`：`{"id","role":"user"\|"agent","text","thinkingSummary","toolSteps":string[],"status":"streaming"\|"done"\|"error","ts"}`；必须实现**乐观用户气泡 45s 防闪烁保护**与 **`pendingModelSwitch` 防旧快照回跳保护** |
| 20 | `session.close` | Phone → Bridge | `{}` | 退出会话详情页时取消桥端订阅（释放 Codex/DSH 写锁） |
| 21 | `model.list.get` | Phone → Bridge | `{"force":boolean}` | 拉取三大引擎可用模型目录 |
| 22 | `model.list` | Bridge → Phone | `{"ok":boolean, "antigravityModels":ModelOption[], "codexModels":ModelOption[], "dshModels"?:ModelOption[], "defaultAntigravityModelId":string}`<br>`ModelOption`：`{"modelId":string, "label":string, "source":string, "tag"?:string, "description"?:string, "remainingPercent"?:number\|null}` | 供会话内换模型弹窗与新建项目弹窗使用 |
| 23 | `session.model.set` | Phone → Bridge | `{"sessionId":string, "source":string, "modelId":string, "modelLabel":string}` | 切换指定会话任务模型 |
| 24 | `session.model.ack` | Bridge → Phone | `{"ok":boolean, "sessionId":string, "source":string, "currentModelId"?:string, "currentModelLabel"?:string, "error"?:string}` | 切换结果回执（3 秒自动消失顶部提示条） |
| 25 | `chat.send` | Phone → Bridge | `{"sessionId":string, "source":string, "text":string, "modelId"?:string}` | 发送聊天指令（支持可选发送前 PIN 门控） |
| 26 | `quick.command` | Phone → Bridge | `{"sessionId":string, "source":string, "commandKey":"continue"\|"start_plan"\|"report_progress", "text":string, "modelId"?:string}` | 底部快捷指令胶囊（继续 / 按计划开工 / 先汇报进度），回执复用 `chat.ack` |
| 27 | `chat.ack` | Bridge → Phone | 成功：`{"ok":true, "sessionId":string, "effectiveSessionId"?:string, "forked"?:boolean, "message"?:string\|null, "source":string, "sentText":string, "appliedModelId"?:string}`<br>失败：`{"ok":false, "sessionId":string, "source":string, "code"?:string\|null, "error":string, "rawError"?:string}` | 若 `forked == true` 且有 `message`（如桌面锁定自动无损续接），展示友好横幅；失败保留乐观气泡错误态并提示原因 |
| 28 | `project.create` & `project.create.ack` | 双向 | 请求：`{"projectName":string, "source":"antigravity"\|"codex"\|"dsh", "modelId"?:string, "modelLabel"?:string, "initialPrompt"?:string, "customRootDir"?:string}`<br>响应：`{"ok":boolean, "session"?:SessionSummary, "workspacePath"?:string, "projectName"?:string, "source"?:string, "error"?:string}` | 手机端校验非法文件名字符与 Windows 保留字，创建成功后自动跳转打开新会话 |

### 3.3 工作区配置、配额、实时指标、产物预览下载、分片上传与分级审批帧（8 组 / 14 类）

| # | `type` | 方向 | `payload` 精确字段定义 | 说明 |
| :- | :--- | :--- | :--- | :--- |
| 29 | `projects.config.get` / `projects.config.set` → `projects.config.data` | 双向 | `get`：`{}`；`set`：`{"projectsRootDir":string, "resetDefault"?:boolean}`<br>`data`：`{"ok":boolean, "updated"?:boolean, "projectsRootDir":string, "defaultDesktopDir":string, "message"?:string, "error"?:string}` | 设置页配置或一键恢复电脑新建项目默认根目录 |
| 30 | `quota.get` → `quota.data` | 双向 | `get`：`{"force":boolean}`<br>`data`：`{"available":boolean, "planName":string, "tierCode":string, "fetchedAt":number\|null, "fromCache":boolean, "isStale"?:boolean, "error"?:string, "gemini":QuotaGroup\|null, "claudeGpt":QuotaGroup\|null, "codexOpenAi":CodexQuota\|null, "dshQuota"?:DshQuota\|null}` | 完整展示 Codex (OpenAI 5h/7d + 重置券)、DSH (账户余额/赠金/安全门状态)、Antigravity (Gemini 5h/7d + Claude/GPT 5h/7d) 四卡片，超过 15 分钟显示陈旧数据黄条 |
| 31 | `metrics.get` → `metrics.data` | 双向 | `get`：`{"sessionId":string, "source":string}`<br>`data`：对齐 `SessionMetricsState` 全部 26 个字段（`ttftMs`, `decodeTps`, `e2eTps`, `outputTokens`, `thinkingTokens`, `responseTokens`, `contextUsed`, `contextMax`, `contextPct`, `cacheHitPct`, `estCostReply`, `estCostSession`, `pricingLabel` 等） | 会话详情页可折叠实时 TPS 速度、上下文进度条与公开 API 预估花费面板 |
| 32 | `artifact.get` / `file.download` → `artifact.data` / `artifact.chunk` | 双向 | `artifact.get`：`{"sessionId":string, "artifactId":string, "mode":"preview"\|"download"}`<br>`file.download`：`{"sessionId":string, "filePath":string}`<br>`artifact.data`（预览或错误）：`{"ok":boolean, "artifactId":string, "name"?:string, "kind"?:string, "mimeType"?:string, "textContent"?:string, "base64Data"?:string, "addLines"?:number, "delLines"?:number, "canDownload"?:boolean, "error"?:string}`<br>`artifact.chunk`（分片下载）：`{"ok":true, "transferId":string, "sessionId":string, "artifactId":string, "name":string, "mimeType":string, "sizeBytes":number, "chunkIndex":number, "totalChunks":number, "base64Chunk":string}` | 支持图片缩放平移查看、Markdown/代码/Diff 高亮预览、点击消息内 `file://` 链接直接分片下载并调用 iOS QuickLook / 系统分享保存至「文件」或「相册」 |
| 33 | `upload.chunk` + `upload.complete` → `upload.ack` | 双向 | `upload.chunk`：`{"uploadId":string, "sessionId":string, "source":string, "fileName":string, "mimeType":string, "chunkIndex":number, "totalChunks":number, "base64Chunk":string}`<br>`upload.complete`：`{"uploadId":string, "sessionId":string, "source":string, "deliverToChat":boolean, "promptText":string, "modelId"?:string}`<br>`upload.ack`：`{"ok":boolean, "uploadId":string, "sessionId"?:string, "source"?:string, "fileName"?:string, "savedPath"?:string, "deliveredToChat"?:boolean, "error"?:string}` | 支持选相册图片/拍照片或选任意文档分片上传（≤ 64 MB，`256 KB` 原始块切分），支持「发送给会话」与「仅存电脑」两种模式 |
| 34 | `event.notify` | Bridge → Phone | `{"notifyId":string, "seq"?:number, "category":"approval.pending"\|"task.done"\|"task.error", "title":string, "body":string, "sessionId":string, "source":string, "project":string, "riskLevel"?:"low"\|"high", "approvalId"?:string, "commandPreview"?:string, "ts":number}` | 严格按序去重（`notifyId` 持久化幂等表 + `task.done` 15s 防重），受全局通知开关、任务完成通知开关及勿扰时段（DND）控制 |
| 35 | `approval.list.get` → `approval.list` | 双向 | `get`：`{}`<br>`list`：`{"approvals": PendingApproval[]}`（含 `approvalId`, `sessionId`, `source`, `project`, `title`, `commandPreview`, `riskLevel`, `ts`/`createdAt`） | 首页与对应会话详情页同步展示待审批卡片与角标 |
| 36 | `approval.respond` → `approval.ack` | 双向 | `respond`：`{"approvalId":string, "sessionId":string, "decision":"approve"\|"reject", "pinVerified":boolean}`<br>`ack`：`{"ok":boolean, "approvalId":string, "sessionId"?:string, "decision"?:string, "executedVia"?:string, "code"?:string, "message"?:string}` | **安全铁律**：当 `riskLevel == "high"` 且 `decision == "approve"` 时，必须先在 App 内通过 **PIN 校验（或已设 PIN 前提下的 Face ID 校验）** 后才允许置 `pinVerified: true`；严禁未验身份伪造 `pinVerified: true`；桥端若返回 `code == "pin_required"` 立即弹出 PIN 验证窗重试。幂等要求：同一 `approvalId` 审批完成后立即从待办移除并记录本地已决集合，断线重连绝不重复提交已执行指令！ |
| — | `ack` / `protocol.error` | Bridge/Relay → Phone | `ack`：`{"ok":true, ...}`；`protocol.error`：`{"code":string, "message":string, ...}` | 通用确认与协议异常显式提示 |
| 37 | `approval.pending`（独立伴随帧） | Bridge → Phone | `{"approvalId":string, "sessionId":string, "source":string, "project":string, "title":string, "commandPreview":string, "riskLevel":"low"\|"high", "ts":number}` | 桥端 `notification-engine.mjs:346` 在发 `event.notify(approval.pending)` 后紧接着单发此顶层帧，客户端须解码并按 `approvalId` 幂等合并 |

### 3.4 双 Verifier 签字核定的 8 项线上精确字段与幂等实施校勘（必遵）

1. **`artifact.data` 下载标志位键名**：桥端 `session-service.mjs:418` 实发、安卓 `MonitorRepository.kt:1377` 实收的线上 JSON 键名为 **`"canDownloadFile"?: boolean`**（同时含可选 `"mode"`, `"sessionId"`, `"filePath"`, `"sizeBytes"`），Swift `CodingKeys` 必须映射 `"canDownloadFile"`（并向后兼容 `"canDownload"`）。
2. **`approval.list` 与 `approval.pending` 时间戳兼容**：`approval.list` 数组元素线上使用 **`"createdAt": number`**（无 `"ts"`），而 `approval.pending` / `event.notify` 使用 `"ts": number`；Swift `PendingApproval` 解码必须兼容 `ts ?? createdAt ?? nowMs`；缺失或未知 `riskLevel` 一律 **Fail-Closed 归为 `"high"`**。
3. **`quick.command` / `chat.ack` / `session.stream` 可选性与失败回滚**：
   - `quick.command` 出站兼容 `{"sessionId", "source", "commandKey", "modelId"?}`（`"text"` 为可选字段）；
   - `chat.ack` 报错时 `"source"` 可缺失，且收到 `ok == false` 时必须移除回滚对应本地乐观气泡（`local-*` / `quick-*`）并提示错误；
   - `session.stream` 报错时仅含 `{"ok":false, "error":string}`（`"mode"` 与 `"session"` 可缺失），解码须容错。
4. **WAN `client.mode` 发送时机与 `auth.ack` / `auth.error` 扩展值**：
   - WAN 收到 `hello.ack` 后仅当 **`paired == true && peerOnline == true`**（或收到 `presence.online == true`）时才发送 `client.mode {"mode":"wan"}`，防止桌面桥离线时触发中继返回 `desktop_offline`；
   - LAN `auth.ack` 额外包含 `"paired": true, "peerOnline": true`；`auth.error.code` 包含 `"unauthorized"` 及未知字符串兜底。
5. **`quota.data` / `metrics.data` / `event.notify` 稀疏包与强类型**：
   - `DshQuota` 的 `cnyBalance`、`usdBalance`、`bonusBalance` 线上类型严格为 **`String?`**（如 `"128.50"`、`"¥20.00"`），严禁定为 `Double?`；
   - `metrics.data` 在 `enabled == false` 时仅发稀疏包 `{"ok":true, "enabled":false, "sessionId", "source", "ts"}`，Swift 模型除 `enabled` 外其余 30+ 字段均须支持默认值或 Optional；
   - `event.notify.category` 除三类核心事件外还可能出现 `"assistant.persona"`（需未知枚举值兜底），非审批通知中 `riskLevel` / `approvalId` / `commandPreview` 可为显式 JSON `null`。
6. **默认配置精确对齐**：默认 `relayUrl` 对齐安卓 `SettingsStore.kt`（默认 `"wss://relay.example.com"`，输入框占位提示 `"wss://relay.example.com"`），修改 `relayUrl` 保存时清空 WAN `deviceToken`/`pairedBridgeId` 并**同步轮换新 `deviceId`**；默认勿扰时段为 `dndStart = "23:30"`、`dndEnd = "07:00"`；安卓 `RECEIVE_BOOT_COMPLETED` 开机自启一并纳入 P1/P2 平台受限说明。
7. **断线/杀后台/切网重连严禁重放非幂等写指令**：重连成功后**仅允许自动发送只读同步帧**（`ping`, `client.mode`, `quota.get`, `session.list.get`, `model.list.get`, `approval.list.get`, `projects.config.get`, 当前会话 `session.open` & `metrics.get`），**严禁自动重放 `approval.respond`、`chat.send`、`quick.command`、`project.create`、`upload.complete`**；结合 `seen_notify_ids`（500 条环形持久化）与 `resolved_approval_ids`（500 条环形持久化），彻底杜绝双通道离线队列冲刷导致重复通知或重复执行。

---

## 四、配置项与安全存储对齐表

| 配置项 | Android 存储方式 | iOS 存储位置与安全等级 | 默认值 |
| :--- | :--- | :--- | :--- |
| `deviceId` | DataStore `device_id` | **Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) + 内存缓存（重装可保持或按设置重置） | 随机 `UUID().uuidString.lowercased()` |
| `deviceToken`（外网凭证） | DataStore `device_token` | **Keychain**（64 位 hex，修改 `relayUrl` 或解绑时自动清除） | `""` |
| `pairedBridgeId`（外网桥 ID） | DataStore `paired_bridge_id` | **Keychain** | `""` |
| `lanToken`（内网凭证） | AndroidKeyStore AES-256-GCM | **Keychain**（与外网 `deviceToken` 完全独立键名） | `""` |
| `pinHash` + `pinSalt` | DataStore `pin_hash` / `pin_salt` | **Keychain**（16 字节 `SecRandomCopyBytes` hex 盐 + `SHA-256(saltHex + ":" + pin)`，与安卓哈希算法 100% 一致） | `""` |
| `biometricUnlockEnabled` | 无（iOS 专属增强） | `UserDefaults`（App Group `group.com.clawbridge.mobile`）—— **仅当 `hasPin == true` 时允许启用 Face ID / Touch ID 辅助审批** | `true`（有 PIN 后生效） |
| `relayUrl` / `trustSelfSigned` | DataStore | App Group `UserDefaults`（供主 App 与 ShareExtension / AppIntents 只读共享状态摘要） | `"wss://relay.example.com"` / `false` |
| `connectionMode` / `autoNetworkSwitch` | DataStore | App Group `UserDefaults` | `.wan` / `true` |
| `lanKnownIp` / `lanKnownPort` / `lanManualHost` / `lanBridgeName` | SharedPreferences | App Group `UserDefaults` | `""` / `18791` / `""` / `""` |
| `requirePinForSend` | DataStore | App Group `UserDefaults` | `false` |
| `notificationsEnabled` / `taskDoneNotifyEnabled` | DataStore | App Group `UserDefaults` | `true` / `true` |
| `dndEnabled` / `dndStart` / `dndEnd` | DataStore | App Group `UserDefaults` | `false` / `"23:00"` / `"07:30"` |
| `pinnedSessionIds` | DataStore `Set<String>` | App Group `UserDefaults` | `[]` |
| `projectsRootDir` | DataStore | App Group `UserDefaults` | `""`（桌面桥默认 Desktop） |
| `themeConfig`（深浅色 + 10 套预设 + 6 板块自定义 Hex） | DataStore | App Group `UserDefaults` | `Aurora Breeze` 深色默认 |
| 会话输入框草稿缓存 `draft_<sessionId>` | SharedPreferences + 内存 Map | 内存字典 + App Group `UserDefaults` / JSON 文件（退出会话/杀进程 `0ms` 恢复，发送成功清空，列表标 `[草稿]`） | 空 |
| 会话阅读位置记忆 `pos_<sessionId>` | SharedPreferences | `UserDefaults`（`index|offset|anchorMessageId`） | 滚至最新消息 |
| 会话详情秒开双层缓存 | LRU Memory + JSON Disk Cache | `NSCache`（最多 20 会话）+ `Caches/session_details/` JSON 磁盘缓存 | 空 |
| 通知幂等去重表 `seen_notify_ids` & 已决审批表 `resolved_approval_ids` | SharedPreferences | JSON 环形持久化（上限 500 条），**保证断线/杀后台重连冲刷离线队列时绝不重复弹窗、绝不重复执行已完成指令** | 空 |

---

## 五、功能与页面逐项对齐及 iOS 平台可行性评估矩阵

> 标注口径：
> - **原生可行**：iOS 原生 SDK 可 1:1 对齐实现，体验一致或更佳。
> - **需替代方案**：受 iOS 沙盒/后台机制限制无法照搬 Android 系统 API，必须采用 iOS 官方正规机制替代并单独验收（由模块 B / 模块 F 实现）。
> - **平台禁止**：iOS 系统安全模型明确禁止的能力，文档显式说明原因并提供合规替代操作，绝不静默跳过。

### 5.1 页面结构对齐清单（模块 E SwiftUI，1:1 对应安卓版）

1. **全局顶栏 + 双模式大尺寸切换栏（`ClawBridgeRootShell`）**：
   - App 标题 + 在线状态灯 + 套餐徽章（`ULTRA` / `PRO`）+ 一键日/夜切换 + 刷新重连按钮。
   - 高度 ≥ `56pt` 的「⚡ 内网直连 | 🌐 外网中继」分段大开关 + 物理网络状态条 + 「智能随网: 开/关」胶囊。
2. **Tab 1 — 首页看板（`HomeView`）**：
   - 连接状态主卡片（在线延迟 `ms`、未配对时内嵌 6 位配对码输入卡片、内网未发现电脑时内嵌手动 IP 直连与一键切外网卡片）。
   - 待审批快捷横幅 + 实时待审批操作卡片列表（低风险一键批准 / 高风险唤起 Face ID + PIN 弹窗）。
   - 配额同步时间与 `>15m` 陈旧黄条提示 + **Codex (OpenAI) 额度卡** + **DSH 桌面账户余额卡** + **Antigravity Gemini 5h/7d 卡** + **Claude/GPT 附赠池 5h/7d 卡**。
3. **Tab 2 — 会话中心（`SessionsView`）**：
   - 工作区目录栏 + 「新建项目」弹窗（选引擎 Antigravity / Codex / DSH、项目名合法性校验、选初始模型、首条指令）。
   - 即时搜索框 + `时间 | 项目` 视图分段切换 + 来源筛选胶囊（全部 / Antigravity / Codex / DSH）+ 状态筛选胶囊（全部 / 进行中 / 待确认 / 已完成）。
   - 紧凑会话行（来源徽章、置顶图钉、标题、模型标签、橙色 `[草稿]` 提示或最新预览、相对时间、进行中脉冲绿点、长按/左滑置顶菜单）。
4. **全屏二级页 — 会话详情页（`SessionDetailView`）**：
   - 顶栏（返回、标题、当前模型胶囊点击唤起换模型弹窗、日/夜切换、手动刷新）+ 3 秒自动消失状态横幅。
   - 三子标签切换：`对话 (N)` | `子代理 (N)` | `产物/变更 (N)`。
   - 对话流：用户气泡、AI Markdown 代码块/可展开思考摘要/工具执行步骤卡片、点击 `file://` 路径下载、长按自由复制全文或片段、悬浮「回到底部」按钮、阅读位置自动恢复。
   - 底部可折叠 **实时速度与花费预估面板**（TTFT、解码 TPS、端到端 TPS、缓存命中率、上下文进度条、本会话累计预估美元花费）。
   - 底部输入栏：离线禁用提示、待发图片/文件预览条（「仅存电脑」或随消息发送）、快捷指令横向胶囊（发图片、传文件、继续、按计划开工、先汇报进度）、多行草稿持久化输入框、圆形发送按钮。
5. **Tab 3 — 设置与安全中心（`SettingsView`）**：
   - 外网 WSS 中继地址配置（裸 IPv4 自动识别 + 信任自签 TLS 开关 + 保存并重连 + 解绑外网）与内网直连管理（已知/手动 IP + 解绑内网）。
   - 智能随网自动切换开关、新建项目默认电脑工作区目录配置。
   - **安全审批中心**：设置/修改 4–6 位安全 PIN、**开启/关闭 Face ID / Touch ID 快捷审批（仅设 PIN 后可用）**、发送指令前强制输 PIN 开关、查看最近本地脱敏诊断日志与一键导出日志。
   - 通知与勿扰时段设置（总开关、任务完成通知开关、DND 起止时间）。
   - 个性化主题中心（深/浅色切换、10 套精选预设、6 大界面板块 2D HSV 画布 + Hex 自由取色器 + 对比度保护）。
   - **iOS 平台能力与后台说明专区**（替代安卓的电池白名单/小米自启动入口，提供 Siri 快捷指令引导、通知权限状态、本地网络权限状态与平台受限项透明说明）。

### 5.2 平台受限项与 iOS 替代方案逐项核定表（模块 B & 模块 F 重点落实）

| 序号 | 安卓版原有功能 / 机制 | iOS 可行性分级 | iOS 平台受限原因 | iOS 正规替代实现方案（必须实现并验收） |
| :- | :--- | :--- | :--- | :--- |
| P1 | `RelayForegroundService` 常驻前台服务持续维持后台长连接数小时不断 | **需替代方案** | iOS 禁止普通工具类 App 无故常驻无限后台 Socket（滥用无声音乐/定位保活违反 App Store 审核指南 2.5.4） | 1) **退后台短时续命**：进入 `.background` 时申请 `UIApplication.beginBackgroundTask`（约 25~30s 优雅收尾窗口），确保正在发送的分片上传/审批回执完整送达后再安全挂起；<br>2) **系统级后台刷新拉取**：注册 `BGAppRefreshTask`（`com.clawbridge.mobile.refresh`）与 `BGProcessingTask`（`com.clawbridge.mobile.sync`），唤醒时短暂重连拉取中继 `offlineQueue`（最多 200 条 FIFO 缓冲）并投递本地 `UNUserNotification`；<br>3) **回到前台 `<100ms` 零感秒连恢复**：监听 `ScenePhase == .active` + `UIApplication.willEnterForegroundNotification`，立即触发半开僵死连接探活与极速重连，自动拉取 `quota.get` + `session.list.get` + `approval.list.get` 及当前打开会话 `session.open` 快照，配合请求幂等表确保**绝不重复执行已完成指令**。（若用户自建 APNs 推送网关，预留标准 `didReceiveRemoteNotification` 钩子扩展点） |
| P2 | `AlarmManager.setExactAndAllowWhileIdle` 每 3.5 分钟精确 Doze 唤醒 | **平台禁止 → 需替代方案** | iOS 无精确分钟级后台闹钟唤醒第三方网络进程的 API | 由上述 **`BGTaskScheduler` 后台刷新 + 中继服务端 200 条离线事件 FIFO 持久化队列 + 切回前台即时全量同步** 组合替代，并在设置页明确标注后台静默期间的推送机制说明 |
| P3 | 锁屏通知栏「批准（低风险）」通过 `BroadcastReceiver` 后台静默直接发包执行 | **需替代方案** | iOS 本地通知无常驻后台 Socket 时点击普通按钮需唤醒扩展或前台委托 | 注册 `UNNotificationCategory`（`CLAWBRIDGE_APPROVAL_LOW` / `CLAWBRIDGE_APPROVAL_HIGH`）：<br>- **低风险**：提供 `UNNotificationAction(identifier: "APPROVE_LOW", options: [])`（后台短暂唤醒 `UNUserNotificationCenterDelegate` 建连发送 `approval.respond(pinVerified: false)` 并在完成后结束任务）与 `REJECT_OPEN`（`.foreground` 进 App 确认）；<br>- **高风险**：提供 `APPROVE_HIGH` 与 `REJECT_HIGH`（均强制 `.foreground` + `.authenticationRequired` 打开 App 弹出 **Face ID / PIN 审批弹窗**，严禁通知栏免 PIN 直接放行！） |
| P4 | 系统相册 / 文件管理器选文件分享与跨 App 发送到会话 | **原生可行 + iOS 增强替代** | iOS 沙盒隔离外部目录，不支持直接遍历系统任意路径 | 1) App 内原生集成 `PhotosPicker`（选图）与 `.fileImporter`（选 iCloud Drive / 本地「文件」App 任意文档，使用 `startAccessingSecurityScopedResource()` 读取分片上传）；<br>2) **新增 `ClawBridgeShareExtension`（系统分享扩展）**：在系统相册、Safari、备忘录、文件 App 点「分享 → 发送到 ClawBridge」，通过 App Group 队列暂存并唤起/投递至指定桌面会话！ |
| P5 | 下载 `.apk` 后调起 `ACTION_MANAGE_UNKNOWN_APP_SOURCES` 应用内直接安装应用 | **平台禁止** | iOS 系统严禁第三方 App 下载并安装可执行包（`.ipa` / `.apk`） | **明确标注平台禁止安装可执行包**：下载任意产物（含 `.apk`、`.zip`、`.pdf`、图片、代码文件）完全保留并保存到沙盒后，原生调用 **`QLPreviewController`（QuickLook 原生预览 PDF/Office/图片/代码）** 与 **`UIActivityViewController`（系统分享面板：一键“存储到「文件」”、AirDrop 传给 Mac/安卓设备或用其他 App 打开）** |
| P6 | 设置页一键跳转「忽略电池优化白名单」与「小米 HyperOS 自启动管理」 | **平台禁止 → 需替代方案** | iOS 无电池优化白名单与厂商自启动设置页 | 替换为 **「iOS 权限与快捷指令中心」**：实时检测并展示「通知权限状态」「本地网络（LAN 发现）权限状态」「Face ID 权限状态」，提供一键跳转 `UIApplication.openSettingsURLString`，并内置 **Siri / 快捷指令（`AppIntents`）**：支持「查询 ClawBridge 剩余配额」「查看待审批操作」「向最近会话发送“继续/汇报进度”」3 个系统级快捷指令（可在锁屏小组件、操作按钮 Action Button 或负一屏一键触发） |
| P7 | `WifiManager.WifiLock` + `MulticastLock` 组播锁 | **需替代方案** | iOS 由系统自动管理 Wi-Fi 节能，广播/组播受 Local Network 权限管控 | 前台使用 `NWConnection` 绑定 `.wifi` / `.wiredEthernet` 接口直连已知 IP（免组播权限即可直连！）+ UDP 子网广播发现（配 `NSLocalNetworkUsageDescription`），权限被拒时自动引导手动输入电脑局域网 IP |

---

## 六、模块边界划分（严格防文件冲突）

所有 iOS 工程代码统一置于仓库 `ios/` 目录下，采用模块化 Swift Package + Xcode 工程分层，**6 名开发成员各自独占目录，严禁跨目录改写他人文件**：

| 成员代号 | 负责模块 | 独占可写目录 / 文件 | 上下游接口契约 |
| :--- | :--- | :--- | :--- |
| **`mod-a-proto`** | A 协议层与共享测试向量 | `ios/Sources/ClawBridgeProtocol/`<br>`ios/Tests/ClawBridgeProtocolTests/`<br>`ios/TestVectors/` | 定义 `RelayEnvelope`、全部 36 类消息请求/响应 Codable 模型、URL 规范化纯函数，并产出与安卓/桥端共用的 `protocol_v1_vectors.json` 黄金测试向量集 |
| **`mod-b-net`** | B 网络、双模中继与 iOS 后台恢复 | `ios/Sources/ClawBridgeNet/`<br>`ios/Tests/ClawBridgeNetTests/` | 实现 `ConnectionTransportProtocol`、`WANRelayTransport`（WSS + 自签 TLS + 退避重连 + 25s 心跳）、`LANDirectTransport`（`/healthz` + UDP `18792` + Wi-Fi 接口绑定 + 15s 心跳）、`NetworkPathObserver`（智能随网状态机）、`DualModeConnectionCoordinator` 及挂起/断网/切网重连状态恢复与请求去重器 |
| **`mod-c-core`** | C 核心业务状态仓库 | `ios/Sources/ClawBridgeCore/`<br>`ios/Tests/ClawBridgeCoreTests/` | 实现 `MonitorStore`（配额四引擎聚合、会话列表搜索/分组/筛选/置顶、会话详情流合并 + 乐观气泡保护 + 模型防回跳、双层秒开缓存、草稿与阅读位置持久化、TPS/花费指标、产物预览与 256KB 分片上传下载、新建项目校验） |
| **`mod-d-sec`** | D 审批、PIN、Face ID 与脱敏日志 | `ios/Sources/ClawBridgeSecurity/`<br>`ios/Tests/ClawBridgeSecurityTests/` | 实现 `KeychainVault`、`PinSecurityManager`（与安卓同构 `SHA-256(saltHex:pin)` 强制底线）、`BiometricAuthService`（`LocalAuthentication` Face ID / Touch ID，严格校验 `hasPin` 前置条件与失败回退 PIN）、`ApprovalCoordinator`（待办队列、已决幂等防重表、敏感操作二次确认策略）、`SanitizedLogger`（自动抹除 64 位 hex token 与敏感字段） |
| **`mod-e-ui`** | E SwiftUI 原生全量界面与主题 | `ios/Sources/ClawBridgeUI/`<br>`ios/App/`<br>`ios/Package.swift` & `ios/project.yml` | 按 5.1 清单 1:1 实现全部 SwiftUI 页面、深浅色与 10 套预设 + 2D HSV 画布取色器、PIN + Face ID 交互弹窗、Markdown/Diff/图片产物预览器，集成 A/B/C/D/F 各模块为完整 iOS App |
| **`mod-f-ext`** | F iOS 平台替代项与扩展 | `ios/Sources/ClawBridgePlatform/`<br>`ios/Extensions/`<br>`ios/Tests/ClawBridgePlatformTests/`<br>`docs/IOS_PLATFORM_ALTERNATIVES.md` | 实现 `BGTaskManager`（`BGAppRefreshTask` + `BGProcessingTask` + `beginBackgroundTask`）、`NotificationBridge`（`UNNotificationCategory` 高低风险分级交互动作 + 15s 防重 + DND）、`ClawBridgeAppIntents`（Siri 快捷指令）、`ClawBridgeShareExtension`（跨应用分享发图/传文件）、`QuickLookAndShareExporter`，并维护详尽《iOS 平台受限项与替代方案验收报告》 |
| **`verifier-proto`** | 独立验收员 1（协议兼容） | 只读审查 + `ios/Verification/ProtoAudit/` | 核对本对齐表签字；编写独立跨端向量校验器，逐条验证 `protocol_v1_vectors.json` 在安卓/桥端规则与 iOS 模型编解码上 100% 一致，审查全仓 Swift 语法、类型一致性与零协议越界 |
| **`verifier-e2e`** | 独立验收员 2（全流程联调回归） | 只读审查 + `ios/Verification/E2EHarness/` | 核对本对齐表签字；搭建完全隔离的**小号测试桥 + 小号 iOS 协议端**，连接**真实阿里云中继**（只读不碰大号！）走完配对→配额→会话→发消息→文件上传下载→**高风险审批（无 PIN 被拒 `pin_required` → 完成 PIN 校验放行 → 执行回执）**→**杀后台/断网/切网三大恢复场景不重复执行已完成指令**全套实测回归 |
