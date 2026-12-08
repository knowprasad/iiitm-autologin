Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$localInstaller = $null
if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $candidate = Join-Path $PSScriptRoot 'windows\scripts\install.ps1'
    if (Test-Path -LiteralPath $candidate) {
        $localInstaller = $candidate
    }
}

if ($null -ne $localInstaller) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $localInstaller
    exit $LASTEXITCODE
}

$tempRoot   = Join-Path ([System.IO.Path]::GetTempPath()) ("iiitm-autologin-setup-" + [guid]::NewGuid().ToString('N'))
$zipPath    = Join-Path $tempRoot 'package.zip'
$extractDir = Join-Path $tempRoot 'src'

try {
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

    if (-not [string]::IsNullOrWhiteSpace($env:IIITM_AUTOLOGIN_REF)) {
        $ref    = $env:IIITM_AUTOLOGIN_REF
        $zipUrl = "https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/$ref.zip"
        Write-Host "Downloading iiitm-autologin ($ref)..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 30
    } else {
        $releaseUrl  = 'https://github.com/knowprasad/iiitm-autologin/releases/latest/download/iiitm-autologin-windows.zip'
        $fallbackUrl = 'https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/main.zip'
        Write-Host 'Downloading iiitm-autologin (latest release)...' -ForegroundColor Cyan
        try {
            Invoke-WebRequest -Uri $releaseUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 30
        } catch {
            Write-Host 'Release asset unavailable; falling back to main branch...' -ForegroundColor Yellow
            Invoke-WebRequest -Uri $fallbackUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 30
        }
    }

    Write-Host 'Extracting installer...' -ForegroundColor Cyan
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

    $installer = Get-ChildItem -Path $extractDir -Filter 'install.ps1' -Recurse -File |
        Where-Object { $_.FullName -match '[\\/]windows[\\/]scripts[\\/]install\.ps1$' } |
        Select-Object -First 1

    if ($null -eq $installer) {
        throw 'Could not locate windows/scripts/install.ps1 inside downloaded archive.'
    }

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer.FullName
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        exit $code
    }
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
