Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

Write-Host ''
Write-Host '============================================================' -ForegroundColor Cyan
Write-Host '   IIITM-AutoLogin Uninstaller (Windows)                    ' -ForegroundColor Cyan
Write-Host '============================================================' -ForegroundColor Cyan
Write-Host ''

$task = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
if ($null -ne $task) {
    try {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
        Write-Host "[OK] Removed Scheduled Task '$($script:TaskName)'." -ForegroundColor Green
    } catch {
        Write-Host "[WARN] Could not remove Scheduled Task: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host "[INFO] Scheduled Task '$($script:TaskName)' is not registered." -ForegroundColor DarkGray
}

$state   = Get-State
$ncsiVal = Get-NcsiActiveProbingValue
if ($state.NcsiModifiedByUs -or ($ncsiVal -eq 0)) {
    Write-Host ''
    $restore = Read-Host 'Restore Windows captive-portal browser popup setting (EnableActiveProbing = 1)? [Y/n]'
    if (-not ($restore -match '^[Nn]')) {
        $toggleScript = Join-Path $PSScriptRoot 'toggle-popup.ps1'
        & $toggleScript -Mode 'Enable'
        if ($LASTEXITCODE -eq 0) {
            Write-Host '[OK] Restored EnableActiveProbing = 1.' -ForegroundColor Green
        } else {
            Write-Host '[WARN] Could not restore EnableActiveProbing (UAC cancelled or failed).' -ForegroundColor Yellow
        }
    }
}

$binDir = Get-BinDir
try {
    Remove-UserPathEntry -Directory $binDir
    Write-Host "[OK] Cleaned User PATH entry ($binDir)." -ForegroundColor Green
} catch {
    Write-Host "[WARN] Could not clean User PATH: $($_.Exception.Message)" -ForegroundColor Yellow
}

$dataDir = Get-DataDir
if (Test-Path -LiteralPath $dataDir) {
    $currentScriptDir = (Resolve-Path -LiteralPath $PSScriptRoot).Path
    $appDir           = Join-Path $dataDir 'app'
    if ($currentScriptDir -ieq $appDir) {
        # Schedule removal after PowerShell exits if running from inside AppData\app
        Start-Process -FilePath 'cmd.exe' -WindowStyle Hidden -ArgumentList "/c ping -n 2 127.0.0.1 >nul & rmdir /s /q `"$dataDir`""
        Write-Host "[OK] Scheduled cleanup of $dataDir." -ForegroundColor Green
    } else {
        Remove-Item -LiteralPath $dataDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "[OK] Removed $dataDir (including encrypted credentials and logs)." -ForegroundColor Green
    }
} else {
    Write-Host '[INFO] No installed data folder found.' -ForegroundColor DarkGray
}

Write-Host ''
Write-Host 'Uninstall complete.' -ForegroundColor Green
