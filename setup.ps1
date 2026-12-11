<#
  setup.ps1 - downloads the two binaries this project needs (Windows x64).
    * Xray-core  -> .\xray\xray.exe        (VMess server)
    * cloudflared -> .\cloudflared.exe     (Cloudflare quick tunnel)

  Binaries are not committed to git; run this once after cloning.
  Usage: powershell -ExecutionPolicy Bypass -File .\setup.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

function Get-LatestXrayUrl {
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/XTLS/Xray-core/releases/latest' `
        -Headers @{ 'User-Agent' = 'setup-script' }
    $asset = $rel.assets | Where-Object { $_.name -eq 'Xray-windows-64.zip' } | Select-Object -First 1
    if (-not $asset) { throw 'Could not find Xray-windows-64.zip in the latest release.' }
    return @{ Url = $asset.browser_download_url; Tag = $rel.tag_name }
}

# curl.exe ships with Windows 10 1803+ and is much faster than Invoke-WebRequest;
# fall back to the cmdlet if it is somehow missing.
function Get-File($url, $outFile) {
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        & curl.exe -fsSL --retry 3 -o $outFile $url
        if ($LASTEXITCODE -ne 0) { throw "curl failed ($LASTEXITCODE) downloading $url" }
    } else {
        Invoke-WebRequest -Uri $url -OutFile $outFile -UseBasicParsing
    }
}

# --- Xray-core ---
if (Test-Path (Join-Path $root 'xray\xray.exe')) {
    Write-Host 'Xray already present - skipping.'
} else {
    $x = Get-LatestXrayUrl
    Write-Host "Downloading Xray-core $($x.Tag)..."
    $zip = Join-Path $root 'xray.zip'
    Get-File $x.Url $zip
    Expand-Archive -Path $zip -DestinationPath (Join-Path $root 'xray') -Force
    Remove-Item $zip
    Write-Host 'Xray-core ready.' -ForegroundColor Green
}

# --- cloudflared ---
if (Test-Path (Join-Path $root 'cloudflared.exe')) {
    Write-Host 'cloudflared already present - skipping.'
} else {
    Write-Host 'Downloading cloudflared...'
    Get-File 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' (Join-Path $root 'cloudflared.exe')
    Write-Host 'cloudflared ready.' -ForegroundColor Green
}

# --- private config (generated locally, never committed) ---
$xrayConf = Join-Path $root 'xray-config.json'
$xrayTpl  = Join-Path $root 'xray-config.template.json'
if (-not (Test-Path $xrayConf)) {
    Write-Host 'Generating xray-config.json with fresh credentials...'
    $uuid = [guid]::NewGuid().ToString()
    $ws   = '/' + [guid]::NewGuid().ToString('N').Substring(0, 10)
    $cfg  = (Get-Content $xrayTpl -Raw).Replace('__UUID__', $uuid).Replace('__WS_PATH__', $ws)
    [IO.File]::WriteAllText($xrayConf, $cfg, (New-Object Text.UTF8Encoding($false)))
    Write-Host "  UUID    : $uuid"
    Write-Host "  WS path : $ws"
} else {
    Write-Host 'xray-config.json already present - keeping existing credentials.'
}

Write-Host ''
Write-Host 'Setup complete. Next: powershell -ExecutionPolicy Bypass -File .\start.ps1' -ForegroundColor Green
