<#
  start.ps1 - starts the Cloudflare-quick-tunnel VMess proxy and prints a vmess:// code.

  Usage:
    powershell -ExecutionPolicy Bypass -File .\start.ps1            # start (or reuse) everything
    powershell -ExecutionPolicy Bypass -File .\start.ps1 -Restart   # kill old processes, get a NEW tunnel URL
    powershell -ExecutionPolicy Bypass -File .\start.ps1 -LinkOnly  # just reprint the vmess link from the current tunnel
#>
param(
    [switch]$Restart,
    [switch]$LinkOnly
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$cfLog     = Join-Path $root 'logs-cloudflared.txt'
$cfLogErr  = Join-Path $root 'logs-cloudflared-err.txt'
$cfExe     = Join-Path $root 'cloudflared.exe'
$xrayExe   = Join-Path $root 'xray\xray.exe'
$xrayConf  = Join-Path $root 'xray-config.json'
$xrayTpl   = Join-Path $root 'xray-config.template.json'
$linkFile  = Join-Path $root 'vmess-link.txt'

function Write-Utf8NoBom($path, $text) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}

# First run: materialise xray-config.json with a fresh UUID + random WS path.
# This file is deliberately kept out of git so the credentials stay private.
function Initialize-XrayConfig {
    if (Test-Path $xrayConf) { return }
    if (-not (Test-Path $xrayTpl)) { throw "Neither xray-config.json nor xray-config.template.json found in $root" }
    $uuid = [guid]::NewGuid().ToString()
    $ws   = '/' + [guid]::NewGuid().ToString('N').Substring(0, 10)
    $tpl  = Get-Content $xrayTpl -Raw
    $cfg  = $tpl.Replace('__UUID__', $uuid).Replace('__WS_PATH__', $ws)
    Write-Utf8NoBom $xrayConf $cfg
    Write-Host "Generated xray-config.json (new UUID + WS path '$ws')." -ForegroundColor Yellow
}

function Get-TunnelHost {
    foreach ($f in @($cfLog, $cfLogErr)) {
        if (-not (Test-Path $f)) { continue }
        $m = Select-String -Path $f -Pattern 'https://([a-z0-9-]+\.trycloudflare\.com)' -AllMatches |
             ForEach-Object { $_.Matches } | Select-Object -Last 1
        if ($m) { return $m.Groups[1].Value }
    }
    return $null
}

function Build-Link($host_) {
    $cfg  = Get-Content $xrayConf -Raw | ConvertFrom-Json
    $inb  = $cfg.inbounds | Where-Object { $_.tag -eq 'vmess-ws-tunnel' } | Select-Object -First 1
    $uuid = $inb.settings.clients[0].id
    $path = $inb.streamSettings.wsSettings.path

    $obj = [ordered]@{
        v    = '2'
        ps   = "CF-Tunnel-$($host_.Split('.')[0])"
        add  = $host_
        port = '443'
        id   = $uuid
        aid  = '0'
        scy  = 'auto'
        net  = 'ws'
        type = 'none'
        host = $host_
        path = $path
        tls  = 'tls'
        sni  = $host_
        alpn = ''
        fp   = 'chrome'
    }
    $json = $obj | ConvertTo-Json -Compress
    return 'vmess://' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
}

if ($LinkOnly) {
    Initialize-XrayConfig
    $h = Get-TunnelHost
    if (-not $h) { throw 'No trycloudflare URL found in the cloudflared logs. Run without -LinkOnly first.' }
    $link = Build-Link $h
    Write-Host $link
    Write-Utf8NoBom $linkFile ($link + "`n")
    return
}

# --- prerequisites ---
foreach ($bin in @($xrayExe, $cfExe)) {
    if (-not (Test-Path $bin)) {
        throw "Missing $bin. Run .\setup.ps1 first to download Xray-core and cloudflared."
    }
}
Initialize-XrayConfig

if ($Restart) {
    Write-Host 'Stopping old xray/cloudflared processes...'
    Get-Process xray, cloudflared -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2
    Remove-Item $cfLog, $cfLogErr -ErrorAction SilentlyContinue
}

# Launch a fully detached, hidden process with its output redirected to log files.
# Using Start-Process would keep the child attached to this PowerShell session, which
# makes the caller (terminal / CI / agent) wait forever for the child to exit.
function Start-Detached($exe, $argString, $outLog, $errLog) {
    $cmdLine = '/c ""{0}" {1} > "{2}" 2> "{3}""' -f $exe, $argString, $outLog, $errLog
    $startup = ([wmiclass]'Win32_ProcessStartup').CreateInstance()
    $startup.ShowWindow = 0   # SW_HIDE
    $res = ([wmiclass]'Win32_Process').Create("cmd.exe $cmdLine", $null, $startup)
    if ($res.ReturnValue -ne 0) { throw "Failed to launch $exe (Win32_Process.Create returned $($res.ReturnValue))" }
    return $res.ProcessId
}

# --- Xray (VMess/WS inbound on 127.0.0.1:10000 + local socks/http) ---
if (-not (Get-Process xray -ErrorAction SilentlyContinue)) {
    Write-Host 'Starting Xray...'
    Start-Detached $xrayExe "run -c `"$xrayConf`"" (Join-Path $root 'logs-xray.txt') (Join-Path $root 'logs-xray-err.txt') | Out-Null
    Start-Sleep -Seconds 2
} else { Write-Host 'Xray already running.' }

# --- Cloudflare quick tunnel ---
# NOTE: cloudflared writes its log (including the public hostname banner) to stderr.
if (-not (Get-Process cloudflared -ErrorAction SilentlyContinue)) {
    Write-Host 'Starting cloudflared quick tunnel...'
    Start-Detached $cfExe 'tunnel --url http://127.0.0.1:10000 --no-autoupdate' $cfLog $cfLogErr | Out-Null
}

# --- wait for the public hostname ---
Write-Host 'Waiting for tunnel hostname...'
$tunnelHost = $null
for ($i = 0; $i -lt 60; $i++) {
    $tunnelHost = Get-TunnelHost
    if ($tunnelHost) { break }
    Start-Sleep -Seconds 2
}
if (-not $tunnelHost) { throw 'Timed out waiting for the trycloudflare hostname. Check logs-cloudflared.txt / logs-cloudflared-err.txt.' }

# --- vmess link ---
$link = Build-Link $tunnelHost
Write-Utf8NoBom $linkFile ($link + "`n")

Write-Host ''
Write-Host '=========== VMess connection code ===========' -ForegroundColor Green
Write-Host $link -ForegroundColor Cyan
Write-Host '============================================' -ForegroundColor Green
Write-Host ''
Write-Host "Host : $tunnelHost"
Write-Host "UUID : $((Get-Content $xrayConf -Raw | ConvertFrom-Json).inbounds[0].settings.clients[0].id)"
Write-Host 'Saved to vmess-link.txt'
