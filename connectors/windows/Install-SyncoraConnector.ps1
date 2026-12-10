<#
.SYNOPSIS
Installs the Syncora Windows connector for the current user (no administrator
rights) and schedules it to run with no window.

.DESCRIPTION
Run it from the extracted package. It:
  1. copies the package to %LOCALAPPDATA%\Syncora\Connector\<version> (keeping
     the previous version) and unblocks the files; never changes the
     execution policy;
  2. points %LOCALAPPDATA%\Syncora\Connector\current (a junction) at it;
  3. creates %APPDATA%\Syncora\config.json from config.example.json when there
     is none, with -ServerUrl and -SourceId (asked for when not given);
  4. asks for the personal access token (Invoke-SyncoraSync.ps1 -SetToken)
     when none is saved;
  5. runs Invoke-SyncoraSync.ps1 -Test once and shows what would be sent;
  6. registers the task \Syncora\Connector Sync (at log on + 2 minutes, then
     every -IntervalMinutes) with the command line of
     docs/decisions/connector-windowless-run.md.
Running it again with a newer package upgrades: the junction and the task move
to the new version. Exit 0 on success, 2 for invalid input, 1 otherwise.

.PARAMETER ServerUrl
The Syncora server, such as https://syncora.example.com. Used only to create config.json.

.PARAMETER SourceId
The id of your Outlook source (Sources in the Syncora web app). Used only to create config.json.

.PARAMETER IntervalMinutes
Minutes between scheduled runs: 15 to 1440. Default 60.

.PARAMETER Launcher
Conhost (default): conhost.exe --headless, no window. Hidden: powershell.exe
-WindowStyle Hidden, which FLASHES a console window at each run; only for
machines where conhost --headless is blocked (for example by an EDR rule).

.PARAMETER SetToken
Asks for a token even when one is saved.

.PARAMETER SkipToken
Never asks for a token.

.PARAMETER SkipTest
Does not run the test.

.PARAMETER NoSchedule
Does not register the scheduled task.

.PARAMETER Force
Copies the files again when this version is already installed.

.PARAMETER NonInteractive
Never prompts: -ServerUrl and -SourceId are required when config.json does not exist.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\Install-SyncoraConnector.ps1 -ServerUrl https://syncora.example.com -SourceId 3f2504e0-4f89-11d3-9a0c-0305e82c3301

.EXAMPLE
.\Install-SyncoraConnector.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ServerUrl,
    [string]$SourceId,
    [ValidateRange(15, 1440)]
    [int]$IntervalMinutes = 60,
    [ValidateSet('Conhost', 'Hidden')]
    [string]$Launcher = 'Conhost',
    [switch]$SetToken,
    [switch]$SkipToken,
    [switch]$SkipTest,
    [switch]$NoSchedule,
    [switch]$Force,
    [switch]$NonInteractive
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

try {
    foreach ($name in @('ExitCodes', 'Log', 'Config', 'Token', 'Install')) {
        . ([IO.Path]::Combine($PSScriptRoot, 'lib', ($name + '.ps1')))
    }
}
catch {
    [Console]::Error.WriteLine('Syncora: the connector files are incomplete or damaged (lib folder). Extract the whole ZIP again.')
    exit 1
}

function Write-SyncoraInstallSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Summary)

    $fmt = '{0,-15}{1}'
    Write-Output ''
    Write-Output 'Syncora connector installed'
    Write-Output ($fmt -f 'Version', $Summary.Version)
    Write-Output ($fmt -f 'Program files', $Summary.VersionPath)
    Write-Output ($fmt -f 'Runs from', ('{0} (junction to {1})' -f $Summary.CurrentPath, $Summary.Version))
    if ($Summary.Previous -and ([IO.Path]::GetFileName($Summary.Previous.TrimEnd('\', '/')) -ne $Summary.Version)) {
        Write-Output ($fmt -f 'Previous', ('{0} (kept)' -f $Summary.Previous))
    }
    $config = $Summary.ConfigPath
    if ($Summary.ConfigCreated) { $config += ' (created)' }
    Write-Output ($fmt -f 'Config', $config)
    if ($null -ne $Summary.TestExitCode) { Write-Output ($fmt -f 'Test run', ('exit {0}: {1}' -f $Summary.TestExitCode, (Get-SyncoraExitMeaning -Code $Summary.TestExitCode))) }
    if ($null -ne $Summary.Task) {
        $next = 'not known yet'
        if ($null -ne $Summary.TaskNextRun) { $next = ([DateTime]$Summary.TaskNextRun).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        Write-Output ($fmt -f 'Task', ('{0}{1} ({2} launcher), next run {3}' -f $Summary.Task.TaskPath, $Summary.Task.TaskName, $Summary.Launcher, $next))
        Write-Output ($fmt -f '', ('{0} {1}' -f $Summary.Task.Action.Execute, $Summary.Task.Action.Arguments))
    }
    else {
        Write-Output ($fmt -f 'Task', 'not registered (-NoSchedule)')
    }
    foreach ($warning in $Summary.Warnings) { Write-Warning $warning }
    Write-Output ''
    Write-Output ('Status:    powershell -ExecutionPolicy Bypass -File "{0}"' -f [IO.Path]::Combine($Summary.CurrentPath, 'Get-SyncoraStatus.ps1'))
    Write-Output ('Uninstall: powershell -ExecutionPolicy Bypass -File "{0}" [-Purge]' -f [IO.Path]::Combine($Summary.CurrentPath, 'Uninstall-SyncoraConnector.ps1'))
}

try {
    $summary = Install-SyncoraConnectorCore -SourceRoot $PSScriptRoot -ServerUrl $ServerUrl -SourceId $SourceId -IntervalMinutes $IntervalMinutes -Launcher $Launcher -SetToken:$SetToken -SkipToken:$SkipToken -SkipTest:$SkipTest -NoSchedule:$NoSchedule -Force:$Force -NonInteractive:$NonInteractive
    if ($WhatIfPreference) { exit 0 }
    Write-SyncoraInstallSummary -Summary $summary
    exit 0
}
catch {
    $info = Get-SyncoraErrorInfo -ErrorRecord $_
    $message = $info.Message
    # The installer reads no calendar content: an unexpected error's own text helps here.
    if (-not $info.Typed) { $message = $_.Exception.Message }
    [Console]::Error.WriteLine('Syncora: the installation did not finish: ' + $message)
    exit $info.ExitCode
}
