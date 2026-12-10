# Shared by the Pester tests: dot-source it in BeforeAll.
#   . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
# It dot-sources the connector's libraries into the caller's scope, under the
# same strict mode and error preference as Invoke-SyncoraSync.ps1.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$ConnectorRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..'))
$EntryPoint = [IO.Path]::Combine($ConnectorRoot, 'Invoke-SyncoraSync.ps1')
$IsWindowsLike = ($PSVersionTable.PSEdition -eq 'Desktop') -or ((Test-Path variable:IsWindows) -and $IsWindows)
# Classic Outlook installed on this machine: a sync or -Test run in a new
# process would then read it, so the tests that expect "not installed" skip.
$OutlookPresent = $IsWindowsLike -and (Test-Path -Path 'Registry::HKEY_CLASSES_ROOT\Outlook.Application')

# Strings that must never reach a log, status file or error message.
$PrivacyMarkers = @('SUBJECT-MARKER-7f3a', 'LOCATION-MARKER-9c2e', 'pat_TOKENMARKER0000')

. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'ExitCodes.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Log.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Config.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'TimeZones.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Privacy.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Snapshot.ps1'))
. ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Outlook.ps1'))

$script:SyncoraSavedEnvironment = $null
$script:SyncoraTestEnvironmentNames = @('LOCALAPPDATA', 'APPDATA', 'SYNCORA_CONFIG', 'SYNCORA_SERVER_URL', 'SYNCORA_SOURCE_ID', 'SYNCORA_LOG_LEVEL')

function New-SyncoraTestEnvironment {
    # A fresh %LOCALAPPDATA% and %APPDATA% under a temporary root, with no
    # SYNCORA_* variable set. Undo with Restore-SyncoraTestEnvironment.
    param([Parameter(Mandatory = $true)][string]$Root)

    if ($null -eq $script:SyncoraSavedEnvironment) {
        $script:SyncoraSavedEnvironment = @{}
        foreach ($name in $script:SyncoraTestEnvironmentNames) {
            $script:SyncoraSavedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }
    }
    $base = [IO.Path]::Combine($Root, [guid]::NewGuid().ToString('N'))
    $local = [IO.Path]::Combine($base, 'local')
    $roaming = [IO.Path]::Combine($base, 'roaming')
    [void][IO.Directory]::CreateDirectory($local)
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($roaming, 'Syncora'))
    foreach ($name in $script:SyncoraTestEnvironmentNames) { [Environment]::SetEnvironmentVariable($name, $null) }
    [Environment]::SetEnvironmentVariable('LOCALAPPDATA', $local)
    [Environment]::SetEnvironmentVariable('APPDATA', $roaming)
    return @{
        Base       = $base
        Local      = $local
        Roaming    = $roaming
        ConfigPath = [IO.Path]::Combine($roaming, 'Syncora', 'config.json')
        LogDir     = [IO.Path]::Combine($local, 'Syncora', 'logs')
        StatusPath = [IO.Path]::Combine($local, 'Syncora', 'status.json')
    }
}

function Restore-SyncoraTestEnvironment {
    if ($null -eq $script:SyncoraSavedEnvironment) { return }
    foreach ($name in $script:SyncoraTestEnvironmentNames) {
        [Environment]::SetEnvironmentVariable($name, $script:SyncoraSavedEnvironment[$name])
    }
    $script:SyncoraSavedEnvironment = $null
}

function New-SyncoraTestConfig {
    # A valid configuration (sync mode) as an ordered hashtable.
    return [ordered]@{
        version  = 1
        server   = [ordered]@{ url = 'https://syncora.example.test' }
        sourceId = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
    }
}

function Write-SyncoraTestFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}

function Write-SyncoraTestConfig {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)] $Config)
    Write-SyncoraTestFile -Path $Path -Text (ConvertTo-Json -InputObject $Config -Depth 10)
}

function Get-SyncoraTestShell {
    # The executable running these tests: powershell.exe (5.1) or pwsh (7).
    return (Get-Process -Id $PID).Path
}

function Invoke-SyncoraTestProcess {
    <#
    Runs the entry point in a new process of the same shell, with standard
    input redirected (a non-interactive run). Returns ExitCode, StdOut, StdErr.
    #>
    param([string[]]$Arguments = @(), [int]$TimeoutSeconds = 120)

    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $EntryPoint) + $Arguments
    $quoted = foreach ($a in $all) {
        if ($a -match '[\s"]') { '"' + $a.Replace('"', '\"') + '"' } else { $a }
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Get-SyncoraTestShell
    $psi.Arguments = ($quoted -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    $process.StandardInput.Close()
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        try { $process.Kill() } catch { $null = $_ }
        throw 'The connector process did not finish in time.'
    }
    $process.WaitForExit()
    return @{
        ExitCode = $process.ExitCode
        StdOut   = $stdoutTask.Result
        StdErr   = $stderrTask.Result
    }
}

function Start-SyncoraMutexHolder {
    <#
    Starts a process of the same shell that holds the connector's named mutex
    until -StopFile exists (or 60 s pass). Returns the process once it holds it.
    #>
    param([Parameter(Mandatory = $true)][string]$ReadyFile, [Parameter(Mandatory = $true)][string]$StopFile, [switch]$NoRelease)

    $release = '$m.ReleaseMutex()'
    if ($NoRelease) { $release = '' }
    $command = @"
`$m = New-Object System.Threading.Mutex -ArgumentList `$false, 'Local\Syncora.Connector'
if (-not `$m.WaitOne(0)) { exit 9 }
[IO.File]::WriteAllText('$ReadyFile', 'ready')
`$deadline = [DateTime]::UtcNow.AddSeconds(60)
while (-not [IO.File]::Exists('$StopFile') -and [DateTime]::UtcNow -lt `$deadline) { Start-Sleep -Milliseconds 100 }
$release
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Get-SyncoraTestShell
    $psi.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + $encoded
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    while (-not [IO.File]::Exists($ReadyFile)) {
        if ($process.HasExited) { throw ('The mutex holder exited early with {0}.' -f $process.ExitCode) }
        if ([DateTime]::UtcNow -gt $deadline) { throw 'The mutex holder did not start.' }
        Start-Sleep -Milliseconds 100
    }
    return $process
}

function Get-SyncoraTestLogLine {
    # Every JSON line of every connector log file in -Directory, parsed.
    param([Parameter(Mandatory = $true)][string]$Directory)

    if (-not [IO.Directory]::Exists($Directory)) { return @() }
    $lines = New-Object System.Collections.ArrayList
    foreach ($file in ([IO.Directory]::GetFiles($Directory, 'connector-*.jsonl') | Sort-Object)) {
        foreach ($line in [IO.File]::ReadAllLines($file)) {
            if ($line.Trim()) { [void]$lines.Add((ConvertFrom-Json -InputObject $line)) }
        }
    }
    # Unrolled: use @(Get-SyncoraTestLogLine ...) for a list.
    return $lines.ToArray()
}

function Get-SyncoraTestFileText {
    # The text of every file under -Directory (logs, status, anything written).
    param([Parameter(Mandatory = $true)][string]$Directory)

    $texts = New-Object System.Collections.ArrayList
    if ([IO.Directory]::Exists($Directory)) {
        foreach ($file in [IO.Directory]::GetFiles($Directory, '*', [IO.SearchOption]::AllDirectories)) {
            [void]$texts.Add([IO.File]::ReadAllText($file))
        }
    }
    return , $texts.ToArray()
}
