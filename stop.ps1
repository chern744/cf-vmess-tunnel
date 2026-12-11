<#
  stop.ps1 - stops the Xray server and the cloudflared tunnel.
#>
$ErrorActionPreference = 'SilentlyContinue'
Get-Process xray, cloudflared | Stop-Process -Force
Write-Host 'Stopped xray and cloudflared.' -ForegroundColor Yellow
