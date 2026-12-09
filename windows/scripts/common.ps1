# Shared helpers for IIITM-AutoLogin (Windows PowerShell 5.1 compatible)
Set-StrictMode -Version Latest

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$script:PortalHost          = 'gateway.iiitm.ac.in'
$script:PortalPort          = 8090
$script:PortalBaseUrl       = 'https://gateway.iiitm.ac.in:8090'
$script:ConnectTestUrl      = 'http://www.msftconnecttest.com/connecttest.txt'
$script:ConnectTestExpected = 'Microsoft Connect Test'
$script:TaskName            = 'IIITM-AutoLogin'
$script:NcsiRegPath         = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'

function Get-DataDir {
    if (-not [string]::IsNullOrWhiteSpace($env:IIITM_AUTOLOGIN_DATA_DIR)) {
        return $env:IIITM_AUTOLOGIN_DATA_DIR
    }
    return (Join-Path $env:LOCALAPPDATA 'IIITM-AutoLogin')
}

function Get-AppDir {
    return (Join-Path (Get-DataDir) 'app')
}

function Get-BinDir {
    return (Join-Path (Get-DataDir) 'bin')
}

function Get-CredPath {
    return (Join-Path (Get-DataDir) 'credentials.xml')
}

function Get-StatePath {
    return (Join-Path (Get-DataDir) 'state.json')
}

function Get-LogPath {
    return (Join-Path (Get-DataDir) 'autologin.log')
}

function Get-InstanceMutexName {
    $norm = (Get-DataDir).TrimEnd('\', '/').ToLowerInvariant()
    $sha  = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($norm)
        $hash  = $sha.ComputeHash($bytes)
        $hex   = ([System.BitConverter]::ToString($hash)).Replace('-', '').Substring(0, 16)
        return "Local\IIITM-AutoLogin-$hex"
    } finally {
        $sha.Dispose()
    }
}

function Initialize-DataDir {
    $dataDir = Get-DataDir
    if (-not (Test-Path -LiteralPath $dataDir)) {
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    }
    $appDir = Get-AppDir
    if (-not (Test-Path -LiteralPath $appDir)) {
        New-Item -ItemType Directory -Path $appDir -Force | Out-Null
    }
    return $dataDir
}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )

    try {
        $null = Initialize-DataDir
        $logPath = Get-LogPath
        if (Test-Path -LiteralPath $logPath) {
            $info = Get-Item -LiteralPath $logPath -ErrorAction SilentlyContinue
            if ($null -ne $info -and $info.Length -gt 102400) {
                $oldPath = "$logPath.old"
                if (Test-Path -LiteralPath $oldPath) {
                    Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue
                }
                Move-Item -LiteralPath $logPath -Destination $oldPath -Force -ErrorAction SilentlyContinue
            }
        }
        $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        $line = "[$ts] [$Level] $Message"
        Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
    } catch {
        # Never fail auth because logging couldn't write
    }
}

function Format-SophosUsername {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Username
    )
    return $Username.Replace("'", "''")
}

function ConvertTo-UrlEncoded {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )
    # Match RFC 3986 unreserved set consistently across .NET 4.x and Bash url_encode
    return [System.Uri]::EscapeDataString($Value).Replace("'", '%27')
}

function Build-SophosFormBody {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Mode,
        [Parameter(Mandatory = $true)]
        [string]$Username,
        [string]$Password = '',
        [Nullable[Int64]]$EpochMs = $null
    )

    if ($null -eq $EpochMs) {
        $EpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    }

    $formattedUser = Format-SophosUsername -Username $Username
    $encodedUser   = ConvertTo-UrlEncoded -Value $formattedUser

    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add("mode=$Mode")
    $parts.Add("username=$encodedUser")
    if ($Mode -ne 193) {
        $encodedPass = ConvertTo-UrlEncoded -Value $Password
        $parts.Add("password=$encodedPass")
    }
    $parts.Add("a=$EpochMs")
    $parts.Add("producttype=0")

    return ($parts -join '&')
}

function Parse-SophosXmlResponse {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$XmlText
    )

    if ([string]::IsNullOrWhiteSpace($XmlText)) {
        return [PSCustomObject]@{
            Status    = 'PARSE_ERROR'
            Message   = 'Empty response from firewall'
            IsSuccess = $false
            Raw       = $XmlText
        }
    }

    try {
        [xml]$doc = $XmlText.Trim()
        if ($null -eq $doc -or $null -eq $doc.DocumentElement) {
            throw 'Missing XML root element'
        }

        $statusNodes = $doc.GetElementsByTagName('status')
        $msgNodes    = $doc.GetElementsByTagName('message')

        $status = ''
        if ($null -ne $statusNodes -and $statusNodes.Count -gt 0) {
            $status = ($statusNodes.Item(0).InnerText).Trim()
        }

        $message = ''
        if ($null -ne $msgNodes -and $msgNodes.Count -gt 0) {
            $message = ($msgNodes.Item(0).InnerText).Trim()
        }

        if ([string]::IsNullOrWhiteSpace($status)) {
            return [PSCustomObject]@{
                Status    = 'PARSE_ERROR'
                Message   = 'XML response missing <status> tag'
                IsSuccess = $false
                Raw       = $XmlText
            }
        }

        return [PSCustomObject]@{
            Status    = $status
            Message   = $message
            IsSuccess = ($status -eq 'LIVE')
            Raw       = $XmlText
        }
    } catch {
        return [PSCustomObject]@{
            Status    = 'PARSE_ERROR'
            Message   = "Invalid XML response: $($_.Exception.Message)"
            IsSuccess = $false
            Raw       = $XmlText
        }
    }
}

function Save-Credentials {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Username,
        [Parameter(Mandatory = $true)]
        [System.Security.SecureString]$PasswordSecureString
    )

    $null = Initialize-DataDir
    $cred = New-Object System.Management.Automation.PSCredential($Username, $PasswordSecureString)
    $credPath = Get-CredPath
    $cred | Export-Clixml -Path $credPath -Force
}

function Load-Credentials {
    $credPath = Get-CredPath
    if (-not (Test-Path -LiteralPath $credPath)) {
        return $null
    }
    try {
        $cred = Import-Clixml -Path $credPath
        return $cred
    } catch {
        Write-Log -Level 'ERROR' -Message "Failed to decrypt saved credentials: $($_.Exception.Message)"
        return $null
    }
}

function Get-PlainPassword {
    param(
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )
    return $Credential.GetNetworkCredential().Password
}

function New-DefaultState {
    return [PSCustomObject]@{
        FailureCount       = 0
        AuthPaused         = $false
        LastFailureMessage = ''
        LastLoginTime      = ''
        LastResult         = ''
        NcsiModifiedByUs   = $false
        NcsiOriginalValue  = $null
    }
}

function Get-State {
    $statePath = Get-StatePath
    $default = New-DefaultState
    if (-not (Test-Path -LiteralPath $statePath)) {
        return $default
    }
    try {
        $raw = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $default
        }
        $parsed = $raw | ConvertFrom-Json
        foreach ($prop in $default.PSObject.Properties.Name) {
            if ($null -eq $parsed.PSObject.Properties[$prop]) {
                $parsed | Add-Member -MemberType NoteProperty -Name $prop -Value $default.$prop
            }
        }
        return $parsed
    } catch {
        return $default
    }
}

function Save-State {
    param(
        [Parameter(Mandatory = $true)]
        $State
    )
    $null = Initialize-DataDir
    $statePath = Get-StatePath
    $json = $State | ConvertTo-Json -Depth 4
    Set-Content -LiteralPath $statePath -Value $json -Encoding UTF8
}

function Record-AuthSuccess {
    param(
        [string]$Message = 'Signed in'
    )
    $state = Get-State
    $state.FailureCount       = 0
    $state.AuthPaused         = $false
    $state.LastFailureMessage = ''
    $state.LastLoginTime      = (Get-Date).ToString('o')
    $state.LastResult         = "LIVE: $Message"
    Save-State -State $state
}

function Record-AuthFailure {
    param(
        [string]$Message = 'Authentication rejected',
        [int]$MaxFailures = 2
    )
    $state = Get-State
    $state.FailureCount       = ([int]$state.FailureCount) + 1
    $state.LastFailureMessage = $Message
    $state.LastResult         = "REJECTED: $Message"
    if ($state.FailureCount -ge $MaxFailures) {
        $state.AuthPaused = $true
    }
    Save-State -State $state
    return $state
}

function Clear-AuthPause {
    $state = Get-State
    $state.FailureCount       = 0
    $state.AuthPaused         = $false
    $state.LastFailureMessage = ''
    Save-State -State $state
}

function Test-CampusPortalReachable {
    param(
        [int]$TimeoutMs = 2000
    )

    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async  = $client.BeginConnect($script:PortalHost, $script:PortalPort, $null, $null)
        $ok     = $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if (-not $ok) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $client) {
            try { $client.Close() } catch {}
        }
    }
}

function Test-CampusEthernetLocalOnly {
    try {
        $ipConfigs = Get-NetIPConfiguration -ErrorAction SilentlyContinue
        if ($null -eq $ipConfigs) { return $false }

        foreach ($cfg in $ipConfigs) {
            if ($null -eq $cfg.NetProfile) { continue }
            $suffix = ''
            if ($null -ne $cfg.DNSServer -and $null -ne $cfg.NetAdapter) {
                if ($cfg.NetAdapter.Status -ne 'Up') { continue }
            }
            $alias = $cfg.InterfaceAlias
            $adapter = Get-NetAdapter -Name $alias -ErrorAction SilentlyContinue
            if ($null -eq $adapter -or $adapter.Status -ne 'Up') { continue }

            $dnsClient = Get-DnsClient -InterfaceIndex $cfg.InterfaceIndex -ErrorAction SilentlyContinue
            if ($null -ne $dnsClient) {
                $suffix = $dnsClient.ConnectionSpecificSuffix
            }
            if ($suffix -match 'iiitm\.ac\.in') {
                $profile = Get-NetConnectionProfile -InterfaceIndex $cfg.InterfaceIndex -ErrorAction SilentlyContinue
                if ($null -ne $profile -and $profile.IPv4Connectivity -ne 'Internet') {
                    return $true
                }
            }
        }
    } catch {
        return $false
    }
    return $false
}

function Test-CaptivePortalActive {
    if (Test-CampusEthernetLocalOnly) {
        return $true
    }

    $req  = $null
    $resp = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create($script:ConnectTestUrl)
        $req.Method = 'GET'
        $req.AllowAutoRedirect = $false
        $req.Timeout = 4000
        $req.ReadWriteTimeout = 4000
        $req.UserAgent = 'Microsoft NCSI'

        $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        $code = [int]$resp.StatusCode
        if ($code -ne 200) {
            return $true
        }
        $stream = $resp.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream)
        $body   = $reader.ReadToEnd()
        $reader.Close()

        if ($body.Trim() -ne $script:ConnectTestExpected) {
            return $true
        }
        return $false
    } catch [System.Net.WebException] {
        # Redirects or interception or timeouts when portal is blocking traffic
        return $true
    } catch {
        return $true
    } finally {
        if ($null -ne $resp) {
            try { $resp.Close() } catch {}
        }
    }
}

function Invoke-SophosLogin {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Username,
        [Parameter(Mandatory = $true)]
        [string]$PasswordPlain
    )

    $body = Build-SophosFormBody -Mode 191 -Username $Username -Password $PasswordPlain
    $uri  = "$($script:PortalBaseUrl)/login.xml"

    try {
        $resp = Invoke-WebRequest -Uri $uri -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 10
        return (Parse-SophosXmlResponse -XmlText $resp.Content)
    } catch {
        return [PSCustomObject]@{
            Status    = 'NETWORK_ERROR'
            Message   = $_.Exception.Message
            IsSuccess = $false
            Raw       = ''
        }
    }
}

function Invoke-SophosLogout {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Username
    )

    $body = Build-SophosFormBody -Mode 193 -Username $Username
    $uri  = "$($script:PortalBaseUrl)/logout.xml"

    try {
        $resp = Invoke-WebRequest -Uri $uri -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 10
        $parsed = Parse-SophosXmlResponse -XmlText $resp.Content
        return $parsed
    } catch {
        return [PSCustomObject]@{
            Status    = 'NETWORK_ERROR'
            Message   = $_.Exception.Message
            IsSuccess = $false
            Raw       = ''
        }
    }
}

function Get-NcsiActiveProbingValue {
    try {
        if (-not (Test-Path -LiteralPath $script:NcsiRegPath)) {
            return $null
        }
        $props = Get-ItemProperty -LiteralPath $script:NcsiRegPath -Name 'EnableActiveProbing' -ErrorAction SilentlyContinue
        if ($null -eq $props) {
            return $null
        }
        return [int]$props.EnableActiveProbing
    } catch {
        return $null
    }
}

function Add-PathEntryString {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathString,
        [Parameter(Mandatory = $true)]
        [string]$Entry
    )

    $normTarget = $Entry.Trim().TrimEnd('\', '/')
    $items = New-Object System.Collections.Generic.List[string]
    $seen  = $false

    if (-not [string]::IsNullOrWhiteSpace($PathString)) {
        foreach ($part in ($PathString -split ';')) {
            $trimmed = $part.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
            if ($trimmed.TrimEnd('\', '/').Equals($normTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
                if (-not $seen) {
                    $items.Add($trimmed)
                    $seen = $true
                }
            } else {
                $items.Add($trimmed)
            }
        }
    }

    if (-not $seen) {
        $items.Add($normTarget)
    }
    return ($items -join ';')
}

function Remove-PathEntryString {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PathString,
        [Parameter(Mandatory = $true)]
        [string]$Entry
    )

    $normTarget = $Entry.Trim().TrimEnd('\', '/')
    $items = New-Object System.Collections.Generic.List[string]

    if (-not [string]::IsNullOrWhiteSpace($PathString)) {
        foreach ($part in ($PathString -split ';')) {
            $trimmed = $part.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
            if (-not $trimmed.TrimEnd('\', '/').Equals($normTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
                $items.Add($trimmed)
            }
        }
    }

    return ($items -join ';')
}

function Add-UserPathEntry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory
    )

    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    $updated = Add-PathEntryString -PathString $current -Entry $Directory
    if ($updated -ne $current) {
        [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    }
}

function Remove-UserPathEntry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory
    )

    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    $updated = Remove-PathEntryString -PathString $current -Entry $Directory
    if ($updated -ne $current) {
        [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    }
}
