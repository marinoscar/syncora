# Test mode (-Test, issue #23): print the snapshot instead of sending it, and
# the guard that keeps test mode off the network.
#
# Test mode is the one place event content is shown: the owner asked to see
# exactly what would leave the machine. It goes to the run's output (standard
# output) and to -OutFile only, never to a log, status.json or an error
# message. The log gets mode "test" and counts.
#
# No token and no network: the pipeline returns before the token (#24) and
# the API (#25) are reached, and Assert-SyncoraNetworkAllowed, which every
# request must call first, throws while a test run is in progress.

$script:SyncoraNetworkDenied = $false
$script:SyncoraTestWidth = 119
$script:SyncoraWithheld = '(withheld)'
$script:SyncoraNoSubject = '(none)'

function Assert-SyncoraNetworkAllowed {
    <#
    .SYNOPSIS
    Throws (NETWORK_IN_TEST_MODE, exit 1) in test mode. The API module (#25)
    calls it before every request, and the token module before it reads or
    asks for a token, so a mistake in the pipeline can never make a -Test run
    reach the server.

    .PARAMETER Context
    The run's context; its Mode is checked as well as the run-wide flag that
    Invoke-SyncoraMain sets for -Test.
    #>
    [CmdletBinding()]
    param($Context = $null)

    $denied = [bool]$script:SyncoraNetworkDenied
    if ($null -ne $Context -and $Context -is [System.Collections.IDictionary] -and $Context.Contains('Mode') -and $Context['Mode'] -eq 'test') { $denied = $true }
    if ($denied) {
        throw (New-SyncoraError -Code 'NETWORK_IN_TEST_MODE' -Exit $SyncoraExit.Unexpected -Message 'Test mode never uses the network or the token (a connector bug); nothing was sent.')
    }
}

function Resolve-SyncoraOutFile {
    <#
    .SYNOPSIS
    The full path of -OutFile (relative to the current location). Throws
    USAGE_INVALID (exit 2) when its folder does not exist or it names a folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = $null
    try { $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }
    catch { $full = $null }
    if (-not $full) {
        throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit $SyncoraExit.ConfigInvalid -Message '-OutFile: expected a file path.')
    }
    if ([IO.Directory]::Exists($full)) {
        throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit $SyncoraExit.ConfigInvalid -Message ('-OutFile: {0} is a folder; give a file name.' -f $full))
    }
    $dir = [IO.Path]::GetDirectoryName($full)
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        throw (New-SyncoraError -Code 'USAGE_INVALID' -Exit $SyncoraExit.ConfigInvalid -Message ('-OutFile: the folder {0} does not exist.' -f $dir))
    }
    return $full
}

function ConvertTo-SyncoraLocalText {
    <#
    .SYNOPSIS
    An event or window boundary for people: a UTC instant as yyyy-MM-dd HH:mm
    in -TimeZone; an all-day date (YYYY-MM-DD) as it is. Culture-independent.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Value,
        [bool]$AllDay = $false,
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Local
    )

    if ($AllDay) { return $Value }
    $instant = Get-SyncoraEventInstant -Value $Value -AllDay $false
    if ($null -eq $instant) { return $Value }
    $local = [TimeZoneInfo]::ConvertTimeFromUtc($instant.UtcDateTime, $TimeZone)
    return $local.ToString("yyyy'-'MM'-'dd' 'HH':'mm", [Globalization.CultureInfo]::InvariantCulture)
}

function Get-SyncoraCellText {
    <#
    .SYNOPSIS
    Text for one table cell: control characters become spaces, and text longer
    than -Width is cut with "..." at the end. Padded to -Width unless -NoPad.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [Parameter(Mandatory = $true)][int]$Width, [switch]$NoPad)

    $t = ''
    if ($null -ne $Text) { $t = [regex]::Replace($Text, '[\x00-\x1F\x7F]', ' ') }
    if ($t.Length -gt $Width) {
        if ($Width -le 3) { $t = $t.Substring(0, $Width) }
        else { $t = $t.Substring(0, $Width - 3) + '...' }
    }
    if ($NoPad) { return $t }
    return $t.PadRight($Width)
}

function Get-SyncoraTestTitle {
    <#
    .SYNOPSIS
    The title cell of one event: the subject as sent, else "(withheld)" when the
    privacy policy keeps it on this machine, else "(none)" (an empty subject).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $SnapshotEvent, [Parameter(Mandatory = $true)] $Config)

    if ($SnapshotEvent.Contains('subject') -and $SnapshotEvent['subject']) { return [string]$SnapshotEvent['subject'] }
    $privacy = $Config['privacy']
    if ($privacy['subject'] -ne 'send') { return $script:SyncoraWithheld }
    if ($SnapshotEvent['private'] -and $privacy['privateEvents'] -ne 'applyPolicy') { return $script:SyncoraWithheld }
    return $script:SyncoraNoSubject
}

function Get-SyncoraIncompleteReason {
    <#
    .SYNOPSIS
    Why a snapshot is incomplete, one sentence per reason, from the reader's
    counts. Calendars are named by index and, on the console, their configured
    name.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)] $Read, [Parameter(Mandatory = $true)] $Config)

    $names = @($Config['outlook']['calendars'])
    $reasons = New-Object System.Collections.Generic.List[string]
    foreach ($c in @(Get-SyncoraValue -Map $Read -Name 'CalendarResults' -Default @())) {
        $label = ('#{0} "{1}"' -f $c.Index, (Get-SyncoraCellText -Text ([string]$names[$c.Index]) -Width 40 -NoPad))
        switch ($c.Status) {
            'not_found' { $reasons.Add(('calendar {0} was not found in Outlook' -f $label)) }
            'read_failed' { $reasons.Add(('calendar {0} could not be read' -f $label)) }
        }
    }
    $by = Get-SyncoraValue -Map $Read -Name 'TruncatedBy' -Default $null
    if ($by -eq 'maxEvents') {
        $reasons.Add(('limits.maxEvents ({0}) was reached; later events were left out' -f $Config['limits']['maxEvents']))
    }
    elseif ($by -eq 'items') {
        $reasons.Add(('Outlook returned more than {0} items; the rest were not read' -f $script:SyncoraMaxOutlookItems))
    }
    elseif ((Get-SyncoraValue -Map $Read -Name 'Truncated' -Default $false)) {
        $reasons.Add('a limit was reached; later events were left out')
    }
    $invalid = [int](Get-SyncoraValue -Map $Read -Name 'Invalid' -Default 0)
    if ($invalid -gt 0) {
        $reasons.Add(('{0} event(s) could not be converted and were left out' -f $invalid))
    }
    if ($reasons.Count -eq 0) { $reasons.Add('the reader reported it incomplete') }
    return , $reasons.ToArray()
}

function Get-SyncoraValue {
    # A dictionary's scalar value (the reader's result, the context), or
    # -Default when it has none: strict mode refuses a missing key read as a
    # property. A collection comes back unrolled: read those directly.
    [CmdletBinding()]
    param([AllowNull()] $Map, [Parameter(Mandatory = $true)][string]$Name, [AllowNull()] $Default = $null)

    if ($null -ne $Map -and $Map -is [System.Collections.IDictionary] -and $Map.Contains($Name) -and $null -ne $Map[$Name]) { return $Map[$Name] }
    return $Default
}

function Format-SyncoraTestReport {
    <#
    .SYNOPSIS
    The -Format Table output: one row per event as it will be sent, then a
    summary (window, counts per calendar and availability, filtered out,
    duplicates, invalid, the complete flag and why, warnings). Returns the
    lines; none is longer than -Width (119 by default, for a 120-column
    console).

    .PARAMETER Read
    The reader's result (Read-SyncoraOutlook): counts and per-calendar status.

    .PARAMETER TimeZone
    The zone times are shown in (the machine's by default; tests inject one).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)] $Snapshot,
        [Parameter(Mandatory = $true)] $Read,
        [Parameter(Mandatory = $true)] $Config,
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Local,
        [string[]]$Warnings = @(),
        [ValidateRange(80, 400)][int]$Width = $script:SyncoraTestWidth
    )

    $lines = New-Object System.Collections.Generic.List[string]
    $events = @($Snapshot['events'])

    # Fixed columns; title and location share what is left.
    $wDate = 16
    $wAvail = 17
    $wPriv = 7
    $wRec = 9
    $gap = '  '
    $rest = $Width - (2 * $wDate + $wAvail + $wPriv + $wRec) - (6 * $gap.Length)
    $wLoc = [int][Math]::Floor($rest * 0.4)
    $wTitle = $rest - $wLoc

    $header = @(
        (Get-SyncoraCellText -Text 'Start' -Width $wDate),
        (Get-SyncoraCellText -Text 'End' -Width $wDate),
        (Get-SyncoraCellText -Text 'Title' -Width $wTitle),
        (Get-SyncoraCellText -Text 'Location' -Width $wLoc),
        (Get-SyncoraCellText -Text 'Availability' -Width $wAvail),
        (Get-SyncoraCellText -Text 'Private' -Width $wPriv),
        (Get-SyncoraCellText -Text 'Recurring' -Width $wRec -NoPad)
    ) -join $gap
    $rule = @(
        ('-' * $wDate), ('-' * $wDate), ('-' * $wTitle), ('-' * $wLoc), ('-' * $wAvail), ('-' * $wPriv), ('-' * $wRec)
    ) -join $gap
    $lines.Add($header)
    $lines.Add($rule)

    $withheldShown = $false
    $noneShown = $false
    foreach ($e in $events) {
        $allDay = [bool]$e['allDay']
        $title = Get-SyncoraTestTitle -SnapshotEvent $e -Config $Config
        if ($title -ceq $script:SyncoraWithheld) { $withheldShown = $true }
        if ($title -ceq $script:SyncoraNoSubject) { $noneShown = $true }
        $location = '-'
        if ($e.Contains('location') -and $e['location']) { $location = [string]$e['location'] }
        $private = 'no'
        if ($e['private']) { $private = 'yes' }
        $recurring = 'no'
        if ($e['recurring']) { $recurring = 'yes' }
        $row = @(
            (Get-SyncoraCellText -Text (ConvertTo-SyncoraLocalText -Value $e['start'] -AllDay $allDay -TimeZone $TimeZone) -Width $wDate),
            (Get-SyncoraCellText -Text (ConvertTo-SyncoraLocalText -Value $e['end'] -AllDay $allDay -TimeZone $TimeZone) -Width $wDate),
            (Get-SyncoraCellText -Text $title -Width $wTitle),
            (Get-SyncoraCellText -Text $location -Width $wLoc),
            (Get-SyncoraCellText -Text ([string]$e['availability']) -Width $wAvail),
            (Get-SyncoraCellText -Text $private -Width $wPriv),
            (Get-SyncoraCellText -Text $recurring -Width $wRec -NoPad)
        ) -join $gap
        $lines.Add($row.TrimEnd())
    }
    if ($events.Count -eq 0) { $lines.Add('(no events in the window)') }

    $lines.Add('')
    $lines.Add('Title and location are shown as they will be sent.')
    $lines.Add('Times are local (' + (Get-SyncoraCellText -Text $TimeZone.Id -Width 60 -NoPad) + '). All-day events show their dates; the end date is exclusive.')
    if ($withheldShown) { $lines.Add('(withheld): the subject stays on this machine; the server shows the source''s generic title (Busy by default).') }
    if ($noneShown) { $lines.Add('(none): the event has no subject to send; the server shows the source''s generic title.') }
    $lines.Add('-: no location is sent. The server applies its own field policy again before storing.')

    # Summary.
    $label = 14
    $lines.Add('')
    $lines.Add('Summary')
    $ws = [string]$Snapshot['window']['start']
    $we = [string]$Snapshot['window']['end']
    $lines.Add(('Window'.PadRight($label)) + (ConvertTo-SyncoraLocalText -Value $ws -TimeZone $TimeZone) + ' to ' + (ConvertTo-SyncoraLocalText -Value $we -TimeZone $TimeZone) + ' local (window.pastDays ' + $Config['window']['pastDays'] + ', window.futureDays ' + $Config['window']['futureDays'] + ')')
    $lines.Add(''.PadRight($label) + $ws + ' to ' + $we + ' UTC, as sent')

    $filtered = [int](Get-SyncoraValue -Map $Read -Name 'Filtered' -Default 0)
    $duplicates = [int](Get-SyncoraValue -Map $Read -Name 'Duplicates' -Default 0)
    $invalid = [int](Get-SyncoraValue -Map $Read -Name 'Invalid' -Default 0)
    $countText = ('{0} to send, {1} filtered out' -f $events.Count, $filtered)
    if ($duplicates -gt 0) { $countText += (', {0} duplicate(s) sent once' -f $duplicates) }
    if ($invalid -gt 0) { $countText += (', {0} invalid (left out)' -f $invalid) }
    $lines.Add(('Events'.PadRight($label)) + $countText)

    $names = @($Config['outlook']['calendars'])
    $first = $true
    foreach ($c in @(Get-SyncoraValue -Map $Read -Name 'CalendarResults' -Default @())) {
        $state = ''
        switch ($c.Status) {
            'read' { $state = ('{0} event(s)' -f $c.Events) }
            'not_found' { $state = 'not found' }
            'read_failed' { $state = ('could not be read ({0} event(s) kept)' -f $c.Events) }
            'stopped' { $state = ('{0} event(s), stopped at a limit' -f $c.Events) }
            default { $state = 'not read (a limit was reached first)' }
        }
        $head = ''.PadRight($label)
        if ($first) { $head = 'Calendars'.PadRight($label) }
        $first = $false
        $name = Get-SyncoraCellText -Text ([string]$names[$c.Index]) -Width 50 -NoPad
        $lines.Add($head + ('#{0} "{1}": {2}' -f $c.Index, $name, $state))
    }

    $perAvailability = New-Object System.Collections.Generic.List[string]
    foreach ($a in $script:SyncoraAvailabilities) {
        $n = @($events | Where-Object { $_['availability'] -ceq $a }).Count
        if ($n -gt 0) { $perAvailability.Add(('{0} {1}' -f $a, $n)) }
    }
    $availText = 'none'
    if ($perAvailability.Count -gt 0) { $availText = $perAvailability -join ', ' }
    $lines.Add(('Availability'.PadRight($label)) + $availText)

    if ($Snapshot['complete']) {
        $lines.Add(('Complete'.PadRight($label)) + 'yes')
    }
    else {
        $lines.Add(('Complete'.PadRight($label)) + 'no: a real run sends it as incomplete (exit 8) and the server deletes nothing')
        foreach ($r in (Get-SyncoraIncompleteReason -Read $Read -Config $Config)) {
            $lines.Add(''.PadRight($label) + '- ' + $r)
        }
    }

    $first = $true
    foreach ($w in @($Warnings)) {
        $head = ''.PadRight($label)
        if ($first) { $head = 'Warnings'.PadRight($label) }
        $first = $false
        $lines.Add($head + '- ' + $w)
    }

    # Every line fits the console (long names were cut above; this is the backstop).
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $lines) { $out.Add((Get-SyncoraCellText -Text $l -Width $Width -NoPad)) }
    return , $out.ToArray()
}

function Get-SyncoraTestWarning {
    <#
    .SYNOPSIS
    The warnings test mode prints under the summary.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)] $Config)

    $warnings = New-Object System.Collections.Generic.List[string]
    if ($Config['window']['fromServer']) {
        $warnings.Add('window.fromServer is ignored in test mode; the window comes from window.pastDays and window.futureDays.')
        $warnings.Add('A real run uses the window the server asks for, when it gives one.')
    }
    return , $warnings.ToArray()
}

function Write-SyncoraTextFile {
    <#
    .SYNOPSIS
    Writes text as UTF-8 without a byte order mark (5.1's Set-Content -Encoding
    UTF8 writes one, which JSON readers refuse).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}

function Write-SyncoraTestOutput {
    <#
    .SYNOPSIS
    Test mode's output, after the snapshot is built: -Format Table (the report)
    or Json (the exact body, indented) to the run's output lines
    ($Context.Output), and with -OutFile the JSON to that file. Logs mode
    "test" and counts only.

    .DESCRIPTION
    The lines are collected on $Context.Output, a List[string]; the entry point
    writes them to standard output when the run ends (writing them from here
    would mix them into the functions' return values). With -Format Json
    nothing but the JSON goes there: the note naming -OutFile goes to standard
    error. Context keys used: Snapshot, Read, Config, Format, OutFile (a full
    path, Resolve-SyncoraOutFile), Output, Cmdlet, Quiet, TimeZone (optional).
    The file is written only when $Context.Cmdlet.ShouldProcess agrees (-WhatIf).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'ShouldProcess is the entry point''s ($Context.Cmdlet), which carries -WhatIf.')]
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Context)

    $snapshot = $Context['Snapshot']
    $config = $Context['Config']
    $format = [string](Get-SyncoraValue -Map $Context -Name 'Format' -Default 'Table')
    $zone = Get-SyncoraValue -Map $Context -Name 'TimeZone' -Default ([TimeZoneInfo]::Local)
    $read = Get-SyncoraValue -Map $Context -Name 'Read' -Default @{}
    $outFile = [string](Get-SyncoraValue -Map $Context -Name 'OutFile' -Default '')
    $cmdlet = Get-SyncoraValue -Map $Context -Name 'Cmdlet'
    $quiet = [bool](Get-SyncoraValue -Map $Context -Name 'Quiet' -Default $false)
    # Not through Get-SyncoraValue: returning a list unrolls it.
    $output = $null
    if ($Context.Contains('Output')) { $output = $Context['Output'] }
    if ($null -eq $output) {
        $output = New-Object System.Collections.Generic.List[string]
        $Context['Output'] = $output
    }

    $json = ConvertTo-SyncoraSnapshotJson -Snapshot $snapshot -Pretty
    if ($format -eq 'Json') {
        foreach ($l in $json.Split("`n")) { $output.Add($l) }
    }
    else {
        foreach ($l in (Format-SyncoraTestReport -Snapshot $snapshot -Read $read -Config $config -TimeZone $zone -Warnings (Get-SyncoraTestWarning -Config $config))) { $output.Add($l) }
    }

    $written = 0
    if ($outFile) {
        $path = $outFile
        $go = $true
        if ($null -ne $cmdlet) { $go = $cmdlet.ShouldProcess($path, 'Write the snapshot JSON') }
        if ($go) {
            try {
                Write-SyncoraTextFile -Path $path -Text ($json + "`n")
            }
            catch {
                $detail = Get-SyncoraErrorInfo -ErrorRecord $_
                Write-SyncoraLog -Event 'test.outfile' -Level 'error' -Data @{ code = 'OUTFILE_WRITE_FAILED'; errorType = $detail.ErrorType; hresult = $detail.HResult }
                throw (New-SyncoraError -Code 'OUTFILE_WRITE_FAILED' -Exit $SyncoraExit.Unexpected -Message ('-OutFile: could not write {0} ({1}).' -f $path, $detail.ErrorType))
            }
            $written = 1
            $note = 'Snapshot JSON written to ' + $path
            if ($format -eq 'Json') {
                if (-not $quiet) { try { [Console]::Error.WriteLine('Syncora: ' + $note) } catch { $null = $_ } }
            }
            else {
                $output.Add('')
                $output.Add($note)
            }
        }
    }

    Write-SyncoraLog -Event 'test.output' -Level 'info' -Data @{ mode = 'test'; format = $format.ToLowerInvariant(); events = @($snapshot['events']).Count; files = $written }
}
