# ClawBridge iOS 安全架构、分级审批与脱敏治理验收专章

> **归属模块**：模块 D（`ClawBridgeSecurity`）  
> **对标契约**：`docs/IOS_PROTOCOL_AND_FEATURE_ALIGNMENT.md`（v1.1 双签核准定稿版）  
> **源码目录**：`ios/Sources/ClawBridgeSecurity/`  
> **单测目录**：`ios/Tests/ClawBridgeSecurityTests/`  
> **协议铁律**：**零新增/删改任何线上协议字段**（线上 `approval.respond` 严格保持 `{"approvalId","sessionId","decision","pinVerified"}` 4 个标准字段），所有生物识别开关、面容/指纹库域状态摘要、防爆破冷却与本地诊断日志均 100% 封装于客户端本地安全层。

---

## 一、核心安全铁律总览（Non-Negotiable Iron Laws）

1. **4–6 位数字安全 PIN 是绝对底线**：
   - 哈希算法与 Android `SettingsStore.hashPin` 100% 字节级一致：16 字节 CSPRNG 随机盐转 32 位小写 hex，计算 `SHA-256(UTF8(saltHex + ":" + pin))` 输出 64 位小写 hex，并采用常量时间（Constant-Time XOR）比对防止计时侧信道分析。
2. **Face ID / Touch ID 仅作有 PIN 后的辅助解锁加速**：
   - `BiometricAuthService` 仅调用 `LAPolicy.deviceOwnerAuthenticationWithBiometrics`（严禁退化为系统锁屏密码 `deviceOwnerAuthentication`）。
   - 在调用 `LAContext` **之前与异步唤醒之后**执行双重硬编码断言 `guard pinManager.hasPin else { return .requiresPinSetupFirst }`；未配置 PIN 或 PIN 存储损坏时，生物识别入口在逻辑层与 UI 层被双重硬阻断。
   - 生物识别取消、不匹配、尝试超限锁定（`biometryLockout`）或不可用时，弹窗**绝不关闭或静默放行**，一律原地无缝切换至 4–6 位安全 PIN 键盘（`.awaitingPinEntry`）。
3. **编译期杜绝伪造 `pinVerified: true`**：
   - `SecurityVerificationReceipt` 采用模块内部构造器（`internal init`），外部模块（`ClawBridgeUI`、`ClawBridgePlatform`、扩展进程）在编译期无法自行实例化。
   - 每张凭证携带毫秒级有效期 `expiresAtMs`（`nowMs < expiresAtMs` 有效，`nowMs >= expiresAtMs` 失效）及一次性消费防重集合 `consumedReceiptIds`，严防旧凭证重放。
4. **客户端零风险降级与粘性高风险锁**：
   - 桌面桥 `notification-engine.mjs` 硬编码风险分类；iOS 端对缺失、未知或空白命令预览一律 **Fail-Closed 判定为 `.high`**，并通过 `observedHighRiskLookup` 实现全通道粘性锁定——同一 `approvalId` 一旦被观测为 `.high`，后续任何伴随帧、列表快照、通知参数或后台动作均无法将其降级为 `.low`。

---

## 二、安全审批与门控状态机（`ApprovalSecurityCoordinator`）

```mermaid
stateDiagram-v2
    [*] --> QueueIngest: approval.list / approval.pending / event.notify
    QueueIngest --> DroppedIdempotent: in resolvedApprovalIds(<=500) or inFlight or nowMs >= expiresAtMs
    QueueIngest --> PendingQueue: Fail-Closed Risk + Sticky High-Risk Lock

    PendingQueue --> DirectLowApprove: Approve (.low)
    DirectLowApprove --> InFlight: send approval.respond(pinVerified=false)

    PendingQueue --> SecondaryRejectConfirm: Reject (hasPin==false & !corrupted)
    SecondaryRejectConfirm --> InFlight: User confirms -> send(decision=reject, pinVerified=false)

    PendingQueue --> SecurityGate: Approve(.high) / Reject(hasPin or corrupted) / PreSend(requirePinForSend)
    SecurityGate --> SetupPinRequired: hasPin == false or isPinStoreCorrupted
    SetupPinRequired --> MintReceipt: Setup/Recover 4-6 digit PIN
    SecurityGate --> LockedOutCountdown: remainingLockoutSeconds > 0
    SecurityGate --> AwaitingPinEntry: Biometrics disabled / unavailable / domainState changed
    SecurityGate --> AwaitingBiometricOrPin: hasPin == true & domainState intact
    AwaitingBiometricOrPin --> MintReceipt: Face ID / Touch ID succeeded (post-await hasPin & domainState verified)
    AwaitingBiometricOrPin --> AwaitingPinEntry: Cancel / Fail / Lockout / Enrollment Changed
    AwaitingPinEntry --> MintReceipt: Valid 4-6 digit PIN (rebinds domainState & resets failures)
    AwaitingPinEntry --> LockedOutCountdown: >=5 consecutive wrong PINs (30s->60s->120s->240s->300s)

    MintReceipt --> InFlight: Single-use fresh Receipt -> send(pinVerified=true)
    InFlight --> SettledResolved: approval.ack(ok=true) or removed in reconnect approval.list
    InFlight --> SecurityGate: approval.ack(ok=false, code="pin_required") -> force .high & auto re-open PIN gate
    InFlight --> PendingQueue: desktop_offline -> restore card without auto-replay
```

### 关键边界行为规范
- **毫秒级过期拦截（`expiresAtMs`）**：当 `nowMs == expiresAtMs - 1` 时允许签发与发送；一旦 `nowMs >= expiresAtMs`（含用户在弹窗打开期间跨过过期点后提交 PIN），立即本地拦截、清理过期卡片并提示错误，**严格保证 0 帧 `approval.respond` 发往网络**。
- **断线/杀后台/切网重连零重放**：`inFlightApprovalIds` 仅驻留当前会话内存，杀后台或断网重连后**绝不自动重放 `approval.respond`**；重连收到桥端权威 `approval.list` 时，若原在途 `approvalId` 已不在桥端待办列表，则自动对账归档入 `resolved_approval_ids.json`（500 条环形持久化）。
- **桥端 `pin_required` 自动重弹**：若收到 `approval.ack { ok: false, code: "pin_required" }`，严禁写入 `resolved_approval_ids`，立即将该项锁定为 `.high` 并拉起 `ActiveSecurityPrompt(forcedByBridgePinRequired: true)` 引导用户完成 PIN 校验重试。

---

## 三、PIN 防爆破渐进冷却与 Keychain 损坏自愈策略

### 3.1 渐进式防爆破冷却阶梯（持久化于 Keychain `pin.lockout_state`）

| 连续错误次数 | 返回状态 | 强制冷却时长 | 防绕过机制 |
| :---: | :--- | :---: | :--- |
| 第 1 ~ 4 次 | `.invalidPin(remainingBeforeCooldown: 4..1)` | `0s`（立即可重试） | 计数实时写入 Keychain |
| 第 5 次 | `.lockedOut(remainingSeconds: 30)` | `30s` | 杀后台重启后按 `cooldownUntilMs - nowMs` 继续锁定 |
| 第 6 次 | `.lockedOut(remainingSeconds: 60)` | `60s` | 冷却期内即使输入正确 PIN 亦拒绝校验 |
| 第 7 次 | `.lockedOut(remainingSeconds: 120)` | `120s` | 同上 |
| 第 8 次 | `.lockedOut(remainingSeconds: 240)` | `240s` | 同上 |
| 第 9 次及以上 | `.lockedOut(remainingSeconds: 300)` | `300s`（5 分钟封顶） | 冷却期满且输对一次合法 PIN 后计数归零 |

### 3.2 Keychain 载荷字节损坏安全拒绝与自愈（Zero-Bypass on Corruption）

- **PIN 记录完整性三态检测（`KeychainVault.inspectPinRecordIntegrity()`）**：
  - `.unconfigured`：`pin.hash` 与 `pin.salt` 均为空。
  - `.valid`：`pin.hash` 严格为 64 位小写 hex 且 `pin.salt` 严格为 32 位小写 hex。
  - `.corrupted`：任一字段缺失（半写状态）、长度不符、含非 hex 损坏字节、或 Keychain 底层返回读取异常（如 `OSStatus` 错误）。
- **损坏态安全拒绝保证**：
  - `verifyPin(_:)` 立即返回 `.corruptedStorage`（绝不退化为免 PIN 放行）；
  - `BiometricAuthService` 立即硬阻断生物识别（返回 `.requiresPinSetupFirst`）；
  - 普通 `setupInitialPin(_:)` 抛出 `.corruptedPinStoreRequiresReset` 防止静默覆盖；必须走显式恢复流程 `recoverCorruptedPinStoreBySettingNewPin(_:)` 重新设置合法 4–6 位新 PIN 并清空旧生物识别信任摘要后方可恢复。
- **冷却记录损坏保护**：若 `pin.lockout_state` 存在非空损坏 JSON 或读取异常，立即 **Fail-Closed 锁定最大 `300s` 冷却**并自动覆写修复结构，杜绝通过破坏存储绕过防爆破限制。

---

## 四、Face ID / Touch ID `evaluatedPolicyDomainState` 面容/指纹库防篡改机制

1. **首次信任基线锁定**：在 `hasPin == true` 前提下首次启用/调用生物识别时，`SystemBiometricContext` 提取 `LAContext.evaluatedPolicyDomainState` 的原始字节并计算 64 位 `SHA-256` 摘要存入 Keychain（`biometric.domain_state_sha256`）。
2. **变更检测与跨重启持久化锁死**：每次评估前后比对当前系统 `domainStateDigestHex` 与 Keychain 基线摘要；若系统新增了他人面容或更改了指纹导致摘要不一致，立即在 Keychain 写入 `biometric.rebind_requires_pin = "1"` 并返回 `.fallbackToPin(.biometryEnrollmentChanged)`（不调用 `evaluatePolicy`，杀进程重启亦不可清除）。
3. **强制重输 PIN 恢复信任**：`rebindCurrentBiometricDomainState(using: receipt)` **硬性要求 `receipt.method == .pinVerified || .initialPinSetup`**（严禁使用生物识别凭证自解锁）；仅当用户重新输入正确 4–6 位 PIN 后，才将最新 `domainStateDigestHex` 更新为信任基线并恢复 Face ID 快捷审批。

---

## 五、主 App 与三大系统扩展的存储隔离边界矩阵

| 数据资产 | 存储介质与键名 / 路径 | 可访问进程边界 | 安全与同步策略 |
| :--- | :--- | :--- | :--- |
| `deviceId` | Keychain `device.id` | 主 App（`ThisDeviceOnly`） | 修改 `relayUrl` 时随 `clearWanPairing(rotateDeviceId: true)` 轮换 |
| 外网凭证 `deviceToken` + `pairedBridgeId` | Keychain `wan.device_token` / `wan.paired_bridge_id` | 主 App（`AfterFirstUnlockThisDeviceOnly`） | 与内网 `lanToken` 物理隔离；外网解绑或 `invalid_token` 仅清此二键 |
| 内网凭证 `lanToken` | Keychain `lan.token` | 主 App（`AfterFirstUnlockThisDeviceOnly`） | 与外网凭证物理隔离；`invalid_lan_token` 仅清 `lan.token` 并保留 `knownIp` |
| 安全 PIN `pinHash` + `pinSalt` + 冷却态 + 面容域摘要 | Keychain `pin.hash` / `pin.salt` / `pin.lockout_state` / `biometric.*` | **仅主 App 独占访问** | 任何 Extension / Widget / AppIntent 均无权读取 PIN 哈希或签发高风险审批凭证 |
| `resolved_approval_ids.json` & `seen_notify_ids.json` | App Group `group.com.clawbridge.mobile` JSON 环形文件（各 ≤500 条） | 主 App + `NotificationServiceExtension` | 原子写 + 损坏 JSON 自愈，跨 WAN(200) / LAN(60) 双离线队列冲刷零重复弹窗、零重复执行 |
| 配额/待办只读摘要 & 分享暂存箱 `ShareInbox/` | App Group `group.com.clawbridge.mobile` | 主 App + `ShareExtension` + `WidgetExtension` | 小组件严格只读展示，高风险审批点击仅跳转 `clawbridge://approvals` 进主 App 验 PIN；分享附件 `≤64MB` 流式入队 |

---

## 六、7 层本地脱敏诊断日志规范（`SanitizedLocalLogger`）

环形保留 7 天日志文件（单文件 `1MB` 环形行对齐截断 + 内存 200 行秒开缓冲 + `completeFileProtectionUntilFirstUserAuthentication`），写入与导出前强制经过以下 7 层脱敏管线：

1. **Keychain 动态秘密精确擦除**：实时拉取 `vault.activeRedactionSecrets()`（当前活跃 `deviceToken`、`lanToken`、`pinHash`、`pinSalt`），大小写不敏感全量替换为 `[REDACTED]`。
2. **标准与双重转义 JSON 字符串字段抹除**：匹配 `"key":"..."` 与 `\"key\":\"...\"`（覆盖 `deviceToken`、`lanToken`、`pinHash`、`pinSalt`、`pin`、`pairCode`、`issuedToken`、`accessToken`、`refreshToken`、`csrf_token`、`x-dsh-auth-token`、`token`）。
3. **标准与转义 JSON 数值型敏感码抹除**：匹配 `"pin":123456`、`\"pairCode\":479494` 等 4–8 位数值字段。
4. **URL 百分号编码秘密抹除**：匹配 `deviceToken%3D...`、`lanToken%22%3A%22...` 等编码参数。
5. **Key-Value / URL Query / 结构体描述抹除**：匹配 `?deviceToken=...&lanToken=...`、`pinSalt: ...`。
6. **CLI 与 HTTP 鉴权头抹除**：匹配 `--csrf_token=...` 与 `Authorization: Bearer ...`。
7. **全局 64 位十六进制令牌通杀**：`(?<![a-fA-F0-9])[a-fA-F0-9]{64}(?![a-fA-F0-9])` 强制替换为 `[REDACTED_TOKEN]`。

---

## 七、源码与 XCTest 安全验收追溯矩阵

| 验收维度 | 核心实现文件 | 对应单测文件与核心用例 |
| :--- | :--- | :--- |
| WAN / LAN 凭证物理隔离与改中继轮换 `deviceId` | `KeychainVault.swift` | `KeychainAndPinSecurityTests.testWanAndLanCredentialsArePhysicallyIsolated` |
| `SHA-256(saltHex + ":" + pin)` 跨端黄金向量一致性 | `PinSecurityManager.swift` | `KeychainAndPinSecurityTests.testPinHashMatchesAndroidSha256SaltColonPinVectors` |
| 5~10 次错误渐进冷却（`30s→300s`）与杀进程防绕过 | `PinSecurityManager.swift` | `ApprovalExpiryAndKeychainResilienceTests.testFullProgressiveCooldownLadderAndExactMillisecondUnlock` |
| Keychain 字节损坏安全拒绝与强制重设新 PIN 自愈 | `KeychainVault.swift` / `PinSecurityManager.swift` | `ApprovalExpiryAndKeychainResilienceTests.testCorruptedKeychainPayloadsFailClosedNeverDegradeToPinlessAndSelfHealOnlyWithNewPin` |
| 未设 PIN 硬阻断 Face ID + 异步后二次 `hasPin` 断言 | `BiometricAuthService.swift` | `BiometricAndApprovalGateTests.testBiometricServiceHardBlocksWhenNoPinConfiguredEvenIfHardwareSucceeds` / `testBiometricPostAwaitSecondAssertionBlocksConcurrentPinClear` |
| `evaluatedPolicyDomainState` 面容变更锁死与 PIN 重绑 | `BiometricAuthService.swift` | `SecurityAdversarialTortureTests.testBiometricEnrollmentMutationBlocksFaceIdUntilPinReverifiedEvenAcrossRestart` |
| 高风险粘性防降级锁（`observedHighRiskLookup` 四通道） | `ApprovalSecurityCoordinator.swift` | `SecurityAdversarialTortureTests.testStickyHighRiskLockPreventsDowngradeAcrossCompanionFramesSnapshotsAndDeepLinks` |
| 20 路并发连点竞态单次发包 + 500 环形幂等防复活 | `ApprovalSecurityCoordinator.swift` / `BoundedIdempotencyStore.swift` | `SecurityAdversarialTortureTests.testConcurrent20RapidApproveRequestsEmitStrictlySingleOutboundFrame` / `IdempotencyAndSanitizedLoggerTests` |
| `expiresAt` 精确毫秒边界拦截（`expiresAt - 1` vs `>= expiresAt`） | `ApprovalSecurityCoordinator.swift` / `SecurityReceipt.swift` | `ApprovalExpiryAndKeychainResilienceTests.testMillisecondExactApprovalExpiryBoundaryBlocksZeroPacketsAtOrAfterExpiresAt` / `testReceiptMillisecondExpiryAndSingleUseAntiReplayEnforcement` |
| 桥端 `pin_required` 自动重弹 + 拒绝二次确认 + 发送前门控 | `ApprovalSecurityCoordinator.swift` | `BiometricAndApprovalGateTests.testBridgePinRequiredAckDoesNotMarkResolvedAndAutoReopensPinGate` / `testRejectRequiresSecondaryConfirmationWithoutPinAndPinGateWithPin` |
| 7 层多行堆栈 / 转义 JSON / URL 参数脱敏零残留 | `SanitizedLocalLogger.swift` | `SecurityAdversarialTortureTests.testAdversarialMultilineEscapedJsonAndUrlQueryLogRedactionZeroResidue` |
