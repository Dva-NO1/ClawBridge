# ClawBridge Agent Edition — 本机常驻服务卸载脚本
# 用法:
#   powershell -ExecutionPolicy Bypass -File .\scripts\uninstall-agent-service.ps1 [-PurgeData]

param(
  [string]$TaskName = "ClawBridgeAgentHost",
  [switch]$PurgeData
)

$ErrorActionPreference = "Stop"
$AgentBridgeDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

Write-Host "[1/3] 停止并注销计划任务 '$TaskName'（不影响手机版 'ClawBridge'）..."
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  Write-Host "      已注销计划任务 '$TaskName'。"
} else {
  Write-Host "      计划任务 '$TaskName' 不存在，跳过。"
}

Write-Host "[2/3] 终止残留的 clawbridge-agent 后台进程..."
$Killed = 0
Get-CimInstance Win32_Process -Filter "Name = 'wscript.exe' OR Name = 'node.exe'" -ErrorAction SilentlyContinue |
  Where-Object {
    $_.CommandLine -and (
      $_.CommandLine -like "*$AgentBridgeDir*run-hidden.vbs*" -or
      $_.CommandLine -like "*$AgentBridgeDir*host*index.mjs*" -or
      $_.CommandLine -like "*clawbridge-agent*run-hidden.vbs*" -or
      $_.CommandLine -like "*clawbridge-agent*host*index.mjs*"
    )
  } |
  ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    $Killed++
  }
Write-Host "      已清理 $Killed 个相关进程。"

$DataDir = if ($env:CLAWBRIDGE_AGENT_DATA_DIR) { $env:CLAWBRIDGE_AGENT_DATA_DIR } else { Join-Path $env:APPDATA "clawbridge-agent" }
if ($PurgeData -and (Test-Path $DataDir)) {
  Write-Host "[3/3] 清理本地数据目录: $DataDir"
  Remove-Item -LiteralPath $DataDir -Recurse -Force
} else {
  Write-Host "[3/3] 卸载完成（历史任务状态、回收站与审计日志保留于 $DataDir ；如需一并清除可附加 -PurgeData）。"
}
