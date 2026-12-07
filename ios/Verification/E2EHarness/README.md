# ClawBridge iOS 独立小号全流程联调与断线恢复验收套件 (`E2EHarness`)

> **负责角色**：`verifier-e2e`（独立验收员 2）  
> **安全红线纪律**：
> 1. 全程在 `os.tmpdir()/clawbridge-ios-e2e-<runId>` 物理隔离沙盒运行，加载桥模块前覆写 `APPDATA`、`CLAWBRIDGE_DATA_DIR`、`USERPROFILE`，**严禁触碰本机生产桥（`18790 / 18791 / 18792`、`%APPDATA%\clawbridge`）**，并在启动前与退出前双检生产配置文件 SHA-256 哈希 **0 字节变动**。
> 2. 使用全新随机小号 `test-ios-bridge-<hex8>` 与 `test-ios-phone-<hex8>` 连接自建外网中继（通过环境变量 `CLAWBRIDGE_E2E_WAN_URL` 指定，默认占位符 `wss://relay.example.com`）（全程预算总建连数 `≤ 8`，暴力防爆破仅在本地沙盒 `29891` 测试，收尾主动发送 `pair.unpair` 清理临时配对）。
> 3. 零改动 `relay/` 代码与配置，零新增越界协议字段。

## 目录结构

- `sandbox-bridge.mjs`：物理隔离小号测试桥实例（挂载真实 `RelayClient`、`LanServer(29891/29892)`、`BridgeTransportRouter`、`NotificationEngine`、`attachBusinessProtocolRouter` 与 `startLocalControlServer(29890)`，带精确执行账本证明 0 重复执行）。
- `ios-client-simulator.mjs`：1:1 复刻 iOS 客户端协议/存储/PIN & Face ID/分级通知/双模切换与冷启动恢复状态机。
- `audit-ios-sources.mjs`：针对 `ios/` 全仓 Swift 源码、`Package.swift`、`project.yml`、`Extensions/` 与 `docs/IOS_PLATFORM_ALTERNATIVES.md` 的安全、幂等、恢复与平台替代项静态合规审计器。
- `run-e2e-suite.mjs`：一键运行 `E2E-1` ~ `E2E-8` 全链路联调回归（支持 `--with-ios-audit` 联跑 `ios/` 代码审计）。

## 运行方式

```powershell
# 仅运行真实阿里云中继 + 本地沙盒双通道 8 大 E2E 回归套件
node ios/Verification/E2EHarness/run-e2e-suite.mjs

# 联跑 8 大 E2E 回归 + iOS 全仓代码与平台替代项合规审计
node ios/Verification/E2EHarness/run-e2e-suite.mjs --with-ios-audit
```
