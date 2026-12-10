<#
.SYNOPSIS
    Summarises the E02.1 spike results (#19): one row per candidate. NOT shipped with the connector.

.EXAMPLE
    .\Get-ProbeResults.ps1 | Format-Table -AutoSize
    .\Get-ProbeResults.ps1 | ConvertTo-Json | Set-Clipboard   # paste into issue #19
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'Syncora\spike'
if (-not (Test-Path $root)) {
    Write-Warning ('No results yet in {0}.' -f $root)
    return
}

foreach ($file in (Get-ChildItem -Path $root -Filter '*.jsonl' | Where-Object { $_.BaseName -ne 'setup' })) {
    $runs = @(Get-Content -Path $file.FullName | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json -InputObject $_ })
    $last = $runs | Select-Object -Last 1
    $task = Get-ScheduledTask -TaskPath '\Syncora Spike\' -TaskName $file.BaseName -ErrorAction SilentlyContinue
    $lastRunResult = $null
    if ($task) { $lastRunResult = '0x{0:X}' -f ($task | Get-ScheduledTaskInfo).LastTaskResult }
    [pscustomobject][ordered]@{
        Candidate      = $file.BaseName
        Runs           = $runs.Count
        ComOk          = @($runs | Where-Object { $_.comOk }).Count
        DpapiOk        = @($runs | Where-Object { $_.dpapiOk }).Count
        Interactive    = $last.userInteractive
        SessionId      = $last.sessionId
        Parent         = $last.parentProcess
        Properties     = (@($last.propertiesRead) -join ',')
        LastComError   = (@($runs | Where-Object { $_.comError }) | Select-Object -Last 1 | ForEach-Object { $_.comError })
        LastDpapiError = (@($runs | Where-Object { $_.dpapiError }) | Select-Object -Last 1 | ForEach-Object { $_.dpapiError })
        LastRunResult  = $lastRunResult
    }
}
