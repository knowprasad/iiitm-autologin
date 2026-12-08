param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Disable', 'Enable')]
    [string]$Mode,
    [string]$StateFile = ''
)

Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'common.ps1')

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin   = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    $argList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', ('"' + $MyInvocation.MyCommand.Path + '"'),
        '-Mode', $Mode
    )
    if (-not [string]::IsNullOrWhiteSpace($StateFile)) {
        $argList += @('-StateFile', ('"' + $StateFile + '"'))
    }

    try {
        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -PassThru -ArgumentList $argList
        exit $proc.ExitCode
    } catch {
        # User cancelled UAC prompt or elevation failed
        exit 2
    }
}

try {
    if (-not (Test-Path -LiteralPath $script:NcsiRegPath)) {
        New-Item -Path $script:NcsiRegPath -Force | Out-Null
    }

    $current = Get-NcsiActiveProbingValue
    $targetValue = if ($Mode -eq 'Disable') { 0 } else { 1 }

    Set-ItemProperty -LiteralPath $script:NcsiRegPath -Name 'EnableActiveProbing' -Value $targetValue -Type DWord -Force

    if (-not [string]::IsNullOrWhiteSpace($StateFile)) {
        $env:IIITM_AUTOLOGIN_DATA_DIR = Split-Path -Parent $StateFile
        $state = Get-State
        if ($Mode -eq 'Disable') {
            if ($null -eq $state.NcsiOriginalValue -and $null -ne $current) {
                $state.NcsiOriginalValue = $current
            }
            $state.NcsiModifiedByUs = $true
        } else {
            $state.NcsiModifiedByUs = $false
        }
        Save-State -State $state
    }

    Write-Log -Level 'INFO' -Message "Set Windows NCSI EnableActiveProbing = $targetValue ($Mode)."
    exit 0
} catch {
    Write-Log -Level 'ERROR' -Message "Failed to update NCSI registry setting: $($_.Exception.Message)"
    exit 1
}
