param(
    [switch]$Force,
    [switch]$Logout,
    [switch]$Silent,
    [int]$Retries = 3,
    [int]$RetryDelaySeconds = 3
)

Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

function Write-Out {
    param([string]$Text)
    if (-not $Silent) {
        Write-Host $Text
    }
}

$mutexName    = Get-InstanceMutexName
$mutex        = New-Object System.Threading.Mutex($false, $mutexName)
$lockAcquired = $false

try {
    try {
        $lockAcquired = $mutex.WaitOne(0, $false)
    } catch [System.Threading.AbandonedMutexException] {
        $lockAcquired = $true
    }

    if (-not $lockAcquired) {
        $msg = 'Another login attempt is already in progress; skipping.'
        Write-Log -Level 'INFO' -Message $msg
        Write-Out $msg
        exit 0
    }

    $cred = Load-Credentials
    if ($null -eq $cred) {
        $msg = 'No saved credentials found. Run install.bat or status.bat to configure your account.'
        Write-Log -Level 'WARN' -Message $msg
        Write-Out $msg
        exit 1
    }

    $username = $cred.UserName

    if ($Logout) {
        if (-not (Test-CampusPortalReachable -TimeoutMs 2500)) {
            $msg = 'Campus portal unreachable (off campus or disconnected).'
            Write-Log -Level 'INFO' -Message $msg
            Write-Out $msg
            exit 0
        }
        $res = Invoke-SophosLogout -Username $username
        $logMsg = "Logout ($($res.Status)): $($res.Message)"
        Write-Log -Level 'INFO' -Message $logMsg
        Write-Out $logMsg
        if ($res.Status -eq 'LOGIN' -or $res.Status -eq 'LOGOUT' -or $res.Raw -match '<status>') {
            exit 0
        }
        exit 1
    }

    $state = Get-State
    if ($state.AuthPaused -and (-not $Force)) {
        $msg = "Auto-login paused after repeated authentication failures ($($state.LastFailureMessage)). Run status.bat to update credentials."
        Write-Log -Level 'WARN' -Message $msg
        Write-Out $msg
        exit 0
    }

    if ($Retries -lt 1) { $Retries = 1 }

    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        if (-not (Test-CampusPortalReachable -TimeoutMs 2000)) {
            if ($attempt -lt $Retries) {
                Start-Sleep -Seconds $RetryDelaySeconds
                continue
            }
            $msg = 'Campus portal unreachable (off campus or network still offline).'
            Write-Log -Level 'INFO' -Message $msg
            Write-Out $msg
            exit 0
        }

        if ((-not $Force) -and (-not (Test-CaptivePortalActive))) {
            $msg = 'Already authenticated (internet connectivity active).'
            Write-Log -Level 'INFO' -Message $msg
            Write-Out $msg
            exit 0
        }

        $passwordPlain = Get-PlainPassword -Credential $cred
        $res = Invoke-SophosLogin -Username $username -PasswordPlain $passwordPlain

        if ($res.IsSuccess) {
            $msgText = if ([string]::IsNullOrWhiteSpace($res.Message)) { "Signed in as $username" } else { $res.Message }
            Record-AuthSuccess -Message $msgText
            Write-Log -Level 'INFO' -Message "Signed in ($username): $msgText"
            Write-Out "Signed in: $msgText"
            exit 0
        }

        if ($res.Status -eq 'LOGIN') {
            $errText = if ([string]::IsNullOrWhiteSpace($res.Message)) { 'Credentials rejected by Sophos portal' } else { $res.Message }
            $newState = Record-AuthFailure -Message $errText -MaxFailures 2
            if ($newState.AuthPaused) {
                Write-Log -Level 'ERROR' -Message "Login rejected ($errText). Circuit breaker tripped; auto-login paused until credentials are updated."
            } else {
                Write-Log -Level 'ERROR' -Message "Login rejected ($errText). Failure $($newState.FailureCount) of 2."
            }
            Write-Out "Login rejected: $errText"
            exit 1
        }

        Write-Log -Level 'WARN' -Message "Attempt $attempt/$Retries failed ($($res.Status)): $($res.Message)"
        if ($attempt -lt $Retries) {
            Start-Sleep -Seconds $RetryDelaySeconds
        } else {
            Write-Out "Sign-in failed ($($res.Status)): $($res.Message)"
            exit 1
        }
    }

    exit 0
} finally {
    if ($lockAcquired) {
        try { $mutex.ReleaseMutex() } catch {}
    }
    if ($null -ne $mutex) {
        $mutex.Dispose()
    }
}
