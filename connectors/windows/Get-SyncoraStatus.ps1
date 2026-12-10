<#
.SYNOPSIS
Shows the Syncora connector's state: the last run, the scheduled task, the
token's expiry and the last problems in the log.

.DESCRIPTION
Reads %LOCALAPPDATA%\Syncora\status.json, the task \Syncora\Connector Sync and
the newest log files. Shows no event content (none is stored). Exit 0.

.PARAMETER Json
Prints one JSON object instead of text.

.PARAMETER History
Adds the last 20 runs.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Get-SyncoraStatus.ps1"

.EXAMPLE
.\Get-SyncoraStatus.ps1 -Json -History
#>
[CmdletBinding()]
param(
    [switch]$Json,
    [switch]$History
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

try {
    foreach ($name in @('ExitCodes', 'Log', 'Config', 'Token', 'Install', 'StatusReport')) {
        . ([IO.Path]::Combine($PSScriptRoot, 'lib', ($name + '.ps1')))
    }
}
catch {
    [Console]::Error.WriteLine('Syncora: the connector files are incomplete or damaged (lib folder). Reinstall the connector.')
    exit 1
}

try {
    $report = Get-SyncoraStatusReport -History:$History
    if ($Json) {
        Write-Output (ConvertTo-Json -InputObject $report -Depth 8)
    }
    else {
        foreach ($line in (Format-SyncoraStatusReport -Report $report)) { Write-Output $line }
    }
    exit 0
}
catch {
    $info = Get-SyncoraErrorInfo -ErrorRecord $_
    [Console]::Error.WriteLine('Syncora: the status could not be read: ' + $info.Message)
    exit 1
}
