# ClawBridge Windows 桌面桥一键安装与开机自启脚本（幂等可重复执行）
# 用法（在仓库根目录或任意目录均可执行）:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\install-bridge.ps1 `
#     [-RelayUrl "wss://203.0.113.10:8443"] `
#     [-TrustSelfSigned] `
#     [-LanPort 18791] `
#     [-ProjectsRootDir "$env:USERPROFILE\Desktop"] `
#     [-ConfigureFirewall]

param(
  [string]$RelayUrl = "",
  [switch]$TrustSelfSigned,
  [int]$LanPort = 0,
  [string]$ProjectsRootDir = "",
  [switch]$ConfigureFirewall,
  [switch]$NoStart
)

$ErrorActionPreference = "Stop"
$BridgeDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$NodeExe = (Get-Command node.exe -ErrorAction Stop).Source
$AppDataDir = if ($env:CLAWBRIDGE_DATA_DIR) { $env:CLAWBRIDGE_DATA_DIR } else { Join-Path $env:APPDATA "clawbridge" }
$TaskName = "ClawBridge"

Write-Host "[1/5] 安装 Bridge 生产依赖..."
Push-Location $BridgeDir
try {
  npm install --omit=dev --no-audit --no-fund
  if ($LASTEXITCODE -ne 0) { throw "npm install 失败，退出码: $LASTEXITCODE" }
} finally {
  Pop-Location
}

Write-Host "[2/5] 停止旧版运行中的 ClawBridge 进程以释放文件锁（幂等重装保护）..."
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}
Get-Process -Name "ClawBridgeDesktop" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -and $_.CommandLine -like "*bridge*src*index.mjs*" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 600

Write-Host "[3/5] 初始化或更新配置文件 ($AppDataDir\config.json)..."
New-Item -ItemType Directory -Force -Path $AppDataDir | Out-Null
$ClawConfigMjsUrl = ([System.Uri]::new((Join-Path $BridgeDir "src\claw-config.mjs"))).AbsoluteUri
$env:_CB_CFG_URL = $ClawConfigMjsUrl
$env:_CB_RELAY_URL = $RelayUrl
$env:_CB_TRUST_SS = if ($PSBoundParameters.ContainsKey("TrustSelfSigned")) { if ($TrustSelfSigned) { "1" } else { "0" } } else { "" }
$env:_CB_LAN_PORT = if ($LanPort -gt 0) { [string]$LanPort } else { "" }
$env:_CB_PROJ_ROOT = $ProjectsRootDir

& $NodeExe -e "
import(process.env._CB_CFG_URL).then((m) => {
  const cfg = m.loadConfig();
  if (process.env._CB_RELAY_URL) {
    cfg.relayUrl = m.normalizeRelayUrlInput(process.env._CB_RELAY_URL);
    if (m.isIpv4RelayUrl(cfg.relayUrl) && process.env._CB_TRUST_SS === '') {
      cfg.trustSelfSigned = true;
    }
  }
  if (process.env._CB_TRUST_SS === '1') cfg.trustSelfSigned = true;
  if (process.env._CB_TRUST_SS === '0') cfg.trustSelfSigned = false;
  if (process.env._CB_LAN_PORT) cfg.lanPort = Number(process.env._CB_LAN_PORT);
  if (process.env._CB_PROJ_ROOT) cfg.projectsRootDir = process.env._CB_PROJ_ROOT;
  m.saveConfig(cfg);
  console.log('      configPath =', m.getConfigPath());
  console.log('      relayUrl   =', cfg.relayUrl, '| lanPort =', cfg.lanPort, '| trustSelfSigned =', cfg.trustSelfSigned);
});
"
if ($LASTEXITCODE -ne 0) { throw "初始化 config.json 失败" }
Remove-Item Env:_CB_CFG_URL, Env:_CB_RELAY_URL, Env:_CB_TRUST_SS, Env:_CB_LAN_PORT, Env:_CB_PROJ_ROOT -ErrorAction SilentlyContinue

Write-Host "[4/5] 编译零黑窗托盘宿主程序 ClawBridgeDesktop.exe..."
powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "build-desktop-gui.ps1")
if ($LASTEXITCODE -ne 0) { throw "编译 ClawBridgeDesktop.exe 失败" }
$GuiExe = Join-Path $BridgeDir "ClawBridgeDesktop.exe"

if ($ConfigureFirewall) {
  $EffectiveLanPort = if ($LanPort -gt 0) { $LanPort } else { 18791 }
  Write-Host "      正在配置局域网防火墙放行规则 (TCP $EffectiveLanPort / UDP 18792)..."
  Remove-NetFirewallRule -DisplayName "ClawBridge LAN Direct" -ErrorAction SilentlyContinue
  Remove-NetFirewallRule -DisplayName "ClawBridge LAN Discovery" -ErrorAction SilentlyContinue
  New-NetFirewallRule -DisplayName "ClawBridge LAN Direct" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $EffectiveLanPort | Out-Null
  New-NetFirewallRule -DisplayName "ClawBridge LAN Discovery" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 18792 | Out-Null
}

Write-Host "[5/5] 注册 Windows 登录自启计划任务 '$TaskName'..."
$Action = New-ScheduledTaskAction -Execute $GuiExe -Argument "--minimized" -WorkingDirectory $BridgeDir
$Trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$Settings = New-ScheduledTaskSettingsSet `
  -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries `
  -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 `
  -RestartInterval (New-TimeSpan -Minutes 1) `
  -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -Force | Out-Null
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "ClawBridgeDesktop" -ErrorAction SilentlyContinue

if (-not $NoStart) {
  Start-ScheduledTask -TaskName $TaskName
  Start-Sleep -Seconds 2
  Write-Host "ClawBridge 已安装并在后台托盘启动（计划任务: $TaskName）。"
} else {
  Write-Host "ClawBridge 已安装并注册计划任务 '$TaskName'（已按 -NoStart 跳过本次启动）。"
}
