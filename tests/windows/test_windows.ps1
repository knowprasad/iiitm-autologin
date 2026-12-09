Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot    = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$scriptsDir  = Join-Path $repoRoot 'windows\scripts'
$tempDataDir = Join-Path ([System.IO.Path]::GetTempPath()) ("iiitm-autologin-test-" + [guid]::NewGuid().ToString('N'))

$passed = 0
$failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "  [PASS] $Message" -ForegroundColor Green
        $script:passed++
    } else {
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
        $script:failed++
    }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -eq $Expected) {
        Write-Host "  [PASS] $Message" -ForegroundColor Green
        $script:passed++
    } else {
        Write-Host "  [FAIL] $Message (Expected: '$Expected', Actual: '$Actual')" -ForegroundColor Red
        $script:failed++
    }
}

try {
    Write-Host 'Running Windows automated tests...' -ForegroundColor Cyan

    # 1. AST syntax check on root install.ps1 / uninstall.ps1 and all .ps1 files under windows/scripts
    $psFiles = @(Get-Item -LiteralPath (Join-Path $repoRoot 'install.ps1')) + @(Get-Item -LiteralPath (Join-Path $repoRoot 'uninstall.ps1')) + @(Get-ChildItem -LiteralPath $scriptsDir -Filter '*.ps1')
    Assert-True ($psFiles.Count -ge 9) "Found $($psFiles.Count) PowerShell scripts (root + windows/scripts)"
    foreach ($f in $psFiles) {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
        Assert-Equal $errors.Count 0 "Syntax check clean for $($f.FullName.Substring($repoRoot.Length + 1))"
    }

    # Load common.ps1 in isolated temp data dir
    $env:IIITM_AUTOLOGIN_DATA_DIR = $tempDataDir
    . (Join-Path $scriptsDir 'common.ps1')

    # 2. Format-SophosUsername tests
    Assert-Equal (Format-SophosUsername -Username 'imt_2022001') 'imt_2022001' 'Plain username unchanged'
    Assert-Equal (Format-SophosUsername -Username "o'connor") "o''connor" 'Single quote doubled in username'
    Assert-Equal (Format-SophosUsername -Username "a'b'c") "a''b''c" 'Multiple single quotes doubled in username'

    # 3. Build-SophosFormBody tests
    $loginBody = Build-SophosFormBody -Mode 191 -Username "o'connor" -Password 'p&w=+%#'' 1' -EpochMs 1700000000000
    Assert-Equal $loginBody 'mode=191&username=o%27%27connor&password=p%26w%3D%2B%25%23%27%201&a=1700000000000&producttype=0' 'Login form body URL-encodes special chars and doubles quotes'

    $logoutBody = Build-SophosFormBody -Mode 193 -Username 'imt_2022001' -Password 'ignored' -EpochMs 1700000000001
    Assert-Equal $logoutBody 'mode=193&username=imt_2022001&a=1700000000001&producttype=0' 'Logout form body omits password parameter'
    Assert-True (-not $logoutBody.Contains('password=')) 'Logout body does not contain password='

    # 4. Parse-SophosXmlResponse tests
    $liveXml = '<?xml version="1.0" encoding="UTF-8"?><requestresponse><status>LIVE</status><message>You are signed in as {username}</message></requestresponse>'
    $parsedLive = Parse-SophosXmlResponse -XmlText $liveXml
    Assert-Equal $parsedLive.Status 'LIVE' 'Parsed LIVE status'
    Assert-True $parsedLive.IsSuccess 'LIVE marks IsSuccess = true'
    Assert-Equal $parsedLive.Message 'You are signed in as {username}' 'Parsed LIVE message'

    $loginXml = '<requestresponse><status>LOGIN</status><message>Login failed. Invalid user name/password.</message></requestresponse>'
    $parsedFail = Parse-SophosXmlResponse -XmlText $loginXml
    Assert-Equal $parsedFail.Status 'LOGIN' 'Parsed LOGIN rejection status'
    Assert-True (-not $parsedFail.IsSuccess) 'LOGIN marks IsSuccess = false'
    Assert-Equal $parsedFail.Message 'Login failed. Invalid user name/password.' 'Parsed LOGIN error message'

    $badHtml = '<html><body>502 Bad Gateway</body></html>'
    $parsedHtml = Parse-SophosXmlResponse -XmlText $badHtml
    Assert-Equal $parsedHtml.Status 'PARSE_ERROR' 'Malformed/HTML response returns PARSE_ERROR'
    Assert-True (-not $parsedHtml.IsSuccess) 'HTML response marks IsSuccess = false'

    # 5. DPAPI Save-Credentials / Load-Credentials round-trip
    $secretPlain = 'MyS3cret!Pass&123'
    $sec = ConvertTo-SecureString -String $secretPlain -AsPlainText -Force
    Save-Credentials -Username 'imt_2022001' -PasswordSecureString $sec
    $credRaw = Get-Content -LiteralPath (Get-CredPath) -Raw
    Assert-True (-not $credRaw.Contains($secretPlain)) 'Encrypted DPAPI XML does not contain plaintext password'

    $loaded = Load-Credentials
    Assert-True ($null -ne $loaded) 'Load-Credentials returned PSCredential'
    Assert-Equal $loaded.UserName 'imt_2022001' 'Loaded username matches'
    Assert-Equal (Get-PlainPassword -Credential $loaded) $secretPlain 'Decrypted password matches original'

    # 6. Circuit-breaker state transitions
    $s1 = Record-AuthFailure -Message 'Bad pass 1' -MaxFailures 2
    Assert-Equal ([int]$s1.FailureCount) 1 '1st failure increments FailureCount to 1'
    Assert-True (-not [bool]$s1.AuthPaused) '1st failure does not pause auto-login'

    $s2 = Record-AuthFailure -Message 'Bad pass 2' -MaxFailures 2
    Assert-Equal ([int]$s2.FailureCount) 2 '2nd failure increments FailureCount to 2'
    Assert-True ([bool]$s2.AuthPaused) '2nd failure trips AuthPaused circuit breaker'

    Record-AuthSuccess -Message 'Signed in'
    $s3 = Get-State
    Assert-Equal ([int]$s3.FailureCount) 0 'Record-AuthSuccess resets FailureCount to 0'
    Assert-True (-not [bool]$s3.AuthPaused) 'Record-AuthSuccess clears AuthPaused'

    $null = Record-AuthFailure -Message 'Fail A' -MaxFailures 2
    $null = Record-AuthFailure -Message 'Fail B' -MaxFailures 2
    Clear-AuthPause
    $s4 = Get-State
    Assert-Equal ([int]$s4.FailureCount) 0 'Clear-AuthPause resets FailureCount to 0'
    Assert-True (-not [bool]$s4.AuthPaused) 'Clear-AuthPause clears AuthPaused'

    # 7. Off-campus / autologin script behavior when AuthPaused is true (must exit 0 without hitting network)
    $null = Record-AuthFailure -Message 'Fail 1' -MaxFailures 2
    $null = Record-AuthFailure -Message 'Fail 2' -MaxFailures 2
    & (Join-Path $scriptsDir 'autologin.ps1') -Silent -Retries 1
    Assert-Equal $LASTEXITCODE 0 'autologin.ps1 exits 0 cleanly when AuthPaused is true'

    # 8. run-hidden.vbs must wait synchronously (, 0, True) so Task Scheduler IgnoreNew prevents overlap
    $vbsContent = Get-Content -LiteralPath (Join-Path $scriptsDir 'run-hidden.vbs') -Raw
    Assert-True ($vbsContent -match ',\s*0,\s*True') 'run-hidden.vbs waits for PowerShell completion (, 0, True)'
    Assert-True (-not ($vbsContent -match ',\s*0,\s*False')) 'run-hidden.vbs does not fire-and-forget (, 0, False)'

    # 9. Single-instance mutex skips concurrent invocation cleanly
    Clear-AuthPause
    $mutexName = Get-InstanceMutexName
    $acquiredEvent = New-Object System.Threading.ManualResetEventSlim($false)
    $releaseEvent  = New-Object System.Threading.ManualResetEventSlim($false)
    $holderPS = [PowerShell]::Create()
    $null = $holderPS.AddScript({
        param($name, $acq, $rel)
        $m = New-Object System.Threading.Mutex($false, $name)
        $got = $m.WaitOne(0, $false)
        $acq.Set()
        $rel.Wait()
        if ($got) { $m.ReleaseMutex() }
        $m.Dispose()
    }).AddArgument($mutexName).AddArgument($acquiredEvent).AddArgument($releaseEvent)
    $asyncHolder = $holderPS.BeginInvoke()
    $null = $acquiredEvent.Wait(5000)

    try {
        & (Join-Path $scriptsDir 'autologin.ps1') -Silent -Retries 1
        Assert-Equal $LASTEXITCODE 0 'Concurrent autologin.ps1 exits 0 when mutex is already held'
        $logText = Get-Content -LiteralPath (Get-LogPath) -Raw
        Assert-True ($logText -match 'already in progress') 'Concurrent autologin.ps1 logs single-instance skip message'
    } finally {
        $releaseEvent.Set()
        $holderPS.EndInvoke($asyncHolder)
        $holderPS.Dispose()
        $acquiredEvent.Dispose()
        $releaseEvent.Dispose()
    }

    # 10. User PATH string add/remove helpers (idempotent, case-insensitive, preserves other entries)
    $p1 = Add-PathEntryString -PathString 'C:\Tools;D:\Apps' -Entry 'C:\Users\me\AppData\Local\IIITM-AutoLogin\bin'
    Assert-Equal $p1 'C:\Tools;D:\Apps;C:\Users\me\AppData\Local\IIITM-AutoLogin\bin' 'Add-PathEntryString appends new directory'
    $p2 = Add-PathEntryString -PathString $p1 -Entry 'c:\users\me\appdata\local\iiitm-autologin\bin\'
    Assert-Equal $p2 $p1 'Add-PathEntryString does not duplicate on case/trailing-slash difference'
    $p3 = Remove-PathEntryString -PathString $p1 -Entry 'C:\Users\me\AppData\Local\IIITM-AutoLogin\bin\'
    Assert-Equal $p3 'C:\Tools;D:\Apps' 'Remove-PathEntryString removes target and preserves all other entries'

} finally {
    Remove-Item Env:\IIITM_AUTOLOGIN_DATA_DIR -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $tempDataDir) {
        Remove-Item -LiteralPath $tempDataDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Windows Test Summary: $passed passed, $failed failed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
if ($failed -gt 0) { exit 1 } else { exit 0 }
