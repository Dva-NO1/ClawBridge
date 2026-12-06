# ClawBridge Agent Edition — 本机常驻服务安装与自动配对注册脚本（零中继改动版）
# 用法:
#   powershell -ExecutionPolicy Bypass -File .\scripts\install-agent-service.ps1 `
#     -RelayUrl "wss://relay.example.com" `
#     [-WorkspaceRoot "$env:USERPROFILE\Desktop\AntigravityProjects"] `
#     [-RotateTokens] `
#     [-TrustSelfSigned]

param(
  [string]$RelayUrl = $env:CLAWBRIDGE_AGENT_RELAY_URL,
  [string]$WorkspaceRoot = "",
  [string]$DataDir = "",
  [switch]$RotateTokens,
  [switch]$TrustSelfSigned,
  [string]$TaskName = "ClawBridgeAgentHost"
)

$ErrorActionPreference = "Stop"
if (-not $RelayUrl) {
  throw "Missing -RelayUrl (e.g. -RelayUrl 'wss://relay.example.com') or CLAWBRIDGE_AGENT_RELAY_URL environment variable."
}
$AgentBridgeDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$NodeExe = (Get-Command node.exe).Source
$WScriptExe = Join-Path $env:SystemRoot "System32\wscript.exe"
$HiddenVbs = Join-Path $PSScriptRoot "run-hidden.vbs"
$ProvisionMjs = Join-Path $PSScriptRoot "provision-pair.mjs"

if (-not $DataDir) {
  $DataDir = if ($env:CLAWBRIDGE_AGENT_DATA_DIR) { $env:CLAWBRIDGE_AGENT_DATA_DIR } else { Join-Path $env:APPDATA "clawbridge-agent" }
}
if (-not $WorkspaceRoot) {
  $WorkspaceRoot = Join-Path ([Environment]::GetFolderPath("Desktop")) "AntigravityProjects"
}

Write-Host "[1/4] 安装 clawbridge-agent 依赖..."
Push-Location $AgentBridgeDir
npm install --omit=dev --no-audit --no-fund
if ($LASTEXITCODE -ne 0) { throw "npm install failed with exit code $LASTEXITCODE" }
Pop-Location

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
New-Item -ItemType Directory -Force -Path $WorkspaceRoot | Out-Null

# 先停止同任务名的旧 clawbridge-agent 进程（绝不触碰手机版 ClawBridge！）
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}
Get-CimInstance Win32_Process -Filter "Name = 'wscript.exe' OR Name = 'node.exe'" -ErrorAction SilentlyContinue |
  Where-Object {
    $_.CommandLine -and (
      $_.CommandLine -like "*$AgentBridgeDir*host*index.mjs*" -or
      $_.CommandLine -like "*$AgentBridgeDir*run-hidden.vbs*" -or
      $_.CommandLine -like "*clawbridge-agent*host*index.mjs*" -or
      $_.CommandLine -like "*clawbridge-agent*run-hidden.vbs*"
    )
  } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Write-Host "[2/4] 在现有中继 ($RelayUrl) 自动注册独立 Agent 配对与双端令牌（零中继改动）..."
$ProvArgs = @($ProvisionMjs, "--relay", $RelayUrl, "--workspace-root", $WorkspaceRoot)
if ($RotateTokens) { $ProvArgs += "--rotate" }
if ($TrustSelfSigned) { $ProvArgs += "--trust-self-signed" }

$env:CLAWBRIDGE_AGENT_DATA_DIR = $DataDir
$ProvOut = & $NodeExe @ProvArgs
if ($LASTEXITCODE -ne 0) {
  throw "provision-pair.mjs failed: $ProvOut"
}

Write-Host "[3/4] 注册 Windows 开机/登录自启计划任务 '$TaskName'（完全独立于手机版 'ClawBridge'）..."
$Action = New-ScheduledTaskAction `
  -Execute $WScriptExe `
  -Argument "//B //Nologo `"$HiddenVbs`" `"$NodeExe`" `"$DataDir`"" `
  -WorkingDirectory $AgentBridgeDir

$TriggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$Settings = New-ScheduledTaskSettingsSet `
  -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries `
  -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 `
  -RestartInterval (New-TimeSpan -Minutes 1) `
  -MultipleInstances IgnoreNew

Register-ScheduledTask `
  -TaskName $TaskName `
  -Action $Action `
  -Trigger $TriggerLogon `
  -Settings $Settings `
  -Force | Out-Null

Write-Host "[4/4] 启动常驻后台服务 '$TaskName'..."
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 2

$CredPath = Join-Path $DataDir "caller-credentials.json"
Write-Host "=================================================================="
Write-Host "  ClawBridge Agent Host 常驻服务已安装并连接中继（零 VPS 改动）"
Write-Host "  计划任务名     : $TaskName"
Write-Host "  中继地址       : $RelayUrl"
Write-Host "  工作区根目录   : $WorkspaceRoot"
Write-Host "  调用端令牌文件 : $CredPath"
Write-Host "=================================================================="
