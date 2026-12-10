# The calendar snapshot: build, validate and serialise it (issue #22).
#
# The shape is the server's contract (packages/contract/src/snapshot.ts,
# packages/contract/schema/snapshot.schema.json). Test-SyncoraSnapshot checks
# the same rules here, because Windows PowerShell 5.1 has no JSON Schema
# validator: a snapshot that would be refused is caught on this machine,
# before anything is sent. Its issues name paths and rules, never values.

$script:SyncoraSnapshotVersion = 1
$script:SyncoraMaxSnapshotEvents = 3000
$script:SyncoraMaxWindowDays = 400
$script:SyncoraClientName = 'SyncoraConnector'
$script:SyncoraAvailabilities = @('free', 'busy', 'tentative', 'out_of_office', 'working_elsewhere', 'unknown')
$script:SyncoraEventKeys = @('id', 'start', 'end', 'allDay', 'timeZone', 'subject', 'location', 'availability', 'private', 'recurring')
$script:SyncoraSnapshotKeys = @('version', 'window', 'complete', 'generatedAt', 'client', 'events')
$script:SyncoraDateOnlyPattern = '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
$script:SyncoraDateTimePattern = '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]{1,9})?)?(Z|[+-][0-9]{2}:[0-9]{2})$'
$script:SyncoraOpaqueIdPattern = '^[A-Za-z0-9._:\-=+/]+$'
$script:SyncoraClientNamePattern = '^[A-Za-z0-9._ -]+$'
$script:SyncoraClientVersionPattern = '^[A-Za-z0-9._+-]+$'

function Format-SyncoraUtcInstant {
    <#
    .SYNOPSIS
    yyyy-MM-ddTHH:mm:ssZ of a UTC instant. A DateTime of kind Local is
    converted; Utc and Unspecified (what Outlook's StartUTC returns over COM)
    are taken as UTC.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Value)

    $dt = $null
    if ($Value -is [DateTimeOffset]) { $dt = $Value.UtcDateTime }
    else {
        $dt = [DateTime]$Value
        if ($dt.Kind -eq [DateTimeKind]::Local) { $dt = $dt.ToUniversalTime() }
    }
    return $dt.ToString("yyyy'-'MM'-'dd'T'HH':'mm':'ss'Z'", [Globalization.CultureInfo]::InvariantCulture)
}

function Format-SyncoraDate {
    # yyyy-MM-dd of a date as it is (no time zone conversion).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][DateTime]$Value)
    return $Value.ToString("yyyy'-'MM'-'dd", [Globalization.CultureInfo]::InvariantCulture)
}

function New-SyncoraSnapshotEvent {
    <#
    .SYNOPSIS
    One snapshot event as an ordered hashtable in the contract's key order.
    timeZone, subject and location are left out when $null.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Start,
        [Parameter(Mandatory = $true)][string]$End,
        [bool]$AllDay = $false,
        [AllowNull()][string]$TimeZone,
        [AllowNull()][string]$Subject,
        [AllowNull()][string]$Location,
        [string]$Availability = 'busy',
        [bool]$Private = $false,
        [bool]$Recurring = $false
    )

    $e = [ordered]@{
        id    = $Id
        start = $Start
        end   = $End
    }
    $e['allDay'] = $AllDay
    if ($TimeZone) { $e['timeZone'] = $TimeZone }
    if ($Subject) { $e['subject'] = $Subject }
    if ($Location) { $e['location'] = $Location }
    $e['availability'] = $Availability
    $e['private'] = $Private
    $e['recurring'] = $Recurring
    return $e
}

function New-SyncoraSnapshot {
    <#
    .SYNOPSIS
    The snapshot: { version, window { start, end }, complete, generatedAt,
    client { name, version }, events }.

    .PARAMETER WindowStart
    The window's start: a DateTime (formatted as UTC) or an ISO string.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Events = @(),
        [Parameter(Mandatory = $true)] $WindowStart,
        [Parameter(Mandatory = $true)] $WindowEnd,
        [Parameter(Mandatory = $true)][bool]$Complete,
        [Parameter(Mandatory = $true)][string]$ConnectorVersion,
        $GeneratedAt = [DateTime]::UtcNow
    )

    $start = $WindowStart
    if ($start -isnot [string]) { $start = Format-SyncoraUtcInstant -Value $start }
    $end = $WindowEnd
    if ($end -isnot [string]) { $end = Format-SyncoraUtcInstant -Value $end }

    $list = New-Object System.Collections.ArrayList
    foreach ($e in @($Events)) { if ($null -ne $e) { [void]$list.Add($e) } }

    $snapshot = [ordered]@{}
    $snapshot['version'] = $script:SyncoraSnapshotVersion
    $snapshot['window'] = [ordered]@{ start = $start; end = $end }
    $snapshot['complete'] = $Complete
    $snapshot['generatedAt'] = Format-SyncoraUtcInstant -Value $GeneratedAt
    $snapshot['client'] = [ordered]@{ name = $script:SyncoraClientName; version = $ConnectorVersion }
    $snapshot['events'] = $list.ToArray()
    return $snapshot
}

function Get-SyncoraEventInstant {
    # The instant of an event boundary (an all-day date is UTC midnight), or $null.
    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param([string]$Value, [bool]$AllDay)

    $text = $Value
    if ($AllDay) { $text = $Value + 'T00:00:00Z' }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if ([DateTimeOffset]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    return $null
}

function Test-SyncoraJsonKind {
    # JSON kinds of hashtable values: string, boolean, integer, object, array.
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()] $Value, [string]$Kind)

    if ($null -eq $Value) { return $false }
    switch ($Kind) {
        'string' { return ($Value -is [string]) }
        'boolean' { return ($Value -is [bool]) }
        'integer' { return ((Test-SyncoraNumber -Value $Value) -and [Math]::Floor([double]$Value) -eq [double]$Value) }
        'object' { return ($Value -is [System.Collections.IDictionary]) }
        'array' { return ($Value -isnot [string] -and $Value -isnot [System.Collections.IDictionary] -and $Value -is [System.Collections.IEnumerable]) }
    }
    return $false
}

function Add-SyncoraUnknownKeyIssue {
    # Adds an issue per key that is not allowed (the key is named only when it looks like a key).
    [CmdletBinding()]
    param($Object, [string[]]$Allowed, [string]$Path, [System.Collections.Generic.List[string]]$Issues)

    foreach ($key in @($Object.Keys)) {
        $name = [string]$key
        if ($Allowed -cnotcontains $name) {
            $shown = '<key>'
            if ($name -cmatch '^[A-Za-z][A-Za-z0-9]{0,31}$') { $shown = $name }
            $Issues.Add(('{0}: unknown key {1}' -f $Path, $shown))
        }
    }
}

function Test-SyncoraSnapshot {
    <#
    .SYNOPSIS
    Re-validates a snapshot against the contract's rules. Returns the issues as
    content-free "path: rule" strings (at most 20, unrolled); nothing when valid.

    .DESCRIPTION
    Strict keys everywhere; version 1; window start and end as ISO date-times
    with offset, end after start, at most 400 days; complete a boolean;
    generatedAt and client as the contract says; at most 3000 events; each
    event with an opaque id, dates matching allDay, end not before start,
    timeZone an IANA name, subject and location at most 500 characters,
    availability one of the six values, booleans; ids unique.
    #>
    [CmdletBinding()]
    [OutputType([string], [string[]])]
    param([AllowNull()] $Snapshot)

    $issues = New-Object System.Collections.Generic.List[string]
    if ($Snapshot -isnot [System.Collections.IDictionary]) { return '(root): must be an object' }
    Add-SyncoraUnknownKeyIssue -Object $Snapshot -Allowed $script:SyncoraSnapshotKeys -Path '(root)' -Issues $issues

    foreach ($required in @('version', 'window', 'complete', 'events')) {
        if (-not $Snapshot.Contains($required)) { $issues.Add(('{0}: required' -f $required)) }
    }

    if ($Snapshot.Contains('version') -and -not ((Test-SyncoraJsonKind -Value $Snapshot['version'] -Kind 'integer') -and [double]$Snapshot['version'] -eq $script:SyncoraSnapshotVersion)) {
        $issues.Add(('version: must be {0}' -f $script:SyncoraSnapshotVersion))
    }
    if ($Snapshot.Contains('complete') -and -not (Test-SyncoraJsonKind -Value $Snapshot['complete'] -Kind 'boolean')) {
        $issues.Add('complete: must be a boolean')
    }

    if ($Snapshot.Contains('window')) {
        $window = $Snapshot['window']
        if (-not (Test-SyncoraJsonKind -Value $window -Kind 'object')) {
            $issues.Add('window: must be an object')
        }
        else {
            Add-SyncoraUnknownKeyIssue -Object $window -Allowed @('start', 'end') -Path 'window' -Issues $issues
            $ok = $true
            foreach ($k in @('start', 'end')) {
                if (-not $window.Contains($k) -or -not (Test-SyncoraJsonKind -Value $window[$k] -Kind 'string') -or $window[$k] -cnotmatch $script:SyncoraDateTimePattern) {
                    $issues.Add(('window.{0}: must be an ISO date-time with offset' -f $k))
                    $ok = $false
                }
            }
            if ($ok) {
                $ws = Get-SyncoraEventInstant -Value $window['start'] -AllDay $false
                $we = Get-SyncoraEventInstant -Value $window['end'] -AllDay $false
                if ($null -eq $ws -or $null -eq $we -or -not ($we -gt $ws)) {
                    $issues.Add('window.end: must be after window.start')
                }
                elseif (($we - $ws).TotalDays -gt $script:SyncoraMaxWindowDays) {
                    $issues.Add(('window: must not exceed {0} days' -f $script:SyncoraMaxWindowDays))
                }
            }
        }
    }

    if ($Snapshot.Contains('generatedAt')) {
        $g = $Snapshot['generatedAt']
        if (-not (Test-SyncoraJsonKind -Value $g -Kind 'string') -or $g -cnotmatch $script:SyncoraDateTimePattern) {
            $issues.Add('generatedAt: must be an ISO date-time with offset')
        }
    }

    if ($Snapshot.Contains('client')) {
        $client = $Snapshot['client']
        if (-not (Test-SyncoraJsonKind -Value $client -Kind 'object')) {
            $issues.Add('client: must be an object')
        }
        else {
            Add-SyncoraUnknownKeyIssue -Object $client -Allowed @('name', 'version') -Path 'client' -Issues $issues
            $n = $null
            if ($client.Contains('name')) { $n = $client['name'] }
            if (-not (Test-SyncoraJsonKind -Value $n -Kind 'string') -or $n.Length -lt 1 -or $n.Length -gt 64 -or $n -cnotmatch $script:SyncoraClientNamePattern) {
                $issues.Add('client.name: must be 1 to 64 letters, digits, spaces, dots, dashes or underscores')
            }
            $v = $null
            if ($client.Contains('version')) { $v = $client['version'] }
            if (-not (Test-SyncoraJsonKind -Value $v -Kind 'string') -or $v.Length -lt 1 -or $v.Length -gt 32 -or $v -cnotmatch $script:SyncoraClientVersionPattern) {
                $issues.Add('client.version: must be a version of 1 to 32 characters')
            }
        }
    }

    if ($Snapshot.Contains('events')) {
        $events = $Snapshot['events']
        if (-not (Test-SyncoraJsonKind -Value $events -Kind 'array')) {
            $issues.Add('events: must be an array')
        }
        else {
            $all = @($events)
            if ($all.Count -gt $script:SyncoraMaxSnapshotEvents) {
                $issues.Add(('events: must hold at most {0} events' -f $script:SyncoraMaxSnapshotEvents))
            }
            # Ids compare exactly (case-sensitive), as the server does.
            $seen = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([StringComparer]::Ordinal)
            for ($i = 0; $i -lt $all.Count; $i++) {
                if ($issues.Count -ge 20) { break }
                Test-SyncoraSnapshotEvent -SnapshotEvent $all[$i] -Path ('events.{0}' -f $i) -Issues $issues
                $e = $all[$i]
                if ($e -is [System.Collections.IDictionary] -and $e.Contains('id') -and $e['id'] -is [string]) {
                    if (-not $seen.Add($e['id'])) { $issues.Add(('events.{0}.id: duplicate event id' -f $i)) }
                }
            }
        }
    }

    # Unrolled: use @(Test-SyncoraSnapshot ...) for a list.
    if ($issues.Count -gt 20) { return [string[]]$issues.GetRange(0, 20).ToArray() }
    return [string[]]$issues.ToArray()
}

function Test-SyncoraSnapshotEvent {
    <#
    .SYNOPSIS
    Adds the issues of one snapshot event to -Issues (see Test-SyncoraSnapshot).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()] $SnapshotEvent,
        [string]$Path = 'event',
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Issues
    )

    if (-not (Test-SyncoraJsonKind -Value $SnapshotEvent -Kind 'object')) {
        $Issues.Add(('{0}: must be an object' -f $Path))
        return
    }
    $e = $SnapshotEvent
    Add-SyncoraUnknownKeyIssue -Object $e -Allowed $script:SyncoraEventKeys -Path $Path -Issues $Issues

    $id = $null
    if ($e.Contains('id')) { $id = $e['id'] }
    if (-not (Test-SyncoraJsonKind -Value $id -Kind 'string') -or $id.Length -lt 1 -or $id.Length -gt 256 -or $id -cnotmatch $script:SyncoraOpaqueIdPattern) {
        $Issues.Add(('{0}.id: must be an opaque identifier of 1 to 256 characters' -f $Path))
    }

    $allDay = $false
    if ($e.Contains('allDay')) {
        if (Test-SyncoraJsonKind -Value $e['allDay'] -Kind 'boolean') { $allDay = $e['allDay'] }
        else { $Issues.Add(('{0}.allDay: must be a boolean' -f $Path)) }
    }
    $pattern = $script:SyncoraDateTimePattern
    $what = 'an ISO date-time with offset'
    if ($allDay) {
        $pattern = $script:SyncoraDateOnlyPattern
        $what = 'YYYY-MM-DD for an all-day event'
    }
    $bothOk = $true
    foreach ($k in @('start', 'end')) {
        $v = $null
        if ($e.Contains($k)) { $v = $e[$k] }
        if (-not (Test-SyncoraJsonKind -Value $v -Kind 'string') -or $v.Length -gt 40 -or $v -cnotmatch $pattern) {
            $Issues.Add(('{0}.{1}: {1} must be {2}' -f $Path, $k, $what))
            $bothOk = $false
        }
    }
    if ($bothOk) {
        $s = Get-SyncoraEventInstant -Value $e['start'] -AllDay $allDay
        $en = Get-SyncoraEventInstant -Value $e['end'] -AllDay $allDay
        if ($null -ne $s -and $null -ne $en -and $en -lt $s) {
            $Issues.Add(('{0}.end: end must not be before start' -f $Path))
        }
    }

    if ($e.Contains('timeZone') -and $null -ne $e['timeZone']) {
        $tz = $e['timeZone']
        if (-not (Test-SyncoraJsonKind -Value $tz -Kind 'string') -or $tz.Length -lt 1 -or $tz.Length -gt 64 -or $tz -cnotmatch '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){0,3}$|^UTC$') {
            $Issues.Add(('{0}.timeZone: must be an IANA time zone name' -f $Path))
        }
    }
    foreach ($k in @('subject', 'location')) {
        if ($e.Contains($k) -and $null -ne $e[$k]) {
            if (-not (Test-SyncoraJsonKind -Value $e[$k] -Kind 'string') -or $e[$k].Length -gt 500) {
                $Issues.Add(('{0}.{1}: must be a string of at most 500 characters' -f $Path, $k))
            }
        }
    }
    if ($e.Contains('availability')) {
        $a = $e['availability']
        if (-not (Test-SyncoraJsonKind -Value $a -Kind 'string') -or $script:SyncoraAvailabilities -cnotcontains $a) {
            $Issues.Add(('{0}.availability: must be one of {1}' -f $Path, ($script:SyncoraAvailabilities -join ', ')))
        }
    }
    foreach ($k in @('private', 'recurring')) {
        if ($e.Contains($k) -and -not (Test-SyncoraJsonKind -Value $e[$k] -Kind 'boolean')) {
            $Issues.Add(('{0}.{1}: must be a boolean' -f $Path, $k))
        }
    }
}

function ConvertTo-SyncoraPrettyJson {
    # Indented JSON (two spaces), same escaping as ConvertTo-SyncoraJson.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $Value, [int]$Indent = 0)

    $pad = ' ' * (2 * ($Indent + 1))
    $close = ' ' * (2 * $Indent)
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return '{}' }
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($key in $Value.Keys) {
            $parts.Add($pad + (ConvertTo-SyncoraJsonString -Value ([string]$key)) + ': ' + (ConvertTo-SyncoraPrettyJson -Value $Value[$key] -Indent ($Indent + 1)))
        }
        return "{`n" + ($parts -join ",`n") + "`n" + $close + '}'
    }
    if ($null -ne $Value -and $Value -isnot [string] -and $Value -is [System.Collections.IEnumerable]) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($item in $Value) { $parts.Add($pad + (ConvertTo-SyncoraPrettyJson -Value $item -Indent ($Indent + 1))) }
        if ($parts.Count -eq 0) { return '[]' }
        return "[`n" + ($parts -join ",`n") + "`n" + $close + ']'
    }
    return (ConvertTo-SyncoraJson -Value $Value)
}

function ConvertTo-SyncoraSnapshotJson {
    <#
    .SYNOPSIS
    The snapshot as JSON: keys in the order built, compact by default or
    indented with -Pretty. ASCII-only: every character outside printable ASCII
    is written as \uXXXX, so any subject survives any code page.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Snapshot, [switch]$Pretty)

    if ($Pretty) { return (ConvertTo-SyncoraPrettyJson -Value $Snapshot) }
    return (ConvertTo-SyncoraJson -Value $Snapshot)
}

function Get-SyncoraScanWindow {
    <#
    .SYNOPSIS
    The scan window from window.pastDays and window.futureDays: local midnight
    pastDays before today to local midnight futureDays after today, as UTC.
    Returns @{ Start; End } (DateTime, kind Utc).

    .DESCRIPTION
    A midnight that does not exist (a zone that changes its clocks at
    midnight) moves to the first valid time after it. The window is clipped to
    400 days, which a daylight saving change could otherwise pass by an hour.
    With window.fromServer, a sync run uses Get-SyncoraServerWindow instead.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Config,
        [DateTime]$Now = [DateTime]::Now,
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Local
    )

    $today = [DateTime]::SpecifyKind($Now.Date, [DateTimeKind]::Unspecified)
    $bounds = @()
    foreach ($local in @($today.AddDays(-[int]$Config['window']['pastDays']), $today.AddDays([int]$Config['window']['futureDays']))) {
        $t = $local
        $guard = 0
        while ($TimeZone.IsInvalidTime($t) -and $guard -lt 240) { $t = $t.AddMinutes(15); $guard++ }
        $bounds += [TimeZoneInfo]::ConvertTimeToUtc($t, $TimeZone)
    }
    $start = $bounds[0]
    $end = $bounds[1]
    if (($end - $start).TotalDays -gt $script:SyncoraMaxWindowDays) { $end = $start.AddDays($script:SyncoraMaxWindowDays) }
    return @{ Start = $start; End = $end }
}

function Get-SyncoraServerWindow {
    <#
    .SYNOPSIS
    The window the server asks for (the session call's source.window, issue
    #24) as @{ Start; End } (DateTime, kind Utc), or $null when the session
    has none or it is unusable (not dates, end not after start, more than 400
    days): the caller then uses Get-SyncoraScanWindow.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()] $Session)

    if ($null -eq $Session) { return $null }
    $start = ConvertTo-SyncoraUtcDateTime -Value (Get-SyncoraJsonProperty -Object $Session -Path 'source.window.start')
    $end = ConvertTo-SyncoraUtcDateTime -Value (Get-SyncoraJsonProperty -Object $Session -Path 'source.window.end')
    if ($null -eq $start -or $null -eq $end) { return $null }
    if ($end -le $start -or ($end - $start).TotalDays -gt $script:SyncoraMaxWindowDays) { return $null }
    return @{ Start = $start; End = $end }
}

function Get-SyncoraSnapshotEventLimit {
    <#
    .SYNOPSIS
    The most events one snapshot may hold: the session call's
    server.maxSnapshotEvents (issue #25) when it is a positive whole number,
    else the contract's 3000.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowNull()] $Session)

    $value = Get-SyncoraJsonProperty -Object $Session -Path 'server.maxSnapshotEvents'
    if (Test-SyncoraNumber -Value $value) {
        $d = [double]$value
        if ($d -ge 1 -and [Math]::Floor($d) -eq $d) { return [int][Math]::Min($d, [double][int]::MaxValue) }
    }
    return $script:SyncoraMaxSnapshotEvents
}

function Limit-SyncoraSnapshotEvent {
    <#
    .SYNOPSIS
    Caps a snapshot at -MaxEvents events before it is sent. A capped snapshot
    keeps the first -MaxEvents events and is marked complete = false, so the
    server never deletes an event because it was cut off here: never a
    silently truncated "complete" snapshot.

    .OUTPUTS
    @{ Snapshot (the input when not capped, else a copy); Capped; Events (the
    count before the cap) }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Snapshot, [Parameter(Mandatory = $true)][int]$MaxEvents)

    $events = @($Snapshot['events'])
    if ($MaxEvents -lt 1 -or $events.Count -le $MaxEvents) {
        return @{ Snapshot = $Snapshot; Capped = $false; Events = $events.Count }
    }
    $copy = [ordered]@{}
    foreach ($key in $Snapshot.Keys) { $copy[$key] = $Snapshot[$key] }
    $kept = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $MaxEvents; $i++) { [void]$kept.Add($events[$i]) }
    $copy['events'] = $kept.ToArray()
    $copy['complete'] = $false
    return @{ Snapshot = $copy; Capped = $true; Events = $events.Count }
}
