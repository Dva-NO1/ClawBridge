# 构建与打包指南 (BUILD.md)

本文档说明如何在全新环境中分别构建 **中继服务 (`relay/`)**、**Windows 桌面桥 (`bridge/`)**、**Android 客户端 (`android/`)**、**Agent 版 (`agent/`)** 与 **iOS 客户端 (`ios/`)**。

---

## 1. 中继服务 (`relay/`)

### 环境要求
- Node.js ≥ 20（推荐 Node.js 20 LTS 或 22 LTS）
- Ubuntu 22.04+ / Debian 12+（用于生产 VPS 部署）

### 安装依赖与本地自测

```bash
cd relay
npm install --omit=dev
# 运行中继协议自测（监听本机 127.0.0.1，不依赖公网）
node src/selftest.mjs
```

### 手动启动（本地调试）

```bash
cp .env.example .env
# 按需修改 RELAY_HOST / RELAY_PORT / RELAY_STATE_FILE
RELAY_HOST=127.0.0.1 RELAY_PORT=8787 node src/server.mjs
```

### 生产 VPS 部署
详见根目录 [README.md](./README.md) 第 1 步，或直接运行：
```bash
sudo bash relay/deploy/deploy.sh --domain relay.yourdomain.com --email you@yourdomain.com
```

---

## 2. Windows 桌面桥 (`bridge/`)

### 环境要求
- Windows 10 / 11 (x64)
- Node.js ≥ 22（需内置 `node:sqlite`）
- .NET Framework 4.x（Windows 10/11 自带 `csc.exe`，用于编译零依赖 WPF 托盘宿主）

### 安装依赖

```powershell
cd bridge
npm install --omit=dev
```

### 编译零黑窗 WPF 托盘程序 (`ClawBridgeDesktop.exe`)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\build-desktop-gui.ps1
```
成功后会在 `bridge\ClawBridgeDesktop.exe` 生成原生托盘宿主程序（内置 `clawbridge.ico` 图标，后台拉起 `node.exe` 且无控制台黑窗）。

### 打包独立 Windows 一键安装程序 (`ClawBridge-v1.1.0-windows-setup.exe`)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\build-windows-setup.ps1 -Version "1.1.0"
```
成功后会在 `dist\ClawBridge-v1.1.0-windows-setup.exe` 生成独立单文件安装包（内嵌 `ClawBridgeDesktop.exe`、`bridge\src\*.mjs`、生产 `node_modules` 与图标），仅依赖 Windows 自带 `.NET Framework 4.x`，无需安装 NSIS / Inno Setup 等额外打包工具。
可用无头模式验证解压完整性：
```powershell
.\dist\ClawBridge-v1.1.0-windows-setup.exe --extract-only "$env:TEMP\clawbridge-verify"
```

### 注册开机自启计划任务（一键安装）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1
```

### 手动前台调试运行

```powershell
# 可选：用环境变量指定临时数据目录，避免影响正式配置
$env:CLAWBRIDGE_DATA_DIR = "$env:TEMP\clawbridge-dev"
node --no-warnings .\bridge\src\index.mjs
```

### 本机回环联调自测（中继 + 桌面桥 + 模拟手机）

```powershell
node .\bridge\src\selftest-loopback.mjs
```

---

## 3. Android 客户端 (`android/`)

### 环境要求
- **JDK 17**（必须为 Java 17，设置 `JAVA_HOME`）
- **Android SDK**（`compileSdk = 35`、`build-tools 35.0.0`，设置 `ANDROID_HOME`）

### 3.1 构建 Debug APK（无需签名密钥，最快体验）

```bash
cd android
./gradlew assembleDebug --no-daemon
# 输出路径：android/app/build/outputs/apk/debug/app-debug.apk
```

Windows PowerShell：
```powershell
cd android
.\gradlew.bat assembleDebug --no-daemon
```

### 3.2 生成自签名密钥并构建 Release APK

1. 使用 JDK 自带的 `keytool` 生成你自己的签名密钥库（**切勿提交到 Git**）：
   ```bash
   mkdir -p android/keystore
   keytool -genkeypair -v \
     -keystore android/keystore/release.jks \
     -alias clawbridge \
     -keyalg RSA -keysize 2048 -validity 10000
   ```
2. 复制示例配置文件并填入你的密码：
   ```bash
   cp android/keystore.properties.example android/keystore.properties
   ```
   编辑 `android/keystore.properties`（已被 `.gitignore` 忽略）：
   ```properties
   AGM_RELEASE_STORE_FILE=keystore/release.jks
   AGM_RELEASE_STORE_PASSWORD=your_store_password
   AGM_RELEASE_KEY_ALIAS=clawbridge
   AGM_RELEASE_KEY_PASSWORD=your_key_password
   ```
   > 也可以不写文件，直接通过环境变量或 Gradle `-P` 参数传入上述 4 个变量。
3. 执行 Release 混淆压缩构建：
   ```bash
   cd android
   ./gradlew assembleRelease --no-daemon
   # 输出路径：android/app/build/outputs/apk/release/app-release.apk
   ```
4. 校验 APK V2 签名：
   ```bash
   $ANDROID_HOME/build-tools/35.0.0/apksigner verify --verbose app/build/outputs/apk/release/app-release.apk
   ```

### 3.3 运行 Android 单元测试与 UI 布局审计

```bash
cd android
./gradlew testDebugUnitTest --no-daemon
```
> 注：如在 Windows 下路径包含中文导致 AAPT2 报错，可将 `android/` 映射到纯 ASCII 路径（或将仓库克隆至纯英文目录如 `C:\dev\ClawBridge`）后再执行 Gradle 构建。

---

## 4. Agent 版 (`agent/`)

### 环境要求
- **Windows Host 端**：Windows 10/11、Node.js ≥ 22.5（依赖内置 `node:sqlite`）
- **外部 CLI 调用端**：Windows / Linux / macOS、Node.js ≥ 20

### 安装依赖与离线 Mock 自测

```bash
cd agent
npm install
npm run selftest:mock
# 预期末尾输出：MOCK_SELFTEST_PASSED
```

### Windows Host 一键安装与配对

详见 [agent/README.md](./agent/README.md) 与 [docs/AGENT_DEPLOY.md](./docs/AGENT_DEPLOY.md)。

---

## 5. iOS 客户端 (`ios/`)

完整侧载安装（AltStore / SideStore / Sideloadly / TrollStore）、双模式配对与配置项手册请参阅 **[ios/README.md](./ios/README.md)**。

### 环境要求
- **本地源码编译与模拟器测试（macOS）**：
  - **macOS 14+** 与 **Xcode 15.2+**（内置 Swift 5.9 工具链与 iOS 16.0+ SDK）
  - **XcodeGen**（用于根据 `ios/project.yml` 生成 `ClawBridge.xcodeproj`，安装命令：`brew install xcodegen`）
- **跨平台协议契约与静态安全审计（Windows / Linux / macOS 通用）**：
  - **Node.js ≥ 22.5**（依赖内置 `node:sqlite` 加载 `bridge/` 实时协议基准）与 **Python 3.11+**
- **无 Mac 环境云端构建**：
  - 直接使用仓库内置的 GitHub Actions 工作流 [`.github/workflows/ios-unsigned-ipa.yml`](./.github/workflows/ios-unsigned-ipa.yml)（基于 `macos-15` Runner 自动测试并产出未签名 `.ipa`）。

### 5.1 运行跨平台协议向量与静态安全审计（任意系统）

在仓库根目录执行：

```bash
npm ci --prefix bridge
PYTHONDONTWRITEBYTECODE=1 node ios/Verification/ProtoAudit/run-proto-audit.mjs --module all
node ios/Verification/E2EHarness/audit-ios-sources.mjs --ci
```

### 5.2 运行 SwiftPM 模拟器单元测试 (`XCTest`)

> 注意：执行 SwiftPM 包测试前，若 `ios/` 下此前生成过 `ClawBridge.xcodeproj`，请先移除该临时工程目录（`rm -rf ios/ClawBridge.xcodeproj`），以确保 `xcodebuild` 直接解析 `ios/Package.swift` 中的 `ClawBridgeIOS-Package` Scheme。

```bash
cd ios
rm -rf ClawBridge.xcodeproj
xcodebuild test \
  -scheme ClawBridgeIOS-Package \
  -destination "platform=iOS Simulator,name=iPhone 16" \
  CODE_SIGNING_ALLOWED=NO
```
该命令会在 iOS 模拟器上完整运行 6 组测试套件（`ClawBridgeProtocolTests`、`ClawBridgeSecurityTests`、`ClawBridgeTransportTests`、`ClawBridgeCoreTests`、`ClawBridgePlatformTests`、`ClawBridgeUITests`），覆盖 53 种 Protocol v1 消息类型与 163 条跨端黄金测试向量。

### 5.3 使用 XcodeGen 生成 Xcode 工程并真机调试

```bash
cd ios
brew install xcodegen   # 若尚未安装
xcodegen generate --spec project.yml
open ClawBridge.xcodeproj
```
生成过程会严格保留磁盘上已有的 4 份 `Info.plist` 与 `.entitlements`（主应用 `ClawBridgeApp` + `ClawBridgeShareExtension` + `ClawBridgeNotificationServiceExtension` + `ClawBridgeWidgetExtension`）。在 Xcode 的 **Signing & Capabilities** 中配置你自己的 Apple Developer Team（个人免费账号可仅先构建 `ClawBridgeApp` Target）即可连接 iPhone 真机编译运行。

### 5.4 打包未签名 Release `.ipa`（本地脚本 / GitHub Actions `macos-15`）

#### 方式 A：在 macOS 本地一键打包
在仓库根目录运行内置打包与完整性审计脚本：

```bash
bash ios/scripts/build-unsigned-ipa.sh
# 可选指定版本标签：CLAWBRIDGE_IOS_VERSION=v2.3.5 bash ios/scripts/build-unsigned-ipa.sh
```
脚本会自动调用 `xcodegen generate --spec project.yml`、校验全部 4 份 `Info.plist` / `.entitlements` 关键权限键、无签名编译 `Release`（`iphoneos`）主程序与 3 个内嵌 `.appex` 扩展、使用 `lipo -archs` 验证 `arm64` 架构完整性，最终在 `dist/` 目录生成：
- `dist/ClawBridge-iOS-v2.3.5-unsigned.ipa`
- `dist/ClawBridge-iOS-v2.3.5-unsigned.ipa.sha256`

#### 方式 B：通过 GitHub Actions (`macos-15`) 免 Mac 云端构建
推送 `ios/**` 变更或在 GitHub 仓库 **Actions → `Build Unsigned iOS IPA`**（[`.github/workflows/ios-unsigned-ipa.yml`](./.github/workflows/ios-unsigned-ipa.yml)）点击 **Run workflow**：
1. `protocol-and-static-audit`（`ubuntu-latest`）：执行跨平台协议向量校验与静态安全审计；
2. `build-and-test-ios-unsigned-ipa`（`macos-15`）：校验 XcodeGen Plist/Entitlements、启动 iOS 模拟器运行全部 6 组 `ClawBridgeIOS-Package` XCTest，并调用 `bash ios/scripts/build-unsigned-ipa.sh` 上传 `ClawBridge-iOS-v2.3.5-unsigned-ipa` 构建产物，可直接下载后用 AltStore / SideStore / Sideloadly / TrollStore 侧载安装。
