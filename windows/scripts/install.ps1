Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

function Write-Banner {
    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host '   ABV-IIITM Gwalior Campus Auto-Login Installer (Windows)  ' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'This setup will:'
    Write-Host '  1. Save your campus LDAP login encrypted (Windows DPAPI)'
    Write-Host '  2. Install silent background scripts into your local AppData'
    Write-Host '  3. Optionally disable Windows captive-portal browser popups'
    Write-Host '  4. Register an automatic background task (boot/wake/network)'
    Write-Host ''
}

function Prompt-CredentialsAndVerify {
    $onCampus = Test-CampusPortalReachable -TimeoutMs 2500
    if ($onCampus) {
        Write-Host '[OK] Campus portal (gateway.iiitm.ac.in:8090) is reachable.' -ForegroundColor Green
    } else {
        Write-Host '[INFO] Campus portal is currently unreachable (you appear off-campus).' -ForegroundColor Yellow
        Write-Host '       Credentials will be saved now and verified next time you connect.' -ForegroundColor Yellow
    }
    Write-Host ''

    while ($true) {
        $username = (Read-Host 'Institute Username (e.g. imt_2022001)').Trim()
        if ([string]::IsNullOrWhiteSpace($username)) {
            Write-Host 'Username cannot be empty. Please try again.' -ForegroundColor Red
            continue
        }

        $secPass = Read-Host 'Institute Password (input hidden)' -AsSecureString
        if ($null -eq $secPass -or $secPass.Length -eq 0) {
            Write-Host 'Password cannot be empty. Please try again.' -ForegroundColor Red
            continue
        }

        if (-not $onCampus) {
            return [PSCustomObject]@{ Username = $username; PasswordSecure = $secPass }
        }

        Write-Host 'Verifying credentials with campus firewall...' -ForegroundColor Cyan
        $bstr  = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
        $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

        $res = Invoke-SophosLogin -Username $username -PasswordPlain $plain
        if ($res.IsSuccess) {
            $msg = if ([string]::IsNullOrWhiteSpace($res.Message)) { "Signed in as $username" } else { $res.Message }
            Write-Host "[OK] Verified! $msg" -ForegroundColor Green
            Record-AuthSuccess -Message $msg
            return [PSCustomObject]@{ Username = $username; PasswordSecure = $secPass }
        }

        if ($res.Status -eq 'LOGIN') {
            Write-Host "[ERROR] Portal rejected login: $($res.Message)" -ForegroundColor Red
            $retry = Read-Host 'Re-enter credentials? [Y/n]'
            if ($retry -match '^[Nn]') {
                return [PSCustomObject]@{ Username = $username; PasswordSecure = $secPass }
            }
            continue
        }

        Write-Host "[WARN] Could not verify ($($res.Status)): $($res.Message)" -ForegroundColor Yellow
        $saveAnyway = Read-Host 'Save these credentials anyway? [Y/n]'
        if (-not ($saveAnyway -match '^[Nn]')) {
            return [PSCustomObject]@{ Username = $username; PasswordSecure = $secPass }
        }
    }
}

function Install-AppFiles {
    $dataDir = Initialize-DataDir
    $appDir  = Get-AppDir

    $filesToCopy = @(
        'common.ps1',
        'autologin.ps1',
        'run-hidden.vbs',
        'toggle-popup.ps1',
        'status.ps1',
        'uninstall.ps1',
        'cli.ps1'
    )

    foreach ($file in $filesToCopy) {
        $src = Join-Path $PSScriptRoot $file
        $dst = Join-Path $appDir $file
        Copy-Item -LiteralPath $src -Destination $dst -Force
    }

    $binDir = Get-BinDir
    if (-not (Test-Path -LiteralPath $binDir)) {
        New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    }
    $cliCmd = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0..\app\cli.ps1`" %*`r`n"
    Set-Content -LiteralPath (Join-Path $binDir 'iiitm-autologin.cmd') -Value $cliCmd -Encoding ASCII -NoNewline
    Add-UserPathEntry -Directory $binDir

    $statusBat = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0app\status.ps1`"`r`n"
    $uninstallBat = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0app\uninstall.ps1`"`r`npause`r`n"
    Set-Content -LiteralPath (Join-Path $dataDir 'status.bat') -Value $statusBat -Encoding ASCII -NoNewline
    Set-Content -LiteralPath (Join-Path $dataDir 'uninstall.bat') -Value $uninstallBat -Encoding ASCII -NoNewline

    return $appDir
}

function Prompt-PopupSuppression {
    $currentVal = Get-NcsiActiveProbingValue
    Write-Host ''
    Write-Host '------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host '  Browser Auto-Popup Suppression (Recommended: Default [Y]) ' -ForegroundColor Cyan
    Write-Host '------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host 'Every morning, Windows detects the college portal before our'
    Write-Host 'script finishes signing in and forces your browser open,'
    Write-Host 'hijacking all your restored tabs.'
    Write-Host ''
    Write-Host '  [Y] Default - Disable Windows captive-portal browser popup:' -ForegroundColor Green
    Write-Host '      * Stops Windows from EVER auto-opening your browser on login'
    Write-Host '        (100% eliminates tab hijacking).'
    Write-Host '      * Requires one Administrator (UAC) confirmation right now.'
    Write-Host '      * Side effect: On public Wi-Fi (hotels/airports), you open'
    Write-Host '        a browser tab manually to sign in, and the taskbar icon'
    Write-Host '        may briefly show a globe until web traffic flows.'
    Write-Host '      * Fully reversible anytime via status.bat or uninstall.bat.'
    Write-Host ''
    Write-Host '  [N] Skip - Keep Windows default behavior:' -ForegroundColor Yellow
    Write-Host '      * No Administrator prompt needed; public Wi-Fi still'
    Write-Host '        auto-opens a browser tab.'
    Write-Host '      * Trade-off: On some boots Windows may still beat the'
    Write-Host '        background script by ~0.5s and open a browser tab.'
    Write-Host ''

    if ($currentVal -eq 0) {
        Write-Host 'Current Windows setting: Browser auto-popup is ALREADY disabled (0).' -ForegroundColor Green
    }

    $choice = Read-Host 'Disable Windows captive-portal browser popup? [Y/n]'
    if ($choice -match '^[Nn]') {
        Write-Host '[INFO] Keeping Windows default captive-portal behavior.' -ForegroundColor Yellow
        return $false
    }

    $toggleScript = Join-Path (Get-AppDir) 'toggle-popup.ps1'
    $statePath    = Get-StatePath
    & $toggleScript -Mode 'Disable' -StateFile $statePath
    $code = $LASTEXITCODE
    if ($code -eq 0) {
        Write-Host '[OK] Windows captive-portal browser popup disabled.' -ForegroundColor Green
        return $true
    } elseif ($code -eq 2) {
        Write-Host '[WARN] Administrator prompt was cancelled. Keeping Windows default for now.' -ForegroundColor Yellow
        Write-Host '       You can enable this anytime later from status.bat.' -ForegroundColor Yellow
        return $false
    } else {
        Write-Host '[WARN] Could not update registry setting. Continuing without it.' -ForegroundColor Yellow
        return $false
    }
}

function Register-AutoLoginTask {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppDir
    )

    $vbsPath = Join-Path $AppDir 'run-hidden.vbs'
    $userId  = "$env:USERDOMAIN\$env:USERNAME"
    if ([string]::IsNullOrWhiteSpace($env:USERDOMAIN)) {
        $userId = $env:USERNAME
    }

    $escUser = [System.Security.SecurityElement]::Escape($userId)
    $escArgs = [System.Security.SecurityElement]::Escape("//B //Nologo `"$vbsPath`"")

    $qWake = [System.Security.SecurityElement]::Escape("*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and (EventID=1)]]")
    $qNet  = [System.Security.SecurityElement]::Escape("*[System[(EventID=10000)]]")
    $qNcsi = [System.Security.SecurityElement]::Escape("*[System[(EventID=4038)]]")
    $startBoundary = (Get-Date).AddMinutes(1).ToString('yyyy-MM-ddTHH:mm:ss')

    $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Silent background login for ABV-IIITM Gwalior campus Sophos portal.</Description>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$escUser</UserId>
    </LogonTrigger>
    <SessionStateChangeTrigger>
      <Enabled>true</Enabled>
      <UserId>$escUser</UserId>
      <StateChange>SessionUnlock</StateChange>
    </SessionStateChangeTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="System"&gt;&lt;Select Path="System"&gt;$qWake&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;$qNet&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NCSI/Operational"&gt;&lt;Select Path="Microsoft-Windows-NCSI/Operational"&gt;$qNcsi&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT15M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>$startBoundary</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$escUser</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>true</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <DisallowStartOnRemoteAppSession>false</DisallowStartOnRemoteAppSession>
    <UseUnifiedSchedulingEngine>true</UseUnifiedSchedulingEngine>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>wscript.exe</Command>
      <Arguments>$escArgs</Arguments>
    </Exec>
  </Actions>
</Task>
"@

    $null = Register-ScheduledTask -TaskName $script:TaskName -Xml $xml -Force
}

Write-Banner
$credInfo = Prompt-CredentialsAndVerify
Save-Credentials -Username $credInfo.Username -PasswordSecureString $credInfo.PasswordSecure
Clear-AuthPause
$appDir = Install-AppFiles
$null = Prompt-PopupSuppression

Write-Host ''
Write-Host 'Registering Windows Scheduled Task (IIITM-AutoLogin)...' -ForegroundColor Cyan
try {
    Register-AutoLoginTask -AppDir $appDir
    Write-Host '[OK] Scheduled Task registered.' -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to register Scheduled Task: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Log -Level 'INFO' -Message "Installed IIITM-AutoLogin for user $($credInfo.Username)."

Write-Host ''
Write-Host '============================================================' -ForegroundColor Green
Write-Host '   Setup Complete!                                          ' -ForegroundColor Green
Write-Host '============================================================' -ForegroundColor Green
Write-Host "Installed folder : $(Get-DataDir)"
Write-Host "Task name        : $($script:TaskName) (runs silently, no window)"
Write-Host ''
Write-Host 'What happens now:'
Write-Host '  * Whenever you boot, unlock, wake up, or plug in Ethernet/Wi-Fi,'
Write-Host '    Windows signs you in silently in the background.'
Write-Host '  * In any new terminal (PowerShell or CMD), you can run:'
Write-Host '      iiitm-autologin status' -ForegroundColor Cyan
Write-Host '      iiitm-autologin uninstall' -ForegroundColor Cyan
Write-Host '  * Or press Win + R and run %LOCALAPPDATA%\IIITM-AutoLogin\status.bat'
Write-Host ''
