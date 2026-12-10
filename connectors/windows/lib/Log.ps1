# Content-free logging and run status of the Syncora Windows connector.
#
# Windows PowerShell 5.1 and PowerShell 7. One JSON-lines file per day
# (connector-YYYY-MM-DD.jsonl, rolled by size to connector-YYYY-MM-DD.1.jsonl,
# .2, ...) and status.json with the last run and a short history.
#
# Privacy (VISION section 7, epic #18): a subject, a location, an Outlook id,
# a token or a response body never reaches a log or status file. Every value
# goes through ConvertTo-SyncoraSafeRecord: only the field names in
# $script:SyncoraFieldKinds are kept, each value must match its field's kind
# (a count, a code, a GUID, a timestamp ...), anything else becomes
# "<redacted>", and dropped names are only counted (droppedFields).
#
# Nothing here throws: a log or status failure never fails a run.

$script:SyncoraLogState = $null
$script:SyncoraLogLevels = @{ debug = 0; info = 1; warn = 2; error = 3 }
$script:SyncoraRedacted = '<redacted>'
$script:SyncoraReservedLogFields = @('ts', 'level', 'runId', 'event', 'connectorVersion', 'psVersion', 'droppedFields')

# The whitelist: field name -> kind. A later issue that needs a new field adds
# it here (content-free values only) with a test.
$script:SyncoraFieldKinds = @{
    # Non-negative integers.
    received          = 'count'
    added             = 'count'
    updated           = 'count'
    deleted           = 'count'
    unchanged         = 'count'
    events            = 'count'
    filtered          = 'count'
    calendars         = 'count'
    attempt           = 'count'
    durationMs        = 'count'
    retryAfterSeconds = 'count'
    files             = 'count'
    duplicates        = 'count'
    invalid           = 'count'
    issues            = 'count'
    calendarIndex     = 'count'
    # The snapshot request (issue #25): attempts made, the wait before a
    # retry, the session's maxSnapshotEvents.
    attempts          = 'count'
    waitMs            = 'count'
    maxSnapshotEvents = 'count'
    # Integers.
    httpStatus        = 'int'
    exitCode          = 'int'
    hresult           = 'int'
    daysToExpiry      = 'int'
    # Booleans.
    complete          = 'bool'
    # A push to Google was queued by the snapshot (the response's pushJobId).
    pushQueued        = 'bool'
    # Lower-case words: status = applied, replayed ...; mode = sync, test ...
    status            = 'word'
    mode              = 'word'
    # Test mode's output format: table or json.
    format            = 'word'
    # The run's state for status.json: token_required (issue #24).
    state             = 'word'
    # Where the scan window came from: server or local.
    windowSource      = 'word'
    # What the person should do after a failed run: run_set_token,
    # check_network, check_config, open_outlook, contact_admin ...
    nextStep          = 'word'
    # Upper-case codes: CONFIG_INVALID, RUN_IN_PROGRESS ...
    code              = 'code'
    # The server's error code (INVALID_SNAPSHOT, BAD_REQUEST ...), never its message.
    serverCode        = 'code'
    # A .NET type name, never an exception message.
    errorType         = 'typeName'
    # Timestamps.
    windowStart       = 'timestamp'
    windowEnd         = 'timestamp'
    tokenExpiresAt    = 'timestamp'
    startedAt         = 'timestamp'
    endedAt           = 'timestamp'
    # GUIDs.
    sourceId          = 'guid'
    idempotencyKey    = 'guid'
    runId             = 'guid'
    # The server's snapshot run and push job (UUIDs).
    snapshotId        = 'guid'
    pushJobId         = 'guid'
    # The server's host name only, never a URL with a path or query.
    serverHost        = 'host'
    # Versions.
    connectorVersion  = 'version'
    psVersion         = 'version'
}

$script:SyncoraKindPatterns = @{
    word      = '^[a-z][a-z0-9_]{0,31}$'
    code      = '^[A-Z][A-Z0-9_]{0,63}$'
    typeName  = '^[A-Za-z_][A-Za-z0-9_.]{0,119}$'
    timestamp = '^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,7})?)?(Z|[+-][0-9]{2}:[0-9]{2}))?$'
    guid      = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    host      = '^[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?$'
    version   = '^[0-9A-Za-z.+-]{1,32}$'
}

# Every string that is written must also match this.
$script:SyncoraSafeStringPattern = '^[A-Za-z0-9 ._:/+-]{0,120}$'

function Format-SyncoraTimestamp {
    <#
    .SYNOPSIS
    Formats a DateTime or DateTimeOffset as UTC ISO 8601 with milliseconds.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Value)

    $utc = $null
    if ($Value -is [DateTimeOffset]) {
        $utc = $Value.UtcDateTime
    }
    else {
        $utc = ([DateTime]$Value).ToUniversalTime()
    }
    return $utc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
}

function Test-SyncoraNumber {
    [CmdletBinding()]
    [OutputType([bool])]
    param($Value)

    if ($null -eq $Value) { return $false }
    if ($Value -is [bool] -or $Value -is [char]) { return $false }
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or
        $Value -is [single] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [sbyte] -or
        $Value -is [uint16] -or $Value -is [uint32] -or $Value -is [uint64])
}

function ConvertTo-SyncoraJsonString {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Value)

    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq '"') { [void]$builder.Append('\"') }
        elseif ($ch -eq '\') { [void]$builder.Append('\\') }
        elseif ($code -lt 0x20 -or $code -gt 0x7E) { [void]$builder.Append(('\u{0:x4}' -f $code)) }
        else { [void]$builder.Append($ch) }
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-SyncoraJson {
    <#
    .SYNOPSIS
    Serialises dictionaries, arrays, strings, numbers, booleans, timestamps and
    null to compact, ASCII-only JSON, identically on 5.1 and 7.

    .DESCRIPTION
    ConvertTo-Json differs between the two (depth limits, 5.1 escaping of < > & ').
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] $Value,
        [int]$Depth = 0
    )

    if ($Depth -gt 10) { return 'null' }
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) {
        if ($Value) { return 'true' }
        return 'false'
    }
    if ($Value -is [string]) { return (ConvertTo-SyncoraJsonString -Value $Value) }
    if ($Value -is [char]) { return (ConvertTo-SyncoraJsonString -Value ([string]$Value)) }
    if ($Value -is [DateTime] -or $Value -is [DateTimeOffset]) {
        return (ConvertTo-SyncoraJsonString -Value (Format-SyncoraTimestamp -Value $Value))
    }
    if (Test-SyncoraNumber -Value $Value) {
        if ($Value -is [double] -or $Value -is [single]) {
            $d = [double]$Value
            if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return 'null' }
            return $d.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
        }
        return [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $Value)
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($key in $Value.Keys) {
            $parts.Add((ConvertTo-SyncoraJsonString -Value ([string]$key)) + ':' + (ConvertTo-SyncoraJson -Value $Value[$key] -Depth ($Depth + 1)))
        }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($item in $Value) {
            $parts.Add((ConvertTo-SyncoraJson -Value $item -Depth ($Depth + 1)))
        }
        return '[' + ($parts -join ',') + ']'
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $dict = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) { $dict[$p.Name] = $p.Value }
        return (ConvertTo-SyncoraJson -Value $dict -Depth $Depth)
    }
    return (ConvertTo-SyncoraJsonString -Value ([string]$Value))
}

function ConvertTo-SyncoraSafeValue {
    <#
    .SYNOPSIS
    Returns the value if it matches the field kind, otherwise "<redacted>".
    #>
    [CmdletBinding()]
    [OutputType([long], [bool], [string])]
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [AllowNull()] $Value
    )

    if ($null -eq $Value) { return $null }

    switch ($Kind) {
        'count' {
            if (Test-SyncoraNumber -Value $Value) {
                $d = [double]$Value
                if ($d -ge 0 -and $d -le 1e15 -and [Math]::Floor($d) -eq $d) { return [long]$d }
            }
            return $script:SyncoraRedacted
        }
        'int' {
            if (Test-SyncoraNumber -Value $Value) {
                $d = [double]$Value
                if ([Math]::Abs($d) -le 1e15 -and [Math]::Floor($d) -eq $d) { return [long]$d }
            }
            return $script:SyncoraRedacted
        }
        'bool' {
            if ($Value -is [bool]) { return $Value }
            return $script:SyncoraRedacted
        }
        'timestamp' {
            if ($Value -is [DateTime] -or $Value -is [DateTimeOffset]) { return (Format-SyncoraTimestamp -Value $Value) }
        }
        'guid' {
            if ($Value -is [guid]) { return $Value.ToString() }
        }
    }

    if ($Value -isnot [string]) { return $script:SyncoraRedacted }
    $pattern = $script:SyncoraKindPatterns[$Kind]
    if ($null -eq $pattern) { return $script:SyncoraRedacted }
    if ($Value -cmatch $pattern -and $Value -cmatch $script:SyncoraSafeStringPattern) { return $Value }
    return $script:SyncoraRedacted
}

function ConvertTo-SyncoraSafeRecord {
    <#
    .SYNOPSIS
    Keeps only whitelisted fields with values of their kind; counts the rest.

    .OUTPUTS
    An ordered dictionary; droppedFields is added when a field was dropped.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()] $Data,
        [string[]]$Reserved = @()
    )

    $safe = [ordered]@{}
    if ($null -eq $Data) { return $safe }
    $dropped = 0

    $names = New-Object System.Collections.Generic.List[string]
    $values = New-Object System.Collections.ArrayList
    if ($Data -is [System.Collections.IDictionary]) {
        foreach ($key in $Data.Keys) { $names.Add([string]$key); [void]$values.Add($Data[$key]) }
    }
    elseif ($Data -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Data.PSObject.Properties) { $names.Add([string]$p.Name); [void]$values.Add($p.Value) }
    }
    else {
        $safe['droppedFields'] = 1
        return $safe
    }

    if ($names.Count -eq 0) { return $safe }
    # Sorted, so that a line reads the same whatever order the caller used.
    $order = @(0..($names.Count - 1) | Sort-Object -Property @{ Expression = { $names[$_] } } -CaseSensitive)
    foreach ($i in $order) {
        $name = $names[$i]
        $kind = $null
        if ($Reserved -cnotcontains $name -and $script:SyncoraFieldKinds.ContainsKey($name)) {
            # Field names are matched case-sensitively.
            foreach ($known in $script:SyncoraFieldKinds.Keys) {
                if ($known -ceq $name) { $kind = $script:SyncoraFieldKinds[$known]; break }
            }
        }
        if ($null -eq $kind) {
            $dropped++
            continue
        }
        $safe[$name] = ConvertTo-SyncoraSafeValue -Kind $kind -Value $values[$i]
    }

    if ($dropped -gt 0) { $safe['droppedFields'] = $dropped }
    return $safe
}

function Test-SyncoraInteractive {
    <#
    .SYNOPSIS
    True when a person can answer a prompt: an interactive session, no
    -NonInteractive and no redirected input.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([switch]$NonInteractive)

    if ($NonInteractive) { return $false }
    if (-not [Environment]::UserInteractive) { return $false }
    try {
        if ([Console]::IsInputRedirected) { return $false }
    }
    catch {
        return $false
    }
    return $true
}

function Get-SyncoraLogLevel {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Level, [string]$Default = 'info')

    if ($Level -and $script:SyncoraLogLevels.ContainsKey($Level.ToLowerInvariant())) {
        return $Level.ToLowerInvariant()
    }
    return $Default
}

function Initialize-SyncoraLog {
    <#
    .SYNOPSIS
    Starts the run's log. Lines are kept in memory until Initialize-SyncoraLogTarget
    names the directory (after the configuration is read), so every line of a
    run lands in the same file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunId,
        [string]$ConnectorVersion = '0.0.0',
        [string]$Level = 'info',
        [bool]$Interactive = $false,
        [switch]$Quiet,
        [string]$ConsoleMode = 'auto'
    )

    $psVersion = '0.0'
    try { $psVersion = $PSVersionTable.PSVersion.ToString() } catch { $psVersion = '0.0' }

    $script:SyncoraLogState = @{
        RunId            = $RunId
        ConnectorVersion = $ConnectorVersion
        PsVersion        = $psVersion
        Level            = (Get-SyncoraLogLevel -Level $Level)
        Interactive      = $Interactive
        Quiet            = [bool]$Quiet
        ConsoleMode      = $ConsoleMode
        Directory        = $null
        MaxBytes         = [long](10 * 1024 * 1024)
        Pending          = (New-Object System.Collections.ArrayList)
        CurrentDate      = $null
        CurrentIndex     = 0
        CurrentSize      = [long]0
        Failures         = 0
    }
}

function Test-SyncoraLogLevelEnabled {
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Level, [string]$Threshold)

    return ($script:SyncoraLogLevels[$Level] -ge $script:SyncoraLogLevels[$Threshold])
}

function Get-SyncoraLogFilePath {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Directory, [string]$Date, [int]$Index)

    if ($Index -le 0) { return [IO.Path]::Combine($Directory, ('connector-{0}.jsonl' -f $Date)) }
    return [IO.Path]::Combine($Directory, ('connector-{0}.{1}.jsonl' -f $Date, $Index))
}

function Add-SyncoraLogFileLine {
    # Appends one line, rolling to the next index when the file is full.
    [CmdletBinding()]
    param([string]$Line)

    $state = $script:SyncoraLogState
    $date = [DateTime]::Now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    if ($state.CurrentDate -ne $date) {
        $state.CurrentDate = $date
        $state.CurrentIndex = 0
        $pattern = '^connector-' + [regex]::Escape($date) + '\.([0-9]+)\.jsonl$'
        foreach ($file in [IO.Directory]::GetFiles($state.Directory, ('connector-{0}*.jsonl' -f $date))) {
            $m = [regex]::Match([IO.Path]::GetFileName($file), $pattern)
            if ($m.Success -and [int]$m.Groups[1].Value -gt $state.CurrentIndex) { $state.CurrentIndex = [int]$m.Groups[1].Value }
        }
        $state.CurrentSize = [long]0
        $current = Get-SyncoraLogFilePath -Directory $state.Directory -Date $date -Index $state.CurrentIndex
        if ([IO.File]::Exists($current)) { $state.CurrentSize = (New-Object IO.FileInfo $current).Length }
    }

    $bytes = [long]($Line.Length + 1)
    if ($state.CurrentSize -gt 0 -and ($state.CurrentSize + $bytes) -gt $state.MaxBytes -and $state.CurrentIndex -lt 999) {
        $state.CurrentIndex++
        $state.CurrentSize = [long]0
        $next = Get-SyncoraLogFilePath -Directory $state.Directory -Date $date -Index $state.CurrentIndex
        if ([IO.File]::Exists($next)) { $state.CurrentSize = (New-Object IO.FileInfo $next).Length }
    }

    $path = Get-SyncoraLogFilePath -Directory $state.Directory -Date $date -Index $state.CurrentIndex
    $encoding = New-Object System.Text.UTF8Encoding $false
    # Another run (the one holding the mutex) may be appending: retry briefly.
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            [IO.File]::AppendAllText($path, $Line + "`n", $encoding)
            $state.CurrentSize += $bytes
            return
        }
        catch [System.IO.IOException] {
            Start-Sleep -Milliseconds (20 * $attempt)
        }
    }
    $state.Failures++
}

function Initialize-SyncoraLogTarget {
    <#
    .SYNOPSIS
    Names the log directory and settings, then writes the lines kept so far.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [string]$Level,
        [int]$MaxFileMB = 10,
        # For tests: a size limit below 1 MB.
        [long]$MaxFileBytes = 0,
        [string]$ConsoleMode
    )

    try {
        $state = $script:SyncoraLogState
        if ($null -eq $state) { return }
        if ($Level) { $state.Level = Get-SyncoraLogLevel -Level $Level -Default $state.Level }
        if ($ConsoleMode) { $state.ConsoleMode = $ConsoleMode }
        if ($MaxFileBytes -gt 0) { $state.MaxBytes = $MaxFileBytes } else { $state.MaxBytes = [long]$MaxFileMB * 1024 * 1024 }
        [void][IO.Directory]::CreateDirectory($Directory)
        $state.Directory = $Directory
        $state.CurrentDate = $null

        $pending = @($state.Pending)
        $state.Pending.Clear()
        foreach ($item in $pending) {
            if ($item.Always -or (Test-SyncoraLogLevelEnabled -Level $item.Level -Threshold $state.Level)) {
                Add-SyncoraLogFileLine -Line $item.Line
            }
        }
    }
    catch {
        if ($null -ne $script:SyncoraLogState) { $script:SyncoraLogState.Failures++ }
    }
}

function Write-SyncoraLog {
    <#
    .SYNOPSIS
    Writes one JSON line: ts, level, runId, event, connectorVersion, psVersion
    and the whitelisted fields of -Data. Never throws.

    .PARAMETER Name
    A lower-case event name such as run.start or config.loaded (alias -Event).

    .PARAMETER Always
    Written whatever the level (run.start and run.end).
    #>
    [CmdletBinding()]
    param(
        [Alias('Event')]
        [string]$Name = 'unknown',
        [string]$Level = 'info',
        [AllowNull()] $Data = $null,
        [switch]$Always
    )

    try {
        $state = $script:SyncoraLogState
        if ($null -eq $state) { return }

        $lvl = Get-SyncoraLogLevel -Level $Level
        $eventName = 'invalid_event'
        if ($Name -cmatch '^[a-z][a-z0-9_.]{0,63}$') { $eventName = $Name }

        $record = [ordered]@{
            ts               = (Format-SyncoraTimestamp -Value ([DateTime]::UtcNow))
            level            = $lvl
            runId            = $state.RunId
            event            = $eventName
            connectorVersion = $state.ConnectorVersion
            psVersion        = $state.PsVersion
        }
        $safe = ConvertTo-SyncoraSafeRecord -Data $Data -Reserved $script:SyncoraReservedLogFields
        foreach ($key in $safe.Keys) { $record[$key] = $safe[$key] }
        $line = ConvertTo-SyncoraJson -Value $record

        if ($null -eq $state.Directory) {
            [void]$state.Pending.Add(@{ Level = $lvl; Always = [bool]$Always; Line = $line })
        }
        elseif ($Always -or (Test-SyncoraLogLevelEnabled -Level $lvl -Threshold $state.Level)) {
            Add-SyncoraLogFileLine -Line $line
        }

        Write-SyncoraConsoleLine -Level $lvl -EventName $eventName -Fields $safe -Always:$Always
    }
    catch {
        try { if ($null -ne $script:SyncoraLogState) { $script:SyncoraLogState.Failures++ } } catch { $null = $_ }
    }
}

function Write-SyncoraConsoleLine {
    # The human-readable mirror, on standard error so that standard output stays
    # free for data (the -Test JSON). Only the already sanitised fields.
    [CmdletBinding()]
    param([string]$Level, [string]$EventName, $Fields, [switch]$Always)

    $state = $script:SyncoraLogState
    if ($state.Quiet) { return }
    $show = $false
    if ($state.ConsoleMode -eq 'always') { $show = $true }
    elseif ($state.ConsoleMode -eq 'auto' -and $state.Interactive) { $show = $true }
    if (-not $show) { return }
    if (-not $Always -and -not (Test-SyncoraLogLevelEnabled -Level $Level -Threshold $state.Level)) { return }

    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add([DateTime]::Now.ToString('HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))
    $parts.Add($Level.ToUpperInvariant().PadRight(5))
    $parts.Add($EventName)
    foreach ($key in $Fields.Keys) {
        $value = $Fields[$key]
        if ($value -is [bool]) { $value = $value.ToString().ToLowerInvariant() }
        $parts.Add(('{0}={1}' -f $key, $value))
    }
    try { [Console]::Error.WriteLine(($parts -join ' ')) } catch { $null = $_ }
}

function Complete-SyncoraLog {
    <#
    .SYNOPSIS
    Ends the run's log: lines still in memory (the configuration never loaded)
    go to the default directory.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$DefaultDirectory)

    try {
        $state = $script:SyncoraLogState
        if ($null -eq $state) { return }
        if ($null -eq $state.Directory) {
            Initialize-SyncoraLogTarget -Directory $DefaultDirectory
        }
    }
    catch {
        $null = $_
    }
}

function Get-SyncoraLogTargetDirectory {
    # The run's log directory, or -Default before it is known.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Default)
    if ($null -ne $script:SyncoraLogState -and $script:SyncoraLogState.Directory) { return $script:SyncoraLogState.Directory }
    return $Default
}

function Get-SyncoraLogFailureCount {
    [CmdletBinding()]
    [OutputType([int])]
    param()
    if ($null -eq $script:SyncoraLogState) { return 0 }
    return [int]$script:SyncoraLogState.Failures
}

function Remove-SyncoraExpiredLog {
    <#
    .SYNOPSIS
    Deletes connector log files last written more than -RetentionDays ago.
    Only files named connector-YYYY-MM-DD[.N].jsonl are touched. Never throws.

    .OUTPUTS
    The number of files deleted.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][int]$RetentionDays,
        [DateTime]$Now = [DateTime]::UtcNow
    )

    $deleted = 0
    try {
        if (-not [IO.Directory]::Exists($Directory)) { return 0 }
        $cutoff = $Now.ToUniversalTime().AddDays(-$RetentionDays)
        foreach ($file in [IO.Directory]::GetFiles($Directory, 'connector-*.jsonl')) {
            $name = [IO.Path]::GetFileName($file)
            if ($name -cnotmatch '^connector-[0-9]{4}-[0-9]{2}-[0-9]{2}(\.[0-9]+)?\.jsonl$') { continue }
            try {
                if ([IO.File]::GetLastWriteTimeUtc($file) -lt $cutoff) {
                    if ($PSCmdlet.ShouldProcess($name, 'Delete expired log file')) {
                        [IO.File]::Delete($file)
                        $deleted++
                    }
                }
            }
            catch {
                $null = $_
            }
        }
    }
    catch {
        $null = $_
    }
    return $deleted
}

function Read-SyncoraStatus {
    <#
    .SYNOPSIS
    Reads status.json, re-sanitising every entry. Returns $null when absent or unreadable.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory = $true)][string]$Path)

    try {
        if (-not [IO.File]::Exists($Path)) { return $null }
        $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
        if (-not $text.Trim()) { return $null }
        $parsed = ConvertFrom-Json -InputObject $text
        if ($parsed -isnot [System.Management.Automation.PSCustomObject]) { return $null }

        $lastRun = $null
        $history = New-Object System.Collections.ArrayList
        $lastSuccessAt = $null
        foreach ($p in $parsed.PSObject.Properties) {
            if ($p.Name -ceq 'lastRun' -and $null -ne $p.Value) { $lastRun = ConvertTo-SyncoraSafeRecord -Data $p.Value }
            elseif ($p.Name -ceq 'lastSuccessAt') { $lastSuccessAt = ConvertTo-SyncoraSafeValue -Kind 'timestamp' -Value $p.Value }
            elseif ($p.Name -ceq 'history' -and $null -ne $p.Value) {
                foreach ($entry in @($p.Value)) {
                    if ($null -ne $entry) { [void]$history.Add((ConvertTo-SyncoraSafeRecord -Data $entry)) }
                }
            }
        }
        if ($lastSuccessAt -eq $script:SyncoraRedacted) { $lastSuccessAt = $null }
        return [ordered]@{
            version       = 1
            lastRun       = $lastRun
            lastSuccessAt = $lastSuccessAt
            history       = @($history)
        }
    }
    catch {
        return $null
    }
}

function Write-SyncoraStatus {
    <#
    .SYNOPSIS
    Records a run in status.json: { version, lastRun, lastSuccessAt, history (newest first) }.
    Only whitelisted fields are kept (see $script:SyncoraFieldKinds). Never throws.

    .PARAMETER Run
    runId, startedAt, endedAt, durationMs, exitCode, code, mode, connectorVersion,
    psVersion and any other whitelisted field (counts, tokenExpiresAt, daysToExpiry ...).

    .OUTPUTS
    $true when written.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)] $Run,
        [int]$HistorySize = 20
    )

    try {
        $safe = ConvertTo-SyncoraSafeRecord -Data $Run
        $previous = Read-SyncoraStatus -Path $Path

        $history = New-Object System.Collections.ArrayList
        [void]$history.Add($safe)
        $lastSuccessAt = $null
        if ($null -ne $previous) {
            $lastSuccessAt = $previous.lastSuccessAt
            foreach ($entry in $previous.history) {
                if ($history.Count -ge $HistorySize) { break }
                [void]$history.Add($entry)
            }
        }
        if ($safe.Contains('exitCode') -and $safe['exitCode'] -is [long] -and $safe['exitCode'] -eq 0 -and $safe.Contains('endedAt')) {
            $lastSuccessAt = $safe['endedAt']
        }

        $document = [ordered]@{
            version       = 1
            lastRun       = $safe
            lastSuccessAt = $lastSuccessAt
            history       = @($history)
        }
        $json = ConvertTo-SyncoraJson -Value $document

        $directory = [IO.Path]::GetDirectoryName($Path)
        if ($directory) { [void][IO.Directory]::CreateDirectory($directory) }
        $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        [IO.File]::WriteAllText($temp, $json, (New-Object System.Text.UTF8Encoding $false))
        for ($attempt = 1; $attempt -le 5; $attempt++) {
            try {
                if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
                [IO.File]::Move($temp, $Path)
                return $true
            }
            catch [System.IO.IOException] {
                Start-Sleep -Milliseconds (20 * $attempt)
            }
        }
        try { [IO.File]::Delete($temp) } catch { $null = $_ }
        return $false
    }
    catch {
        return $false
    }
}
