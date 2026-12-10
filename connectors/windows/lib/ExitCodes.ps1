# Exit codes and typed errors of the Syncora Windows connector.
#
# One table, used by the scripts, the documentation and the scheduled task's
# "Last Run Result" (epic E02, #18). Windows PowerShell 5.1 and PowerShell 7.
#
# A typed error carries a code (CONFIG_INVALID, ...) and an exit code. Its
# message is shown to the person running the script and is NEVER written to a
# log or status file, so it must never contain event content or a secret:
# name the field, the expected value and the file, nothing read from Outlook.

# -WhatIf:$false: the entry point supports -WhatIf, which Set-Variable would honour.
Set-Variable -Name SyncoraExit -Scope Script -Option ReadOnly -Force -WhatIf:$false -Confirm:$false -Value ([pscustomobject][ordered]@{
        Success            = 0
        Unexpected         = 1
        ConfigInvalid      = 2
        TokenInvalid       = 3
        OutlookUnavailable = 4
        ServerUnreachable  = 5
        SnapshotRefused    = 6
        RunInProgress      = 7
        Partial            = 8
    })

function Get-SyncoraExitMeaning {
    <#
    .SYNOPSIS
    Returns the one-line meaning of a connector exit code.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [int]$Code
    )

    switch ($Code) {
        0 { return 'Success (including test mode)' }
        1 { return 'Unexpected error' }
        2 { return 'Configuration invalid or missing' }
        3 { return 'Token missing, invalid, revoked or expired' }
        4 { return 'Outlook unavailable (not installed, New Outlook, no profile, COM failure)' }
        5 { return 'Server unreachable after retries (network, 5xx, 429)' }
        6 { return 'Refused by the server (403, 404, 413, 400 or another 4xx); not retried' }
        7 { return 'Another run is in progress' }
        8 { return 'Partial: the snapshot was sent as incomplete (nothing is deleted server-side)' }
        default { return ('Unknown exit code {0}' -f $Code) }
    }
}

function Get-SyncoraNextStep {
    <#
    .SYNOPSIS
    A short word for status.json's nextStep: what the person should do after
    a run that did not succeed, or $null after a success.

    .DESCRIPTION
    see_log (1), check_config (2; 6 for an unknown source or a snapshot too
    large; 8), run_set_token (3), open_outlook (4; use_classic_outlook for
    New Outlook), check_network (5), contact_admin (6: the token lacks
    calendar:write, or the server refused the snapshot), wait (7).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][int]$ExitCode, [AllowNull()][AllowEmptyString()][string]$Code = '')

    switch ($ExitCode) {
        0 { return $null }
        1 { return 'see_log' }
        2 { return 'check_config' }
        3 { return 'run_set_token' }
        4 {
            if ($Code -eq 'NEW_OUTLOOK') { return 'use_classic_outlook' }
            return 'open_outlook'
        }
        5 { return 'check_network' }
        6 {
            if (@('SOURCE_NOT_FOUND', 'SNAPSHOT_TOO_LARGE') -contains $Code) { return 'check_config' }
            return 'contact_admin'
        }
        7 { return 'wait' }
        8 { return 'check_config' }
    }
    return 'see_log'
}

function New-SyncoraError {
    <#
    .SYNOPSIS
    Builds a typed connector error to throw: throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message '...').

    .DESCRIPTION
    The message is for the person at the console only; it is never logged.
    It must never contain event content, an Outlook id or a secret.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('^[A-Z][A-Z0-9_]{0,63}$')]
        [string]$Code,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 255)]
        [int]$Exit,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $exception = New-Object System.Exception $Message
    $exception.Data['SyncoraCode'] = $Code
    $exception.Data['SyncoraExit'] = $Exit
    return (New-Object System.Management.Automation.ErrorRecord $exception, $Code, ([System.Management.Automation.ErrorCategory]::NotSpecified), $null)
}

function Get-SyncoraErrorInfo {
    <#
    .SYNOPSIS
    Maps a caught error to { Code, ExitCode, Message, Typed, ErrorType, HResult }.

    .DESCRIPTION
    A typed error (New-SyncoraError) keeps its code, exit code and message. Any
    other exception is exit 1, code UNEXPECTED, and its message is replaced:
    an exception message may contain content, so only its type name and
    HResult are reported.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)]
        $ErrorRecord
    )

    $exception = $null
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) {
        $exception = $ErrorRecord.Exception
    }
    elseif ($ErrorRecord -is [System.Exception]) {
        $exception = $ErrorRecord
    }

    # A typed error may be wrapped (method invocation, -ErrorAction Stop).
    $probe = $exception
    $depth = 0
    while ($null -ne $probe -and $depth -lt 10) {
        if ($probe.Data -and $probe.Data.Contains('SyncoraExit')) {
            return [ordered]@{
                Code      = [string]$probe.Data['SyncoraCode']
                ExitCode  = [int]$probe.Data['SyncoraExit']
                Message   = $probe.Message
                Typed     = $true
                ErrorType = $probe.GetType().FullName
                HResult   = $probe.HResult
            }
        }
        $probe = $probe.InnerException
        $depth++
    }

    $inner = $exception
    while ($null -ne $inner -and $null -ne $inner.InnerException -and (
            $inner -is [System.Management.Automation.MethodInvocationException] -or
            $inner -is [System.Management.Automation.ActionPreferenceStopException])) {
        $inner = $inner.InnerException
    }

    $typeName = 'System.Exception'
    $hresult = 0
    if ($null -ne $inner) {
        $typeName = $inner.GetType().FullName
        $hresult = $inner.HResult
    }

    return [ordered]@{
        Code      = 'UNEXPECTED'
        ExitCode  = 1
        Message   = ('Unexpected error ({0}, HResult 0x{1:X8}).' -f $typeName, $hresult)
        Typed     = $false
        ErrorType = $typeName
        HResult   = $hresult
    }
}
