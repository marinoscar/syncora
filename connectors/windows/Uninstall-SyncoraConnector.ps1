<#
.SYNOPSIS
Removes the Syncora connector for the current user: the scheduled task and the
program files. -Purge also removes config.json, the saved token, the logs and
status.json.

.DESCRIPTION
Synchronized events are NOT touched, in Google Calendar or on the Syncora
server. Remove them in the Syncora web app (Sources, the source, "Remove
synced events") or with the CLI: syncora sync remove <sourceId> --yes.
Exit 0 on success, 1 otherwise.

.PARAMETER Purge
Also deletes config.json, the saved token (credential.xml), the logs and
status.json. Asks first unless -Force.

.PARAMETER Force
With -Purge: does not ask.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Syncora\Connector\current\Uninstall-SyncoraConnector.ps1"

.EXAMPLE
.\Uninstall-SyncoraConnector.ps1 -Purge -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [switch]$Purge,
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

try {
    foreach ($name in @('ExitCodes', 'Log', 'Config', 'Token', 'Install')) {
        . ([IO.Path]::Combine($PSScriptRoot, 'lib', ($name + '.ps1')))
    }
}
catch {
    [Console]::Error.WriteLine('Syncora: the connector files are incomplete or damaged (lib folder).')
    exit 1
}

try {
    $summary = Uninstall-SyncoraConnectorCore -Purge:$Purge -Force:$Force
    if ($WhatIfPreference) { exit 0 }
    Write-Output ''
    if ($summary.TaskRemoved) { Write-Output 'Removed the scheduled task \Syncora\Connector Sync.' }
    if ($summary.FilesRemoved) { Write-Output ('Removed the program files in {0}.' -f (Get-SyncoraInstallRoot)) }
    foreach ($path in $summary.Purged) { Write-Output ('Deleted {0}' -f $path) }
    if ($summary.Kept.Count -gt 0) {
        Write-Output 'Kept (remove them with -Purge):'
        foreach ($path in $summary.Kept) { Write-Output ('  {0}' -f $path) }
    }
    Write-Output ''
    Write-Output 'Your synchronized events are untouched, in Google Calendar and on the Syncora server.'
    $id = '<sourceId>'
    if ($summary.SourceId) { $id = $summary.SourceId }
    Write-Output 'To remove them: in the Syncora web app open Sources, choose the source and select "Remove synced events",'
    Write-Output ('or run: syncora sync remove {0} --yes' -f $id)
    if ($Purge -and $summary.ServerUrl) {
        Write-Output ('Revoke the personal access token in the web app too: {0}/settings/tokens' -f ([string]$summary.ServerUrl).TrimEnd('/'))
    }
    exit 0
}
catch {
    $info = Get-SyncoraErrorInfo -ErrorRecord $_
    $message = $info.Message
    if (-not $info.Typed) { $message = $_.Exception.Message }
    [Console]::Error.WriteLine('Syncora: the removal did not finish: ' + $message)
    exit 1
}
