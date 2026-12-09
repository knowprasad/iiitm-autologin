Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$dataDir = if (-not [string]::IsNullOrWhiteSpace($env:IIITM_AUTOLOGIN_DATA_DIR)) {
    $env:IIITM_AUTOLOGIN_DATA_DIR
} else {
    Join-Path $env:LOCALAPPDATA 'IIITM-AutoLogin'
}

$installedUninstaller = Join-Path (Join-Path $dataDir 'app') 'uninstall.ps1'
if (Test-Path -LiteralPath $installedUninstaller) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installedUninstaller
    exit $LASTEXITCODE
}

Write-Host ''
Write-Host '=== Uninstalling IIITM-AutoLogin (Windows) ===' -ForegroundColor Cyan
Write-Host ''

$task = Get-ScheduledTask -TaskName 'IIITM-AutoLogin' -ErrorAction SilentlyContinue
if ($null -ne $task) {
    Unregister-ScheduledTask -TaskName 'IIITM-AutoLogin' -Confirm:$false
    Write-Host '[OK] Removed Scheduled Task IIITM-AutoLogin.' -ForegroundColor Green
} else {
    Write-Host '[INFO] Scheduled Task IIITM-AutoLogin not found.' -ForegroundColor DarkGray
}

$binDir = (Join-Path $dataDir 'bin').TrimEnd('\', '/')
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not [string]::IsNullOrWhiteSpace($userPath)) {
    $kept = New-Object System.Collections.Generic.List[string]
    foreach ($p in ($userPath -split ';')) {
        $t = $p.Trim()
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        if (-not $t.TrimEnd('\', '/').Equals($binDir, [System.StringComparison]::OrdinalIgnoreCase)) {
            $kept.Add($t)
        }
    }
    $newPath = $kept -join ';'
    if ($newPath -ne $userPath) {
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        Write-Host '[OK] Removed User PATH entry.' -ForegroundColor Green
    }
}

$ncsiPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'
$props = Get-ItemProperty -LiteralPath $ncsiPath -Name 'EnableActiveProbing' -ErrorAction SilentlyContinue
if ($null -ne $props -and [int]$props.EnableActiveProbing -eq 0) {
    $restore = Read-Host 'Windows browser-popup suppression is ON (EnableActiveProbing = 0). Restore default (1)? [Y/n]'
    if (-not ($restore -match '^[Nn]')) {
        $cmd = "Set-ItemProperty -LiteralPath '$ncsiPath' -Name 'EnableActiveProbing' -Value 1 -Type DWord -Force"
        try {
            $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -PassThru -ArgumentList @('-NoProfile', '-Command', $cmd)
            if ($proc.ExitCode -eq 0) {
                Write-Host '[OK] Restored EnableActiveProbing = 1.' -ForegroundColor Green
            }
        } catch {
            Write-Host '[WARN] Administrator prompt cancelled; EnableActiveProbing left at 0.' -ForegroundColor Yellow
        }
    }
}

if (Test-Path -LiteralPath $dataDir) {
    Remove-Item -LiteralPath $dataDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "[OK] Removed $dataDir." -ForegroundColor Green
}

Write-Host ''
Write-Host 'Uninstall complete.' -ForegroundColor Green
