<#
.SYNOPSIS
Syncora Windows connector: reads selected Outlook calendar events, applies the
privacy policy on this machine and submits a bounded snapshot to Syncora.

.DESCRIPTION
Run-and-exit. Windows PowerShell 5.1 or PowerShell 7. Exit codes:
0 success, 1 unexpected error, 2 configuration invalid or missing,
3 token missing or invalid, 4 Outlook unavailable, 5 server unreachable,
6 snapshot refused, 7 another run in progress, 8 partial (incomplete snapshot).

Every run writes JSON lines to %LOCALAPPDATA%\Syncora\logs and records itself in
%LOCALAPPDATA%\Syncora\status.json. Neither ever holds event content or a token.

.PARAMETER ConfigPath
The configuration file. Default: SYNCORA_CONFIG, else %APPDATA%\Syncora\config.json.

.PARAMETER Test
Reads Outlook and prints the snapshot as it would be sent; never reads the
token and never calls the server. Exit 0, or 8 when the snapshot is incomplete.

.PARAMETER Format
With -Test: Table (default; one row per event, then a summary) or Json (the
exact snapshot body, indented, and nothing else on standard output).

.PARAMETER OutFile
With -Test: also write the snapshot JSON to this file (UTF-8, no byte order
mark), for syncora snapshot validate or push.

.PARAMETER SetToken
Asks for a personal access token and saves it for this Windows user.

.PARAMETER ResetToken
Deletes the saved token.

.PARAMETER NonInteractive
Never prompts (scheduled runs).

.PARAMETER LogLevel
debug, info, warn or error; overrides logging.level.

.PARAMETER Quiet
Prints no log lines or messages on the console; the -Test table or JSON is
still printed.

.EXAMPLE
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-SyncoraSync.ps1 -Test

.EXAMPLE
.\Invoke-SyncoraSync.ps1 -Test -Format Json -OutFile "$env:TEMP\snapshot.json"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ConfigPath,
    [switch]$Test,
    [string]$Format,
    [string]$OutFile,
    [switch]$SetToken,
    [switch]$ResetToken,
    [switch]$NonInteractive,
    [string]$LogLevel,
    [switch]$Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

try {
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'ExitCodes.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Log.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Config.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'TimeZones.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Privacy.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Snapshot.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Outlook.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'TestMode.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Api.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'lib', 'Token.ps1'))
}
catch {
    [Console]::Error.WriteLine('Syncora: the connector files are incomplete or damaged (lib folder). Reinstall the connector.')
    exit 1
}

$script:ConnectorVersion = Get-SyncoraConnectorVersion -Root $PSScriptRoot
$script:SyncoraMutexName = 'Local\Syncora.Connector'

function Enter-SyncoraSingleInstance {
    <#
    .SYNOPSIS
    Acquires the named mutex without waiting. Returns the mutex, or $null when
    another run holds it. A mutex abandoned by a crashed run counts as acquired.
    #>
    [CmdletBinding()]
    [OutputType([System.Threading.Mutex])]
    param([string]$Name = $script:SyncoraMutexName)

    $mutex = New-Object System.Threading.Mutex -ArgumentList $false, $Name
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne(0)
    }
    catch {
        $probe = $_.Exception
        while ($null -ne $probe) {
            if ($probe -is [System.Threading.AbandonedMutexException]) { $acquired = $true; break }
            $probe = $probe.InnerException
        }
        if (-not $acquired) {
            $mutex.Dispose()
            throw
        }
    }
    if ($acquired) { return $mutex }
    $mutex.Dispose()
    return $null
}

function Exit-SyncoraSingleInstance {
    [CmdletBinding()]
    param([AllowNull()] $Mutex)

    if ($null -eq $Mutex) { return }
    try { $Mutex.ReleaseMutex() } catch { $null = $_ }
    try { $Mutex.Dispose() } catch { $null = $_ }
}

function Invoke-SyncoraPipeline {
    <#
    .SYNOPSIS
    THE PIPELINE SEAM. sync and test read Outlook and build the snapshot
    (E02.4, Invoke-SyncoraSnapshotBuild). test prints it (E02.5,
    Write-SyncoraTestOutput) and returns: the token (E02.6) and the API
    (E02.7) belong to the sync branch only, after that return. sync resolves
    the token first (E02.6, Resolve-SyncoraToken), so a headless run without
    one ends (exit 3) before Outlook is read. set_token and reset_token manage
    the saved token (lib/Token.ps1).

    .PARAMETER Context
    Mode (sync, test, set_token, reset_token), Config, RunId, ConnectorVersion,
    Interactive, NonInteractive, Format, OutFile (a full path), Output (a
    List[string] the entry point prints), Quiet, Cmdlet (call
    $Context.Cmdlet.ShouldProcess(...) before any change when it is not $null);
    optional Now and TimeZone (tests: the clock and the zone). In sync mode
    the token step adds Token (a SecureString: Get-SyncoraPlainToken at the
    moment of a request), Session (the session call's data), TokenExpiry and
    TokenStatus.

    .OUTPUTS
    @{ ExitCode = <int>; Code = <CODE>; Status = @{ whitelisted fields } }, or
    throw (New-SyncoraError ...) to end the run with that error's exit code.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context)

    if ($Context.Mode -eq 'test') {
        $built = Invoke-SyncoraSnapshotBuild -Context $Context
        Write-SyncoraTestOutput -Context $Context
        # Test mode ends here: no token, no network (Assert-SyncoraNetworkAllowed).
        return $built
    }
    if ($Context.Mode -eq 'sync') {
        $refused = Resolve-SyncoraToken -Context $Context
        if ($null -ne $refused) { return $refused }
        $built = Invoke-SyncoraSnapshotBuild -Context $Context
        $result = Invoke-SyncoraSnapshotSend -Context $Context -Result $built
        $tokenStatus = Get-SyncoraValue -Map $Context -Name 'TokenStatus'
        if ($null -ne $tokenStatus -and $null -ne $result -and $result -is [System.Collections.IDictionary]) {
            if (-not $result.Contains('Status') -or $null -eq $result['Status']) { $result['Status'] = @{} }
            foreach ($key in $tokenStatus.Keys) {
                if (-not $result['Status'].Contains($key)) { $result['Status'][$key] = $tokenStatus[$key] }
            }
        }
        return $result
    }
    if ($Context.Mode -eq 'set_token') { return (Invoke-SyncoraSetToken -Context $Context) }
    if ($Context.Mode -eq 'reset_token') { return (Invoke-SyncoraResetToken -Context $Context) }
    Write-SyncoraLog -Event 'pipeline.not_implemented' -Level 'info' -Data @{ mode = $Context.Mode }
    return @{ ExitCode = $SyncoraExit.Success; Code = 'OK'; Status = @{} }
}

function Invoke-SyncoraSnapshotSend {
    <#
    .SYNOPSIS
    sync mode: sends $Context.Snapshot (E02.7, #25; today it returns -Result
    unchanged). Never reached in test mode; it asserts that, as every network
    call will.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context, [Parameter(Mandatory = $true)] $Result)

    Assert-SyncoraNetworkAllowed -Context $Context
    # TODO(#25): send $Context.Snapshot with $Context.Token (Get-SyncoraPlainToken at the request).
    return $Result
}

function Invoke-SyncoraSnapshotBuild {
    <#
    .SYNOPSIS
    sync and test modes: reads Outlook over the window, applies the privacy
    policy, builds and validates the snapshot and stores it on the context
    ($Context.Snapshot) for the steps after it.

    .OUTPUTS
    Exit 0 (OK) for a complete snapshot, exit 8 (SNAPSHOT_INCOMPLETE) when a
    calendar was missing or failed, an event was invalid or limits.maxEvents
    was passed. Outlook unavailable throws exit 4; a snapshot that fails the
    contract (a connector bug) throws SNAPSHOT_INVALID, exit 1.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context)

    $config = $Context.Config
    $zone = [TimeZoneInfo]::Local
    if ($Context.Contains('TimeZone') -and $null -ne $Context.TimeZone) { $zone = $Context.TimeZone }
    $now = [DateTime]::Now
    $generatedAt = [DateTime]::UtcNow
    if ($Context.Contains('Now') -and $null -ne $Context.Now) {
        $now = [DateTime]::SpecifyKind([DateTime]$Context.Now, [DateTimeKind]::Unspecified)
        $generatedAt = [TimeZoneInfo]::ConvertTimeToUtc($now, $zone)
    }
    # With window.fromServer, the server's window (the session call) replaces
    # pastDays/futureDays in sync mode; test mode always uses pastDays/futureDays (and says so).
    $window = $null
    if ($Context.Mode -eq 'sync' -and $config['window']['fromServer']) {
        $window = Get-SyncoraServerWindow -Session (Get-SyncoraValue -Map $Context -Name 'Session')
        if ($null -eq $window) {
            Write-SyncoraLog -Event 'window.selected' -Level 'warn' -Data @{ windowSource = 'local'; code = 'SERVER_WINDOW_UNUSABLE' }
        }
        else {
            Write-SyncoraLog -Event 'window.selected' -Level 'info' -Data @{ windowSource = 'server'; windowStart = $window.Start; windowEnd = $window.End }
        }
    }
    if ($null -eq $window) {
        $window = Get-SyncoraScanWindow -Config $config -Now $now -TimeZone $zone
        if ($Context.Mode -eq 'sync' -and -not $config['window']['fromServer']) {
            Write-SyncoraLog -Event 'window.selected' -Level 'info' -Data @{ windowSource = 'local'; windowStart = $window.Start; windowEnd = $window.End }
        }
    }
    $read = Read-SyncoraOutlook -Config $config -WindowStartUtc $window.Start -WindowEndUtc $window.End

    $snapshot = New-SyncoraSnapshot -Events $read.Events -WindowStart $window.Start -WindowEnd $window.End -Complete $read.Complete -ConnectorVersion $Context.ConnectorVersion -GeneratedAt $generatedAt
    $issues = @(Test-SyncoraSnapshot -Snapshot $snapshot)
    if ($issues.Count -gt 0) {
        Write-SyncoraLog -Event 'snapshot.invalid' -Level 'error' -Data @{ code = 'SNAPSHOT_INVALID'; issues = $issues.Count }
        throw (New-SyncoraError -Code 'SNAPSHOT_INVALID' -Exit $SyncoraExit.Unexpected -Message ("The snapshot built from Outlook does not match the contract (a connector bug); nothing was sent:`n  - " + ($issues -join "`n  - ")))
    }
    $Context.Snapshot = $snapshot
    $Context.Read = $read
    $Context.Window = $window

    $counts = @{
        events      = @($read.Events).Count
        filtered    = $read.Filtered
        duplicates  = $read.Duplicates
        invalid     = $read.Invalid
        calendars   = $read.CalendarsRead
        complete    = [bool]$read.Complete
        windowStart = $snapshot['window']['start']
        windowEnd   = $snapshot['window']['end']
    }
    Write-SyncoraLog -Event 'snapshot.built' -Level 'info' -Data $counts

    $status = @{
        events      = $counts.events
        filtered    = $counts.filtered
        calendars   = $counts.calendars
        complete    = $counts.complete
        windowStart = $counts.windowStart
        windowEnd   = $counts.windowEnd
    }
    if (-not $read.Complete) {
        return @{ ExitCode = $SyncoraExit.Partial; Code = 'SNAPSHOT_INCOMPLETE'; Status = $status }
    }
    return @{ ExitCode = $SyncoraExit.Success; Code = 'OK'; Status = $status }
}

function Write-SyncoraConsoleError {
    # The error message for the person at the console. Never logged.
    [CmdletBinding()]
    param([string]$Message, [switch]$Quiet)

    if ($Quiet) { return }
    try { [Console]::Error.WriteLine('Syncora: ' + $Message) } catch { $null = $_ }
}

function Invoke-SyncoraMain {
    <#
    .SYNOPSIS
    One run: log start, configuration, single instance, pipeline, log end,
    status. Returns the exit code; never throws.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$ConfigPath,
        [switch]$Test,
        [string]$Format,
        [string]$OutFile,
        [switch]$SetToken,
        [switch]$ResetToken,
        [switch]$NonInteractive,
        [string]$LogLevel,
        [switch]$Quiet,
        $Cmdlet = $null,
        # Test mode's output lines; the caller prints them (standard output).
        [AllowNull()][System.Collections.Generic.List[string]]$Output = $null,
        [string]$ConnectorVersion = $script:ConnectorVersion
    )

    $runId = [guid]::NewGuid().ToString()
    $startedAt = [DateTime]::UtcNow
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $exitCode = $SyncoraExit.Unexpected
    $code = 'UNEXPECTED'
    $mode = 'sync'
    $mutex = $null
    $statusFields = @{}
    $interactive = $false

    try {
        $interactive = Test-SyncoraInteractive -NonInteractive:$NonInteractive
        $initialLevel = Get-SyncoraLogLevel -Level $LogLevel -Default (Get-SyncoraLogLevel -Level $env:SYNCORA_LOG_LEVEL)
        Initialize-SyncoraLog -RunId $runId -ConnectorVersion $ConnectorVersion -Level $initialLevel -Interactive $interactive -Quiet:$Quiet

        $modeCount = 0
        if ($Test) { $mode = 'test'; $modeCount++ }
        if ($SetToken) { $mode = 'set_token'; $modeCount++ }
        if ($ResetToken) { $mode = 'reset_token'; $modeCount++ }
        # From here on no network call may happen in test mode.
        $script:SyncoraNetworkDenied = [bool]$Test

        Write-SyncoraLog -Event 'run.start' -Always -Data @{ mode = $mode }

        # Invocation checks (exit 2, like any other configuration error).
        if ($modeCount -gt 1) {
            throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit 2 -Message 'Use only one of -Test, -SetToken and -ResetToken.')
        }
        if (($Format -or $OutFile) -and -not $Test) {
            throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit 2 -Message '-Format and -OutFile are used with -Test only.')
        }
        if ($Format -and @('Table', 'Json') -notcontains $Format) {
            throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit 2 -Message '-Format: expected Table or Json.')
        }
        $overrides = [ordered]@{}
        if ($LogLevel) {
            $overrides['logging.level'] = $LogLevel
        }
        if (-not $Format) { $Format = 'Table' }
        $outFilePath = $null
        if ($OutFile) { $outFilePath = Resolve-SyncoraOutFile -Path $OutFile }
        if ($null -eq $Output) { $Output = New-Object System.Collections.Generic.List[string] }

        $configPath = Resolve-SyncoraConfigPath -Path $ConfigPath
        $config = Get-SyncoraConfig -Path $configPath -Overrides $overrides -Mode $mode

        Initialize-SyncoraLogTarget -Directory (Get-SyncoraLogDirectory -Config $config) -Level $config['logging']['level'] -MaxFileMB $config['logging']['maxFileMB'] -ConsoleMode $config['logging']['console']

        $serverHost = $null
        if ($config['server']['url']) { $serverHost = ([Uri]$config['server']['url']).Authority }
        Write-SyncoraLog -Event 'config.loaded' -Level 'debug' -Data @{ mode = $mode; sourceId = $config['sourceId']; serverHost = $serverHost }

        $mutex = Enter-SyncoraSingleInstance
        if ($null -eq $mutex) {
            $exitCode = $SyncoraExit.RunInProgress
            $code = 'RUN_IN_PROGRESS'
            Write-SyncoraLog -Event 'run.in_progress' -Level 'warn' -Data @{ code = $code }
            Write-SyncoraConsoleError -Quiet:$Quiet -Message 'Another Syncora run is in progress; this one stops.'
        }
        else {
            $deletedLogs = Remove-SyncoraExpiredLog -Directory (Get-SyncoraLogDirectory -Config $config) -RetentionDays $config['logging']['retentionDays']
            if ($deletedLogs -gt 0) { Write-SyncoraLog -Event 'log.retention' -Level 'debug' -Data @{ files = $deletedLogs } }

            $context = @{
                Mode             = $mode
                Config           = $config
                RunId            = $runId
                ConnectorVersion = $ConnectorVersion
                Interactive      = $interactive
                NonInteractive   = [bool]$NonInteractive
                Format           = $Format
                OutFile          = $outFilePath
                Output           = $Output
                Quiet            = [bool]$Quiet
                Cmdlet           = $Cmdlet
            }
            $result = Invoke-SyncoraPipeline -Context $context
            $exitCode = [int]$result.ExitCode
            $code = [string]$result.Code
            if ($result.Contains('Status') -and $null -ne $result.Status) { $statusFields = $result.Status }
        }
    }
    catch {
        $info = Get-SyncoraErrorInfo -ErrorRecord $_
        $exitCode = $info.ExitCode
        $code = $info.Code
        if ($info.Typed) {
            Write-SyncoraLog -Event 'run.error' -Level 'error' -Data @{ code = $code; exitCode = $exitCode }
            Write-SyncoraConsoleError -Quiet:$Quiet -Message $info.Message
        }
        else {
            # Never the exception's message: it may contain content.
            Write-SyncoraLog -Event 'run.error' -Level 'error' -Data @{ code = $code; exitCode = $exitCode; errorType = $info.ErrorType; hresult = $info.HResult }
            Write-SyncoraConsoleError -Quiet:$Quiet -Message ($info.Message + ' The log is in ' + (Get-SyncoraLogTargetDirectory -Default (Get-SyncoraDefaultLogDirectory)))
        }
    }
    finally {
        try {
            $durationMs = [long]$stopwatch.ElapsedMilliseconds
            Complete-SyncoraLog -DefaultDirectory (Get-SyncoraDefaultLogDirectory)
            Write-SyncoraLog -Event 'run.end' -Always -Data @{ mode = $mode; exitCode = $exitCode; code = $code; durationMs = $durationMs }

            $run = [ordered]@{
                runId            = $runId
                startedAt        = $startedAt
                endedAt          = [DateTime]::UtcNow
                durationMs       = $durationMs
                mode             = $mode
                exitCode         = $exitCode
                code             = $code
                connectorVersion = $ConnectorVersion
                psVersion        = $PSVersionTable.PSVersion.ToString()
            }
            foreach ($key in $statusFields.Keys) {
                if (-not $run.Contains($key)) { $run[$key] = $statusFields[$key] }
            }
            $null = Write-SyncoraStatus -Path (Get-SyncoraStatusPath) -Run $run
        }
        catch {
            $null = $_
        }
        Exit-SyncoraSingleInstance -Mutex $mutex
    }
    return $exitCode
}

# Dot-sourced (tests): define the functions only.
if ($MyInvocation.InvocationName -eq '.') { return }

$exitCode = $SyncoraExit.Unexpected
$runOutput = New-Object System.Collections.Generic.List[string]
try {
    $exitCode = Invoke-SyncoraMain -ConfigPath $ConfigPath -Test:$Test -Format $Format -OutFile $OutFile -SetToken:$SetToken -ResetToken:$ResetToken -NonInteractive:$NonInteractive -LogLevel $LogLevel -Quiet:$Quiet -Cmdlet $PSCmdlet -Output $runOutput
}
catch {
    # Invoke-SyncoraMain does not throw; this is a last resort.
    $exitCode = $SyncoraExit.Unexpected
}
# Test mode's table or JSON: standard output (pipeable; the log mirror is on standard error).
foreach ($line in $runOutput) { Write-Output $line }
exit $exitCode
