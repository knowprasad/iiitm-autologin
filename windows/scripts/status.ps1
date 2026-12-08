Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

function Show-Dashboard {
    Clear-Host
    $cred      = Load-Credentials
    $state     = Get-State
    $task      = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
    $reachable = Test-CampusPortalReachable -TimeoutMs 1500
    $captive   = if ($reachable) { Test-CaptivePortalActive } else { $false }
    $ncsiVal   = Get-NcsiActiveProbingValue

    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host '   IIITM-AutoLogin Status & Control Panel                   ' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ''

    if ($null -ne $cred) {
        Write-Host "  Saved User        : $($cred.UserName)"
    } else {
        Write-Host '  Saved User        : (none - run install.bat)' -ForegroundColor Yellow
    }

    if ($null -ne $task) {
        Write-Host "  Scheduled Task    : Installed ($($task.State))" -ForegroundColor Green
    } else {
        Write-Host '  Scheduled Task    : Not installed' -ForegroundColor Yellow
    }

    if ($reachable) {
        Write-Host '  Campus Portal     : Reachable (on campus network)' -ForegroundColor Green
        if ($captive) {
            Write-Host '  Internet Access   : Blocked by portal (not signed in)' -ForegroundColor Yellow
        } else {
            Write-Host '  Internet Access   : Active (signed in)' -ForegroundColor Green
        }
    } else {
        Write-Host '  Campus Portal     : Unreachable (off campus or offline)' -ForegroundColor DarkGray
    }

    if ($state.AuthPaused) {
        Write-Host "  Auto-Login State  : PAUSED (2 auth failures: $($state.LastFailureMessage))" -ForegroundColor Red
    } else {
        Write-Host '  Auto-Login State  : Active' -ForegroundColor Green
    }

    if ($ncsiVal -eq 0) {
        Write-Host '  Browser Popup     : Suppressed (EnableActiveProbing = 0)' -ForegroundColor Green
    } elseif ($ncsiVal -eq 1) {
        Write-Host '  Browser Popup     : Windows Default (EnableActiveProbing = 1)' -ForegroundColor Yellow
    } else {
        Write-Host '  Browser Popup     : Unknown' -ForegroundColor DarkGray
    }

    if (-not [string]::IsNullOrWhiteSpace($state.LastLoginTime)) {
        Write-Host "  Last Sign-In      : $($state.LastLoginTime) ($($state.LastResult))"
    }

    Write-Host ''
    Write-Host 'Recent log entries:' -ForegroundColor DarkCyan
    $logPath = Get-LogPath
    if (Test-Path -LiteralPath $logPath) {
        $tail = Get-Content -LiteralPath $logPath -Tail 8 -ErrorAction SilentlyContinue
        foreach ($line in $tail) {
            Write-Host "  $line" -ForegroundColor Gray
        }
    } else {
        Write-Host '  (no log entries yet)' -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host 'Actions:' -ForegroundColor Cyan
    Write-Host '  [1] Sign in now (force)'
    Write-Host '  [2] Sign out'
    Write-Host '  [3] Update username / password'
    Write-Host '  [4] Toggle Windows browser-popup suppression'
    Write-Host '  [5] View full log'
    Write-Host '  [Q] Quit'
    Write-Host ''
}

function Update-CredentialsInteractive {
    Write-Host ''
    $username = (Read-Host 'New Institute Username (e.g. imt_2022001)').Trim()
    if ([string]::IsNullOrWhiteSpace($username)) {
        Write-Host 'Cancelled (empty username).' -ForegroundColor Yellow
        return
    }
    $secPass = Read-Host 'New Institute Password (input hidden)' -AsSecureString
    if ($null -eq $secPass -or $secPass.Length -eq 0) {
        Write-Host 'Cancelled (empty password).' -ForegroundColor Yellow
        return
    }

    Save-Credentials -Username $username -PasswordSecureString $secPass
    Clear-AuthPause
    Write-Log -Level 'INFO' -Message "Updated saved credentials for $username."
    Write-Host '[OK] Credentials updated and circuit breaker reset.' -ForegroundColor Green

    if (Test-CampusPortalReachable -TimeoutMs 2000) {
        Write-Host 'Testing sign-in now...' -ForegroundColor Cyan
        & (Join-Path $PSScriptRoot 'autologin.ps1') -Force -Retries 1
    }
}

function Toggle-PopupInteractive {
    $current = Get-NcsiActiveProbingValue
    $targetMode = if ($current -eq 0) { 'Enable' } else { 'Disable' }

    Write-Host ''
    if ($targetMode -eq 'Disable') {
        Write-Host 'Switching to SUPPRESSED (EnableActiveProbing = 0):' -ForegroundColor Cyan
        Write-Host '  * Stops Windows from auto-opening your browser on login.'
        Write-Host '  * On public Wi-Fi (hotels/airports), open a browser manually to log in.'
    } else {
        Write-Host 'Restoring WINDOWS DEFAULT (EnableActiveProbing = 1):' -ForegroundColor Yellow
        Write-Host '  * Public Wi-Fi captive portals will auto-open your browser again.'
        Write-Host '  * On campus, Windows may occasionally open a tab before auto-login finishes.'
    }

    $confirm = Read-Host "Proceed to $targetMode browser popup suppression? (Requires Admin UAC) [Y/n]"
    if ($confirm -match '^[Nn]') {
        Write-Host 'No changes made.' -ForegroundColor Yellow
        return
    }

    & (Join-Path $PSScriptRoot 'toggle-popup.ps1') -Mode $targetMode -StateFile (Get-StatePath)
    $code = $LASTEXITCODE
    if ($code -eq 0) {
        Write-Host "[OK] Browser popup setting updated ($targetMode)." -ForegroundColor Green
    } elseif ($code -eq 2) {
        Write-Host '[WARN] Administrator prompt cancelled.' -ForegroundColor Yellow
    } else {
        Write-Host '[ERROR] Failed to update setting.' -ForegroundColor Red
    }
}

while ($true) {
    Show-Dashboard
    $choice = (Read-Host 'Choose an option').Trim().ToUpperInvariant()

    switch ($choice) {
        '1' {
            Write-Host ''
            & (Join-Path $PSScriptRoot 'autologin.ps1') -Force -Retries 1
            $null = Read-Host 'Press Enter to continue'
        }
        '2' {
            Write-Host ''
            & (Join-Path $PSScriptRoot 'autologin.ps1') -Logout
            $null = Read-Host 'Press Enter to continue'
        }
        '3' {
            Update-CredentialsInteractive
            $null = Read-Host 'Press Enter to continue'
        }
        '4' {
            Toggle-PopupInteractive
            $null = Read-Host 'Press Enter to continue'
        }
        '5' {
            Write-Host ''
            $logPath = Get-LogPath
            if (Test-Path -LiteralPath $logPath) {
                Get-Content -LiteralPath $logPath
            } else {
                Write-Host '(no log file yet)'
            }
            Write-Host ''
            $null = Read-Host 'Press Enter to continue'
        }
        'Q' {
            exit 0
        }
        default {
            Write-Host 'Invalid choice.' -ForegroundColor Yellow
            Start-Sleep -Seconds 1
        }
    }
}
