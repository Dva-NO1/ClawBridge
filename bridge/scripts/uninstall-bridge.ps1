# ClawBridge Windows 桌面桥卸载脚本（幂等可重复执行）
# 用法:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\scripts\uninstall-bridge.ps1 [-PurgeData] [-RemoveFirewallRules]

param(
  [string]$TaskName = "ClawBridge",
  [switch]$PurgeData,
  [switch]$RemoveFirewallRules
)

$ErrorActionPreference = "Stop"

Write-Host "[1/3] 停止并注销计划任务 '$TaskName'..."
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  Write-Host "      已注销计划任务 '$TaskName'。"
} else {
  Write-Host "      计划任务 '$TaskName' 不存在，跳过。"
}
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "ClawBridgeDesktop" -ErrorAction SilentlyContinue

Write-Host "[2/3] 清理运行中的桌面桥托盘与 Node 进程..."
Get-Process -Name "ClawBridgeDesktop" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -and $_.CommandLine -like "*bridge*src*index.mjs*" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

if ($RemoveFirewallRules) {
  Remove-NetFirewallRule -DisplayName "ClawBridge LAN Direct" -ErrorAction SilentlyContinue
  Remove-NetFirewallRule -DisplayName "ClawBridge LAN Discovery" -ErrorAction SilentlyContinue
  Write-Host "      已移除局域网防火墙放行规则。"
}

$AppDataDir = if ($env:CLAWBRIDGE_DATA_DIR) { $env:CLAWBRIDGE_DATA_DIR } else { Join-Path $env:APPDATA "clawbridge" }
if ($PurgeData -and (Test-Path $AppDataDir)) {
  Write-Host "[3/3] 已清理配置与缓存目录: $AppDataDir"
  Remove-Item -LiteralPath $AppDataDir -Recurse -Force
} else {
  Write-Host "[3/3] 卸载完成（本地配置保留于 $AppDataDir ；如需彻底删除可附加 -PurgeData）。"
}
