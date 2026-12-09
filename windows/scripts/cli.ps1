Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

function Show-Usage {
    Write-Host ''
    Write-Host 'Usage: iiitm-autologin <command> [options]' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Commands:'
    Write-Host '  status              Open interactive status and control panel (default)'
    Write-Host '  login [--force]     Sign in if campus portal is blocking internet'
    Write-Host '  logout              Sign out of campus firewall'
    Write-Host '  logs                Show recent log entries'
    Write-Host '  uninstall           Uninstall IIITM-AutoLogin and restore settings'
    Write-Host '  help                Show this help message'
    Write-Host ''
}

$cmd = 'status'
$rest = @()
if ($args.Count -gt 0) {
    $cmd = ([string]$args[0]).Trim().ToLowerInvariant()
    if ($args.Count -gt 1) {
        $rest = $args[1..($args.Count - 1)]
    }
}

switch ($cmd) {
    'status' {
        & (Join-Path $PSScriptRoot 'status.ps1')
        exit $LASTEXITCODE
    }
    'login' {
        $forceLogin = $false
        foreach ($a in $rest) {
            if ($a -in @('--force', '-f', '-Force')) {
                $forceLogin = $true
            }
        }
        if ($forceLogin) {
            & (Join-Path $PSScriptRoot 'autologin.ps1') -Force -Retries 1
        } else {
            & (Join-Path $PSScriptRoot 'autologin.ps1') -Retries 1
        }
        exit $LASTEXITCODE
    }
    'logout' {
        & (Join-Path $PSScriptRoot 'autologin.ps1') -Logout
        exit $LASTEXITCODE
    }
    'logs' {
        $logPath = Get-LogPath
        if (Test-Path -LiteralPath $logPath) {
            Get-Content -LiteralPath $logPath -Tail 50
        } else {
            Write-Host '(no log entries yet)'
        }
        exit 0
    }
    'uninstall' {
        & (Join-Path $PSScriptRoot 'uninstall.ps1')
        exit $LASTEXITCODE
    }
    { $_ -in @('help', '--help', '-h', '/?') } {
        Show-Usage
        exit 0
    }
    default {
        Write-Host "Unknown command: $cmd" -ForegroundColor Yellow
        Show-Usage
        exit 1
    }
}
