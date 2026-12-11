<#
  test-tunnel.ps1 - end-to-end self-test.
  Decodes vmess-link.txt, spins up a throwaway Xray client on 127.0.0.1:10908,
  fetches https://api.ipify.org through the tunnel, then shuts the client down.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$linkFile = Join-Path $root 'vmess-link.txt'
if (-not (Test-Path $linkFile)) { throw 'vmess-link.txt not found. Run start.ps1 first.' }

$link = (Get-Content $linkFile -Raw).Trim()
if (-not $link.StartsWith('vmess://')) { throw 'vmess-link.txt does not contain a vmess:// link.' }
$json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($link.Substring(8)))
$c    = $json | ConvertFrom-Json

$cfg = [ordered]@{
    log = @{ loglevel = 'warning'; access = 'none' }
    inbounds = @(
        @{ listen = '127.0.0.1'; port = 10908; protocol = 'socks'
           settings = @{ auth = 'noauth'; udp = $false } }
    )
    outbounds = @(
        @{ protocol = 'vmess'
           settings = @{ vnext = @(
                @{ address = $c.add; port = [int]$c.port
                   users = @(@{ id = $c.id; security = $c.scy; alterId = [int]$c.aid }) }
           ) }
           streamSettings = @{
                network = $c.net
                security = $c.tls
                tlsSettings = @{ serverName = $c.sni; fingerprint = $c.fp }
                wsSettings = @{ path = $c.path; host = $c.host }
           } }
    )
}
$tmp = Join-Path $root 'test-client.json'
[IO.File]::WriteAllText($tmp, ($cfg | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))

Get-Process xray -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq '' -and $_.Path -like '*xray*' } | Out-Null
$proc = Start-Process -FilePath (Join-Path $root 'xray\xray.exe') -ArgumentList @('run','-c',$tmp) `
    -WorkingDirectory $root -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $root 'logs-test.txt') `
    -RedirectStandardError  (Join-Path $root 'logs-test-err.txt')
Start-Sleep -Seconds 3

Write-Host "Testing $($c.add) ..." -ForegroundColor Yellow
$ok = $false
for ($i = 1; $i -le 3; $i++) {
    $ip = & curl.exe -s -m 25 --socks5-hostname 127.0.0.1:10908 https://api.ipify.org
    if ($LASTEXITCODE -eq 0 -and $ip) { $ok = $true; break }
    Start-Sleep -Seconds 2
}

Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue

if ($ok) {
    Write-Host "SUCCESS - tunnel is working. Exit IP seen by the internet: $ip" -ForegroundColor Green
    Write-Host "(This is this machine's public IP, since your PC is the exit node.)"
} else {
    Write-Host 'FAILED - no data came back. Check logs-cloudflared.txt and logs-xray.txt.' -ForegroundColor Red
    exit 1
}
