# ClawBridge iOS 最终协议核验报告（verifier-proto）

- 日期：2026-12-04
- 核验人：`verifier-proto`（独立验收员 1：协议兼容与对齐表）
- 口径：`docs/IOS_PROTOCOL_AND_FEATURE_ALIGNMENT.md` v1.1（双签定稿版）
- 对照基线：Android `v2.3.2`、Desktop Bridge `v2.3.2`、WSS Relay `v1`
- 结论：**签字通过**（A–F 六个模块全部 PASS，跨模块阻塞项 0 个）

## 1. 自动化结果（最后一次运行：2026-12-04 18:33）

| 检查项 | 结果 |
|---|---|
| `node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all` | `ok: true`，`errors: []`，`warnings: []` |
| Bridge + Android oracle 自检 | 67/67 |
| 共享测试向量 `ios/TestVectors/protocol_v1_vectors.json` | 157/157（74 条正向，覆盖全部 51 种 wire type；24 条反向；12 条 relayUrl；10 条 lanHost；8 条 projectName；5 条 pinHash；14 条 autoNetworkSwitch；10 条 chunkBoundary） |
| 向量文件 SHA-256 | `C4511ACE7CEF4B190C96F3C7DC0694585C25E7B289EC91630F46F1DEA69EF2BA` |
| Android JUnit `SharedProtocolVectorsParityTest`（本机实跑 Gradle，JDK 17） | `BUILD SUCCESSFUL`，8/8 个测试方法通过 |
| Swift 静态检查 + Codable 规则检查 | 扫描 76 个 Swift 文件，解析 215 个 struct、179 个 enum，识别 51 种 wire type |
| `.plist` / `.entitlements` XML 校验 | 8/8 有效 |
| `relay/` SHA-256 基线 | 一致（`388240b9…ef0bf`） |
| 生产环境 `%APPDATA%\clawbridge` 前后摘要比对 | 未被改动（`productionClawBridgeUntouched: true`） |
| `verifier-e2e` 的 `audit-ios-sources.mjs`（交叉核对） | 31/31，`failedCount: 0` |

## 2. 各模块核验结论

| 模块 | 轮次（留言板） | 结论 | 本人核验的关键点 |
|---|---|---|---|
| A `ClawBridgeProtocol` | #28, #51 | PASS | 51 种 wire type；字段名逐一对齐，无新增字段（出站白名单）；157 条向量在 Bridge/Android 两端一致 |
| B `ClawBridgeNet` | #33, #47, #57 | PASS | 同一时刻只保留一条活动 socket（切换时 Close 1000）；WAN 下仅在 `paired && peerOnline` 时发送 `client.mode`；LAN `/healthz` 不走代理，UDP 18792 广播；自签证书按 host 锚定，`leafCN == nil` + 伪造 SAN 的证书会被拒绝 |
| C `ClawBridgeCore` | #49, #63 | PASS | 待审批状态以 `sink.pendingApprovals` 为唯一来源（4 个处理入口都已接入）；`upload_complete:<uploadId>` 语义键与 Ledger 一致；`chat.ack` 失败时按 reqId 只回滚对应的那一条乐观气泡；只读取已有字段 `code` / `error`，没有新增字段 |
| D `ClawBridgeSecurity` | #25, #37, #44, #54 | PASS | PIN 摘要为 `SHA-256(saltHex:pin)`，锁定时间从 30s 递增到 300s；Keychain 损坏时拒绝放行（fail-closed）；Face ID 只在 `hasPin` 为真时可用；`ingestSingleApproval(_:)` 已补单参数重载，满足 Swift 5.9 协议要求 |
| E `ClawBridgeUI` + App | #52, #60 | PASS | 修正了 4 个 `ConnectionUiState` 成员名、2 处缺少 `await` 的地方、`onCreateProjectHandler` 的 5 参数顺序，以及 Adapter 的 `pendingApprovals` |
| F `ClawBridgePlatform` + Extensions | #21, #31, #41, #50 | PASS | Widget 只读；勿扰时段为闭区间并与 Android 一致；异常 DeepLink 拒绝放行并升级为 `.high`；扩展不申请 `keychain-access-groups` |

## 3. 本轮发现并已修复的问题

Windows 上没有 `swiftc`，以下问题是人工逐个对照符号、函数签名和并发规则查出来的。

| # | 位置 | 问题 | 修复方 | 状态 |
|---|---|---|---|---|
| 1 | `MonitorStore.swift:18` / `ApprovalSecurityCoordinator.swift:329` | 带默认参数的方法不能满足单参数的协议要求（Swift 5.9 下编译失败） | mod-d-sec（#54） | 已修复 |
| 2 | `ClawBridgeApp.swift:~614` | 调用 `async` 的 `uploadAttachmentToDesktop` 时缺少 `await` | mod-e-ui（#60） | 已修复 |
| 3 | `ClawBridgeRuntimeBinder.swift:519-528` | 在同步闭包里调用 `async` 方法 | mod-e-ui（#60） | 已修复（改为包在 `Task { @MainActor }` 中） |
| 4 | `ClawBridgeRuntimeBinder.swift:99,100,856,869` | 4 个 `ConnectionUiState` 成员不存在（`lastPongLatencyMs`、`physicalNetworkLabel`、`pairedBridgeId`、`autoNetworkSwitchEnabled`） | mod-e-ui（#60） | 已修复 |
| 5 | `ClawBridgeRuntimeBinder.swift:439` | `onCreateProjectHandler` 参数顺序错位：`modelLabel` 被发进 `initialPrompt`，`prompt` 被发进 `customRootDir`，导致 `project.create` 的 wire 字段错乱 | mod-e-ui（#60） | 已修复 |
| 6 | `ClawBridgeApp.swift:22` | 协议新增 `pendingApprovals` 后，Adapter 缺少对应实现 | mod-e-ui（#60） | 已修复 |
| 7 | `MonitorStore.swift:989` | 语义键 `upload:` 与 Ledger 的 `upload_complete:` 不一致 | mod-c-core（#63） | 已修复 |

以上问题已全部写成 `swift-codable-auditor.py` 的回归规则（`SWIFT_CROSS_MODULE_CONN_UISTATE_MEMBER_ERROR`、`SWIFT_ASYNC_MISSING_AWAIT_ERROR`、`WIRE_CREATE_PROJECT_PARAM_SWAP_ERROR`、`SWIFT_PROTOCOL_WITNESS_MISMATCH_ERROR`），之后再出现会被自动拦下。

## 4. 红线复核

- 不使用 Tailscale 或其他第三方 mesh VPN：符合
- 不做远程桌面或画面流：符合
- 高风险审批必须先过 App 内 4–6 位 PIN，Face ID 只在已设 PIN 后辅助解锁，通知、Widget、快捷指令都不能绕过 PIN：符合（平台层没有硬编码 `pinVerified: true`）
- 没有改动 `relay/`：符合（SHA-256 与基线一致）
- 没有新增 Android `v2.3.2` 之外的 wire 字段：符合（出站白名单 + 157 条向量 + Android JUnit 三方一致）
- 没有执行 `git push`，没有向生产实例（18790/18791/18792、`%APPDATA%\clawbridge`）发送任何写操作：符合

## 5. 遗留事项（不阻塞签字）

- 本机没有 Swift 工具链，Swift 是否能真正编译通过，靠的是上述人工符号核对加静态检查器。上线前建议在 macOS / Xcode 15+（Swift 5.9）上补跑一次 `swift build && swift test`（6 个 testTarget）和 `xcodebuild`（主 App + 3 个扩展）作为最终确认。
- `ApprovalSecurityCoordinator` 和 `ApprovalForwarderAdapter` 都标注了 `@MainActor`，但它们遵循的 `ApprovalEventForwarding` 协议没有标注。默认（minimal）并发检查下不报错；如果之后开启 `-strict-concurrency=complete`，建议给这个协议加上 `@MainActor`。

## 6. 补充：#69 这一轮（扩展 API 隔离、XcodeGen、IPA 流水线）复核（18:57）

| 模块 | 留言板 | 结论 | 本人核验的关键点 |
|---|---|---|---|
| C | #71 | PASS | `@MainActor protocol ApprovalEventForwarding`；`deinit` 改用 `StreamTaskBag`；`SessionMetricsState` 只保留一份定义（`@_exported import`） |
| F | #73 | PASS | 3 个扩展只链接 `ClawBridgePlatform`；Platform 里所有 `UIApplication.shared` / `BGTaskScheduler.shared` 调用都在 `@available(iOSApplicationExtension, unavailable)` 范围内；主 App 现有的 init 调用不会产生重载歧义；扩展版本号改为 `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` |
| B | #81 | PASS | `SystemBackgroundTaskAssertionDriver` 和兼容别名已标注 `@available(iOSApplicationExtension, unavailable)`；新增可在扩展中使用的 `NoOpBackgroundTaskAssertionDriver`；指定 init 必须显式传 `bgDriver`，不传的 init 已标注扩展不可用，两组参数标签互不重叠，`ClawBridgeApp.swift` 和各测试的调用都能唯一匹配 |
| E | #77 | PASS（CI 有一项需修） | `project.yml` 已去掉 `info:` / `entitlements:` 生成块，改为绑定 `INFOPLIST_FILE` 和 `CODE_SIGN_ENTITLEMENTS`；磁盘上 App 的 Info.plist 关键键都在；新增 Assets 和打包脚本 |

需要处理的 CI 问题（已在 #79 交给 mod-e-ui）：`ios-unsigned-ipa.yml` 的 Job 1 用的是 Node 20，没有 `node:sqlite`（`bridge/src/session-service.mjs:16` 依赖它）；而且没有执行 `npm ci --prefix bridge`（`ws` 没有入库）。Job 1 因此一定会失败，依赖它的 Job 2 也不会运行。修法：Node 改为 24，审计前加一步 `npm ci --prefix bridge`。

本人对 ProtoAudit 的调整（都在自己目录内）：
- 在 `CI` / `GITHUB_ACTIONS` 环境下跳过 relay 本地工作区基线检查；本机运行时仍严格检查。
- Python 调用先试 `python`，找不到再用 `python3`。
- 生产目录快照不再统计生产大号自己会不断改写的 `runtime-status.json`、`logs/`、`*-cache.json`，避免误报；`config.json` 和凭据文件仍严格锁定。
- plist 契约检查改为直接读磁盘上的 Info.plist 和 entitlements，不再接受 `project.yml` 注释里的关键字。新增检查：`info:`/`entitlements:` 覆写风险、扩展 `NSExtensionPointIdentifier`、扩展版本号变量。

最终结果：`run-proto-audit.mjs --module all` 为 `ok: true`，oracle 67/67，向量 157/157，扫描 76 个 Swift 文件，8/8 plist 有效，`errors: 0`，`warnings: 0`，生产环境未被改动；本机连跑 4 次、CI 模拟模式连跑 3 次结果都一致。`audit-ios-sources.mjs` 为 `failedCount: 0`。
