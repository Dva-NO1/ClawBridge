# ClawBridge 开源发布脱敏自查报告

本报告记录在生成独立开源仓库 `ClawBridge-OSS/` 过程中执行的所有敏感信息清理、移除与替换项（仅记录文件位置与敏感信息类型，不包含任何真实凭据、IP、域名或个人数据）。

---

## 1. 彻底排除未进入开源仓库的敏感文件与目录

以下包含个人运行态、凭据、签名密钥或历史提交记录的文件/目录均**未复制**进 `ClawBridge-OSS/`，并已加入 `.gitignore`：

| 原位置 | 敏感类型 | 处理方式 |
|---|---|---|
| 原仓库 `.git/` | 包含历史敏感域名、IP、路径的 Git 提交历史 | 不继承历史，在 `ClawBridge-OSS/` 重新执行干净 `git init` |
| `android/keystore/*.jks` | Android 正式版发布签名私钥库 | 彻底排除；新增 `android/keystore.properties.example` 与 `keytool` 自建指南 |
| `android/local.properties` | 本机 Android SDK 绝对路径 | 彻底排除并纳入 `.gitignore` |
| `bridge/src/tunnel.mjs`、`http-server.mjs`、`config.mjs`、`supervisor-service.mjs` | 遗留的 Cloudflare Tunnel (`cloudflared`) / 旧版服务代码（未被主程序引用） | 彻底移除，不进入开源版 |
| `bridge/src/selftest-m*.mjs`、`selftest-v*.mjs`、`selftest-wake.mjs` | 含个人真实会话 UUID、域名与路径的阶段自测脚本 | 彻底移除；替换为无个人数据的 `bridge/src/selftest-loopback.mjs` |
| `dist/*.apk`、`bridge/ClawBridgeDesktop.exe` | 已签名个人编译产物与二进制 | 彻底排除，改在 `BUILD.md` 提供从零构建方式 |
| `data/`、`手机上传/`、`.agents/` | 本地运行数据、个人上传图片与本地工具配置 | 彻底排除 |

---

## 2. 代码、配置与文档中的脱敏替换清单

| 文件路径（相对 `ClawBridge-OSS/`） | 敏感信息类型 | 处理结果 |
|---|---|---|
| `bridge/src/claw-config.mjs` | 个人中继域名、含个人用户名的 Windows 绝对路径 | 默认中继改为占位符 `wss://relay.example.com`（支持 `CLAWBRIDGE_RELAY_URL`）；路径改为动态读取 `%LOCALAPPDATA%` |
| `bridge/src/antigravity-executor.mjs` | 含个人用户名的 `language_server.exe` 绝对路径 | 改为动态读取 `ANTIGRAVITY_LANGUAGE_SERVER_EXE` 或 `%LOCALAPPDATA%` |
| `bridge/src/notification-engine.mjs` | 个人会话 UUID 与本地工作区名称 | 替换为示例 UUID `00000000-0000-4000-8000-000000000001` 与 `SampleWorkspace` |
| `bridge/scripts/start-antigravity-cdp.ps1` | 含个人用户名的 Antigravity 可执行文件绝对路径 | 改为读取 `$env:ANTIGRAVITY_EXE_PATH` 或 `$env:LOCALAPPDATA` |
| `bridge/desktop-gui/ClawBridgeDesktop.cs` | 个人中继域名默认值 | 替换为占位符 `wss://relay.example.com` |
| `bridge/config.example.json` | 新增示例配置 | 仅含占位符域名与环境变量路径，不含 `deviceToken` |
| `relay/deploy/deploy.sh` | 个人中继域名、Cloudflare Tunnel 名称与 `cloudflared` 路由逻辑 | 重写为纯自建 VPS 部署脚本（支持 Nginx + Certbot 自动签发 Let's Encrypt / Caddy / 无反代模式），强制要求用户传入真实 `--domain` |
| `relay/deploy/Caddyfile.example`、`nginx-relay.conf.example`、`.env.example` | 原 `Caddyfile` 中的个人域名 | 统一替换为 `relay.example.com`、`you@example.com` 等占位符 |
| `android/gradle.properties`、`android/app/build.gradle.kts` | 硬编码的 Release 签名密钥路径与默认密钥密码 | 彻底移除真实密码与默认硬编码，改为从 git-ignored `keystore.properties` 或环境变量读取 |
| `android/app/src/main/java/com/clawbridge/mobile/data/SettingsStore.kt` | 个人中继域名默认值 | 改为 `wss://relay.example.com`，并新增 `isRelayConfigured` 检测 |
| `android/app/src/main/java/com/clawbridge/mobile/net/RelaySocketClient.kt` | 首次启动默认占位符处理 | 未配置真实中继前不发起外连，提示用户前往设置页填写自建中继地址 |
| `android/app/src/main/java/com/clawbridge/mobile/ui/ClawBridgeScreens.kt` | 设置页中继输入框 placeholder 中的个人域名 | 改为 `wss://relay.example.com`，并在首页增加首次启动配置中继引导 |
| `android/app/src/test/.../UiScreenshotAuditTest.kt`、`SessionsPageAuditTest.kt` | 个人用户目录路径、个人域名、个人设备/会话 UUID、个人项目与聊天标题 | 全部替换为合成示例数据与相对输出目录 `build/ui_screenshots` |
| `README.md`、`THIRD_PARTY_NOTICES.md`、`docs/RELAY_MIGRATION.md`、`docs/DEVELOPMENT_GUIDE.md` | 个人 VPS 公网 IP、个人域名、个人本地目录与设备型号 | 全部替换为 `YOUR_VPS_IP`、`relay.yourdomain.com` 等通用占位符 |

---

## 3. 全局关键词零命中校验结果

在 `ClawBridge-OSS/` 全目录文本文件及全新 Git 仓库完整提交历史（`git log -p`）中执行正则扫描，以下所有敏感关键词均验证 **0 命中**：

- 个人域名关键词（主域名及子域名）— **0 命中**
- 个人公网 VPS IP 前缀 — **0 命中**
- 本机用户名路径标识 — **0 命中**
- Cloudflare 隧道配置与证书凭据引用 — **0 命中**
- 原签名密钥库密码、真实 token、个人设备/会话 UUID、个人项目目录名 — **0 命中**

---

## 4. 2026-12-07 增量脱敏记录（iOS v2.3.5 & Android v2.3.5 开源同步）

本次增量同步将完整的原生 **iOS / iPadOS 客户端（`ios/`，v2.3.5 / Build `20305`）**、云端打包工作流（`.github/workflows/ios-unsigned-ipa.yml`）以及 **Android v2.3.5** 功能对齐更新合并至 `ClawBridge-OSS/`，并完成了以下专项脱敏与零泄漏核验：

| 范围 / 文件路径（相对 `ClawBridge-OSS/`） | 脱敏检查与替换项 | 处理结果 |
|---|---|---|
| `ios/Sources/ClawBridgeProtocol/ProtocolConstants.swift` | 默认外网中继地址占位符 | 严格固定为安全占位符 `wss://relay.example.com`（与 `android/.../SettingsStore.kt` 及 `ios/README.md` 完全一致），未配置真实自建中继前不发起外连 |
| `ios/TestVectors/protocol_v1_vectors.json`、`ios/Tests/**` | 跨平台黄金测试向量与单元测试夹具中的中继域名、工作区路径及示例项目名 | 已配置中继测试用例统一使用非真实合成测试域名（如 `wss://relay.clawbridge.example`），本地路径统一使用通用示例路径（如 `C:/Users/DevUser/...` 或 `C:\Users\<用户>\Desktop`），项目名统一使用通用英文示例名（如 `mobile-workspace` / `demo-project`） |
| `ios/Verification/E2EHarness/*.mjs`、`ios/Verification/ProtoAudit/*` | 端到端验证与协议审计套件中的中继地址、Python 缓存产物 | 外网测试地址统一读取环境变量 `CLAWBRIDGE_E2E_WAN_URL` 并回退至 `wss://relay.example.com`，零硬编码个人中继域名；清理全部 `__pycache__/` 与 `*.pyc` 缓存文件 |
| `ios/project.yml`、`ios/scripts/build-unsigned-ipa.sh`、`.github/workflows/ios-unsigned-ipa.yml` | Apple Developer Team ID、签名证书与构建脚本凭据 | `DEVELOPMENT_TEAM` 置空、无签名构建参数 `CODE_SIGNING_ALLOWED=NO`，零个人 Apple ID / Team ID / Provisioning Profile 残留 |
| `android/app/build.gradle.kts`、`android/app/src/main/**`、`android/app/src/test/**` | Android v2.3.5 品牌图标、会话头/详情组件、符号补全与跨端共享向量测试同步 | 完整保留 `SettingsStore.kt` 的 `wss://relay.example.com` 默认占位符与无密钥库配置；清理并替换全部单元测试（含双模审计、功能回归与共享协议向量测试）中的本地用户绝对路径、个人域名与本地中文测试工作区名称 |
| 全仓文本与 Git 索引全局扫描（`ios/`、`android/`、`bridge/`、`relay/`、`agent/`、`.github/`、`docs/`） | 个人域名、个人公网 IPv4、本机管理员/用户目录路径、个人昵称、本地私有项目名、真实 `cbag1_` / `cbhost1_` 令牌及 `.keystore` / `.jks` / `local.properties` / `*.pyc` | 全量正则扫描与文件审计均为 **0 命中**；跨平台协议审计（`run-proto-audit.mjs --module all`）与 35 项 iOS 静态安全审计（`audit-ios-sources.mjs --ci`）全部通过 |

---

## 5. 2026-12-07 增量脱敏记录（v2.3.6 `ask_question` 无头问答 & v2.3.7 原生结构化斜杠命令开源同步）

本次增量同步将 **v2.3.6（Antigravity `ask_question` / `waiting_input` 无头检测与交互回答）** 与 **v2.3.7（原生结构化 `/swarm`、`/goal`、`$skill`、`@file` 双步 ConnectRPC 作用域协议、`task message` 会话续发及移动端芯片/徽章）** 全栈代码、测试与九大使用手册合并至 `ClawBridge-OSS/`，并完成了以下脱敏与洁净度审计：

| 范围 / 文件路径（相对 `ClawBridge-OSS/`） | 脱敏检查与替换项 | 处理结果 |
|---|---|---|
| `agent/host/*.mjs`、`agent/cli/clawbridge-agent.mjs`、`agent/shared/errors.mjs`、`agent/scripts/selftest-mock.mjs`、`agent/config.example.json`、`agent/.env.example` | Host / Caller 配置模板、CLI 示例输出与离线 Mock 自测套件（Suites `a`–`h`）中的令牌、主机名与本地路径 | 全部采用通用安全占位符（`wss://relay.example.com`、RFC 5737 示例 IP `203.0.113.10`、`cbhost1_<example-host-token>`、`cbag1_<example-caller-token>`、`WIN-EXAMPLE`、`C:\Users\<your-user>\...`），Mock 自测完全运行于 `os.tmpdir()` 隔离目录，零读取本机真实凭证 |
| `bridge/src/antigravity-executor.mjs`、`bridge/src/session-service.mjs`、`bridge/src/notification-engine.mjs`、`bridge/src/index.mjs`、`bridge/src/selftest-question.mjs`、`bridge/src/selftest-slash-commands.mjs` | 桌面桥 `ask_question` 无头交互回填、结构化 `SendUserCascadeMessage` 作用域构建与专项自测夹具 | 本地 Hub 与可执行文件全部通过环境变量与 `%USERPROFILE%` / `%LOCALAPPDATA%` 动态发现；两套新增自测脚本均采用内存/临时目录合成 UUID 与通用英文示例工作区，零真实会话 ID 或本地私有目录名残留 |
| `android/app/build.gradle.kts`、`android/app/src/main/**`、`android/app/src/test/**`（含 `PendingQuestionCardTest.kt`、`SlashCommandBadgesTest.kt`、`SharedProtocolVectorsParityTest.kt`） | Android `v2.3.7`（`versionCode 15`）无头问答卡片、结构化输入芯片、发送气泡命令徽章及 Robolectric 单元测试 | 严格保留 `wss://relay.example.com` 默认占位符与外部 `keystore.properties` 解耦机制；测试夹具全部采用合成会话数据与通用路径，仓库内零 `.jks` / `.keystore` / `local.properties` 与编译缓存污染 |
| `ios/Sources/ClawBridgeProtocol/*`、`ios/TestVectors/protocol_v1_vectors.json`、`ios/Tests/ClawBridgeProtocolTests/*`、`ios/Verification/ProtoAudit/*` | 跨平台 Protocol v1 协议帧扩展至 55 类（新增 `session.question.answer` / `session.question.ack` 与 `pendingQuestion`）及 171 条黄金测试向量 | 测试向量全部使用合成域名/通用路径占位符；校验过程中启用 `PYTHONDONTWRITEBYTECODE=1` 并确认全仓零 `__pycache__/` 或 `*.pyc` 产物 |
| `README.md`、`CHANGELOG.md`、`agent/README.md`、`agent/docs/AGENT_EDITION_GUIDE.md`、`android/README.md`、`ios/README.md`、`bridge/README.md`、`docs/AGENT_DEPLOY.md`、`docs/SANITIZATION_REPORT.md` | 全端使用手册、远程指令支持矩阵与部署文档中的命令示例、路径、IP 与相对链接 | 所有示例统一使用 `wss://relay.example.com`、`203.0.113.10`、`C:\Users\<your-user>\...` 与脱敏示例令牌；全仓 Markdown 相对链接零失效，敏感词/真实令牌/个人路径/公网 VPS IP 全局正则扫描均为 **0 命中** |
