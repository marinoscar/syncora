<#
.SYNOPSIS
    Registers one scheduled task per candidate start method for the E02.1 spike (#19).

.DESCRIPTION
    Creates tasks under \Syncora Spike\ that run probe.ps1 every 5 minutes for
    4 hours. Watch the screen (and record it) while they run, unlocked and
    locked, then read the results with Get-ProbeResults.ps1.
    Remove the tasks (and the task folder) with -Remove. NOT shipped with the connector.

.EXAMPLE
    .\Register-ProbeTasks.ps1                  # registers baseline (powershell -WindowStyle Hidden) and conhost
    .\Register-ProbeTasks.ps1 -IncludeS4U      # also "run whether logged on or not", do not store password (S4U)
    .\Register-ProbeTasks.ps1 -IncludePassword # also "run whether logged on or not" with a stored password
    .\Register-ProbeTasks.ps1 -Remove
#>
[CmdletBinding()]
param(
    [switch]$IncludeS4U,
    [switch]$IncludePassword,
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$folderName = 'Syncora Spike'
$path = '\' + $folderName + '\'

if ($Remove) {
    Get-ScheduledTask -TaskPath $path -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
    try {
        $service = New-Object -ComObject Schedule.Service
        $service.Connect()
        $service.GetFolder('\').DeleteFolder($folderName, 0)
    }
    catch {
        Write-Warning ('The task folder {0} was not removed (it may not exist, or it is not empty).' -f $path)
    }
    Write-Output ('Spike tasks removed. Results stay in {0}' -f (Join-Path $env:LOCALAPPDATA 'Syncora\spike'))
    return
}

$probe = Join-Path $PSScriptRoot 'probe.ps1'
Unblock-File -Path $probe
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'

# Writes the DPAPI test secret, in this (interactive) session.
& $ps -NoProfile -ExecutionPolicy Bypass -File $probe -Candidate setup | Out-Null

$psArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $probe
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Hours 4)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

# The same command lines as the connector's launchers (docs/decisions/connector-windowless-run.md).
$candidates = [ordered]@{
    'baseline' = New-ScheduledTaskAction -Execute $ps -Argument ('-WindowStyle Hidden {0} -Candidate baseline' -f $psArgs)
    'conhost'  = New-ScheduledTaskAction -Execute $conhost -Argument ('--headless "{0}" {1} -Candidate conhost' -f $ps, $psArgs)
}
$interactive = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
foreach ($name in $candidates.Keys) {
    Register-ScheduledTask -TaskPath $path -TaskName $name -Action $candidates[$name] -Trigger $trigger -Settings $settings -Principal $interactive -Force | Out-Null
    Write-Output ('registered {0}{1}' -f $path, $name)
}
if ($IncludeS4U) {
    $a = New-ScheduledTaskAction -Execute $ps -Argument ('{0} -Candidate s4u' -f $psArgs)
    $p = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited
    Register-ScheduledTask -TaskPath $path -TaskName 's4u' -Action $a -Trigger $trigger -Settings $settings -Principal $p -Force | Out-Null
    Write-Output ('registered {0}s4u' -f $path)
}
if ($IncludePassword) {
    $cred = Get-Credential -UserName $user -Message 'Your Windows password, stored by Task Scheduler for the "password" candidate only'
    $a = New-ScheduledTaskAction -Execute $ps -Argument ('{0} -Candidate password' -f $psArgs)
    Register-ScheduledTask -TaskPath $path -TaskName 'password' -Action $a -Trigger $trigger -Settings $settings -User $user -Password $cred.GetNetworkCredential().Password -RunLevel Limited -Force | Out-Null
    Write-Output ('registered {0}password' -f $path)
}
Write-Output ''
Write-Output 'The first runs start in about a minute, then every 5 minutes for 4 hours.'
Write-Output 'Record the screen during a run with the screen unlocked, then lock it for a few runs.'
