# The Outlook reader (issue #22): Classic Outlook Desktop through COM.
#
# What it reads, per appointment, and nothing else: Class, Start, End,
# StartUTC, EndUTC, AllDayEvent, StartTimeZone.ID, BusyStatus, Sensitivity,
# IsRecurring, GlobalAppointmentID (EntryID when that is empty), Categories,
# and Subject / Location only when the policy or a filter needs them. It never
# touches Recipients, Organizer, Body, Attachments, the attendee lists or any
# other property: that keeps content out of the connector and keeps Outlook's
# Object Model Guard (the "a program is trying to access ..." prompt) quiet.
#
# The privacy policy (lib/Privacy.ps1) is applied here, before an event leaves
# this file: Read-SyncoraOutlook returns snapshot events only. Raw Outlook ids
# are hashed (Get-SyncoraEventId) and never returned or logged.
#
# Every environment probe is a small function (Test-SyncoraNewOutlookDefault,
# Test-SyncoraOutlookClassRegistered, Test-SyncoraNewOutlookInstalled,
# New-SyncoraOutlookApplication) so the tests replace them with a fake object
# model. COM objects are released deterministically (Remove-SyncoraComObject).

$script:SyncoraOlFolderCalendar = 9
$script:SyncoraOlAppointmentClass = 26
$script:SyncoraOlAppointmentItemType = 1
# REGDB_E_CLASSNOTREG: the Outlook.Application class is not registered.
$script:SyncoraHResultClassNotRegistered = -2147221164
# A guard on the number of items visited in one run, whatever is kept.
$script:SyncoraMaxOutlookItems = 100000

function Test-SyncoraWindows {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if ($PSVersionTable.PSEdition -eq 'Desktop') { return $true }
    return ((Test-Path -Path 'variable:IsWindows') -and [bool](Get-Variable -Name IsWindows -ValueOnly))
}

function Test-SyncoraNewOutlookDefault {
    <#
    .SYNOPSIS
    True when New Outlook is switched on for this user (HKCU
    Software\Microsoft\Office\16.0\Outlook\Preferences, UseNewOutlook = 1).
    New Outlook has no COM interface.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-SyncoraWindows)) { return $false }
    try {
        $value = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Office\16.0\Outlook\Preferences', 'UseNewOutlook', $null)
        if ($null -eq $value) { return $false }
        return ([int]$value -eq 1)
    }
    catch {
        return $false
    }
}

function Test-SyncoraOutlookClassRegistered {
    <#
    .SYNOPSIS
    True when HKEY_CLASSES_ROOT\Outlook.Application exists (Classic Outlook installed).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-SyncoraWindows)) { return $false }
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::ClassesRoot.OpenSubKey('Outlook.Application')
        return ($null -ne $key)
    }
    catch {
        return $false
    }
    finally {
        if ($null -ne $key) { $key.Close() }
    }
}

function Test-SyncoraNewOutlookInstalled {
    <#
    .SYNOPSIS
    True when New Outlook (olk.exe) is installed for this user.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-SyncoraWindows)) { return $false }
    try {
        if ($env:LOCALAPPDATA -and [IO.File]::Exists([IO.Path]::Combine($env:LOCALAPPDATA, 'Microsoft', 'WindowsApps', 'olk.exe'))) { return $true }
        return ($null -ne (Get-Command -Name 'olk.exe' -CommandType Application -ErrorAction SilentlyContinue))
    }
    catch {
        return $false
    }
}

function New-SyncoraOutlookApplication {
    <#
    .SYNOPSIS
    Outlook.Application through COM. Returns $null when the class is not
    registered (or this is not Windows); throws when COM fails otherwise.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Opens a COM connection; changes nothing.')]
    [CmdletBinding()]
    param()

    if (-not (Test-SyncoraWindows)) { return $null }
    if (-not (Test-SyncoraOutlookClassRegistered)) { return $null }
    return (New-Object -ComObject 'Outlook.Application')
}

function Remove-SyncoraComObject {
    <#
    .SYNOPSIS
    Releases a COM object (Marshal.ReleaseComObject). Anything that is not a
    COM object (the tests' fakes, $null) is left alone. Never throws.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Releases a reference held by this process.')]
    [CmdletBinding()]
    param([AllowNull()] $InputObject)

    if ($null -eq $InputObject) { return }
    try {
        $o = $InputObject
        if ($o -is [System.Management.Automation.PSObject]) { $o = $o.PSObject.BaseObject }
        if ([Runtime.InteropServices.Marshal]::IsComObject($o)) {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o)
        }
    }
    catch {
        $null = $_
    }
}

function Get-SyncoraExceptionDetail {
    # The HResult and type of the most specific exception (a COMException when
    # there is one). Never its message.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()] $ErrorRecord)

    $exception = $ErrorRecord
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $exception = $ErrorRecord.Exception }
    $chosen = $null
    $probe = $exception
    $depth = 0
    while ($null -ne $probe -and $depth -lt 10) {
        if ($probe -is [System.Runtime.InteropServices.COMException]) { $chosen = $probe; break }
        if ($null -eq $probe.InnerException) { break }
        $probe = $probe.InnerException
        $depth++
    }
    if ($null -eq $chosen) { $chosen = $probe }
    if ($null -eq $chosen) { return @{ HResult = 0; ErrorType = 'System.Exception' } }
    return @{ HResult = [int]$chosen.HResult; ErrorType = $chosen.GetType().FullName }
}

function New-SyncoraOutlookError {
    <#
    .SYNOPSIS
    Logs outlook.unavailable (code, and hresult and errorType when given) and
    returns the typed error (exit 4) to throw.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an error object.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('OUTLOOK_NOT_INSTALLED', 'NEW_OUTLOOK', 'NO_PROFILE', 'COM_ERROR')][string]$Code,
        [AllowNull()] $ErrorRecord = $null
    )

    $data = @{ code = $Code }
    $hresultText = ''
    if ($null -ne $ErrorRecord) {
        $detail = Get-SyncoraExceptionDetail -ErrorRecord $ErrorRecord
        $data['hresult'] = $detail.HResult
        $data['errorType'] = $detail.ErrorType
        $hresultText = (' (HResult 0x{0:X8})' -f $detail.HResult)
    }
    Write-SyncoraLog -Event 'outlook.unavailable' -Level 'error' -Data $data

    $message = switch ($Code) {
        'OUTLOOK_NOT_INSTALLED' { 'Classic Outlook is not installed for this Windows user. The connector reads calendars from classic Outlook for Windows (Outlook.Application).' }
        'NEW_OUTLOOK' { 'New Outlook is the Outlook in use on this machine, and it has no COM interface. Switch classic Outlook back on (turn the "New Outlook" toggle off), then run again.' }
        'NO_PROFILE' { 'Outlook has no usable profile' + $hresultText + '. Open classic Outlook once and finish setting up the account, then run again.' }
        default { 'Outlook could not be reached through COM' + $hresultText + '. If Outlook runs as administrator, run the connector at the same level (or close Outlook), then run again.' }
    }
    return (New-SyncoraError -Code $Code -Exit $SyncoraExit.OutlookUnavailable -Message $message)
}

function Connect-SyncoraOutlook {
    <#
    .SYNOPSIS
    Opens Outlook and its MAPI namespace. Returns @{ Application; Namespace }.
    Throws a typed error, exit 4, code OUTLOOK_NOT_INSTALLED, NEW_OUTLOOK,
    NO_PROFILE or COM_ERROR.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    if (Test-SyncoraNewOutlookDefault) { throw (New-SyncoraOutlookError -Code 'NEW_OUTLOOK') }

    $app = $null
    try {
        $app = New-SyncoraOutlookApplication
    }
    catch {
        $detail = Get-SyncoraExceptionDetail -ErrorRecord $_
        if ($detail.HResult -ne $script:SyncoraHResultClassNotRegistered) {
            throw (New-SyncoraOutlookError -Code 'COM_ERROR' -ErrorRecord $_)
        }
        $app = $null
    }
    if ($null -eq $app) {
        if (Test-SyncoraNewOutlookInstalled) { throw (New-SyncoraOutlookError -Code 'NEW_OUTLOOK') }
        throw (New-SyncoraOutlookError -Code 'OUTLOOK_NOT_INSTALLED')
    }

    $namespace = $null
    $store = $null
    $failure = $null
    try {
        $namespace = $app.GetNamespace('MAPI')
        # The default profile, no dialog, the running session when there is one.
        $null = $namespace.Logon('', '', $false, $false)
        $store = $namespace.DefaultStore
        if ($null -eq $store) { $failure = 'none' }
    }
    catch {
        $failure = $_
    }
    finally {
        Remove-SyncoraComObject -InputObject $store
    }
    if ($null -ne $failure) {
        Remove-SyncoraComObject -InputObject $namespace
        Remove-SyncoraComObject -InputObject $app
        if ($failure -is [string]) { throw (New-SyncoraOutlookError -Code 'NO_PROFILE') }
        throw (New-SyncoraOutlookError -Code 'NO_PROFILE' -ErrorRecord $failure)
    }
    return @{ Application = $app; Namespace = $namespace }
}

function Disconnect-SyncoraOutlook {
    <#
    .SYNOPSIS
    Releases the namespace and the application. Outlook is never quit: it may
    be the person's open Outlook; one started for this run closes by itself
    once no reference is left.
    #>
    [CmdletBinding()]
    param([AllowNull()] $Session)

    if ($null -eq $Session) { return }
    Remove-SyncoraComObject -InputObject $Session.Namespace
    Remove-SyncoraComObject -InputObject $Session.Application
    $Session.Namespace = $null
    $Session.Application = $null
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
}

function Find-SyncoraChildFolder {
    # The folder of -Folders whose Name equals -Name (ignoring case), or $null.
    # Every other folder visited is released.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Folders, [Parameter(Mandatory = $true)][string]$Name)

    $count = [int]$Folders.Count
    for ($i = 1; $i -le $count; $i++) {
        $candidate = $Folders.Item($i)
        $match = $false
        try { $match = [string]::Equals([string]$candidate.Name, $Name, [StringComparison]::OrdinalIgnoreCase) } catch { $match = $false }
        if ($match) { return $candidate }
        Remove-SyncoraComObject -InputObject $candidate
    }
    return $null
}

function Resolve-SyncoraCalendarFolder {
    <#
    .SYNOPSIS
    The calendar folder of one outlook.calendars entry, or $null.

    .DESCRIPTION
    "default": the default calendar (GetDefaultFolder(9)). An entry starting
    with \\ is a folder path (\\Mailbox - Person A\Calendar\Team), walked from
    Namespace.Folders. Anything else is a store's display name and means that
    store's default calendar. A folder that does not hold appointments is not
    a calendar ($null).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Namespace, [Parameter(Mandatory = $true)][string]$Name)

    $folder = $null
    if ($Name -eq 'default') {
        $folder = $Namespace.GetDefaultFolder($script:SyncoraOlFolderCalendar)
    }
    elseif ($Name.StartsWith('\\')) {
        $segments = @($Name.Substring(2).Split([char]'\') | Where-Object { $_ -ne '' })
        if ($segments.Count -eq 0) { return $null }
        $folders = $Namespace.Folders
        try { $folder = Find-SyncoraChildFolder -Folders $folders -Name $segments[0] }
        finally { Remove-SyncoraComObject -InputObject $folders }
        for ($i = 1; $i -lt $segments.Count -and $null -ne $folder; $i++) {
            $children = $folder.Folders
            $next = $null
            try { $next = Find-SyncoraChildFolder -Folders $children -Name $segments[$i] }
            finally {
                Remove-SyncoraComObject -InputObject $children
                Remove-SyncoraComObject -InputObject $folder
            }
            $folder = $next
        }
    }
    else {
        $stores = $Namespace.Stores
        try {
            $count = [int]$stores.Count
            for ($i = 1; $i -le $count -and $null -eq $folder; $i++) {
                $store = $stores.Item($i)
                try {
                    if ([string]::Equals([string]$store.DisplayName, $Name, [StringComparison]::OrdinalIgnoreCase)) {
                        $folder = $store.GetDefaultFolder($script:SyncoraOlFolderCalendar)
                    }
                }
                finally { Remove-SyncoraComObject -InputObject $store }
            }
        }
        finally { Remove-SyncoraComObject -InputObject $stores }
    }

    if ($null -eq $folder) { return $null }
    if ([int]$folder.DefaultItemType -ne $script:SyncoraOlAppointmentItemType) {
        Remove-SyncoraComObject -InputObject $folder
        return $null
    }
    return $folder
}

function Get-SyncoraRestrictFilter {
    <#
    .SYNOPSIS
    The Items.Restrict filter for a window: [Start] < 'end' AND [End] > 'start'.

    .DESCRIPTION
    Outlook reads the dates in local time, in the user's short date and short
    time format (ToString('g') of the current culture). The filter is one day
    wider on each side: a date that Outlook rounds or reads differently can
    only add items, and the exact window is enforced in code on StartUTC and
    EndUTC (a mis-read filter can never widen what is sent).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][DateTime]$WindowStartUtc,
        [Parameter(Mandatory = $true)][DateTime]$WindowEndUtc,
        [Globalization.CultureInfo]$Culture = [Globalization.CultureInfo]::CurrentCulture,
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Local
    )

    $startUtc = [DateTime]::SpecifyKind($WindowStartUtc, [DateTimeKind]::Utc).AddDays(-1)
    $endUtc = [DateTime]::SpecifyKind($WindowEndUtc, [DateTimeKind]::Utc).AddDays(1)
    $start = [TimeZoneInfo]::ConvertTimeFromUtc($startUtc, $TimeZone).ToString('g', $Culture)
    $end = [TimeZoneInfo]::ConvertTimeFromUtc($endUtc, $TimeZone).ToString('g', $Culture)
    return ("[Start] < '{0}' AND [End] > '{1}'" -f $end, $start)
}

function Get-SyncoraEventId {
    <#
    .SYNOPSIS
    The snapshot id of one occurrence: lowercase hex SHA-256 of
    "<GlobalAppointmentID>|<start UTC as yyyy-MM-ddTHH:mm:ssZ>" (EntryID when
    GlobalAppointmentID is empty). $null when both are empty.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$GlobalId,
        [AllowNull()][AllowEmptyString()][string]$EntryId,
        [Parameter(Mandatory = $true)][string]$StartUtc
    )

    $raw = $GlobalId
    if (-not $raw) { $raw = $EntryId }
    if (-not $raw) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($raw + '|' + $StartUtc))
    }
    finally {
        $sha.Dispose()
    }
    $builder = New-Object System.Text.StringBuilder 64
    foreach ($b in $bytes) { [void]$builder.Append($b.ToString('x2', [Globalization.CultureInfo]::InvariantCulture)) }
    return $builder.ToString()
}

function ConvertTo-SyncoraAvailability {
    <#
    .SYNOPSIS
    Outlook's BusyStatus as a contract availability: 0 free, 1 tentative,
    2 busy, 3 out_of_office, 4 working_elsewhere, anything else unknown.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $BusyStatus)

    if ($null -eq $BusyStatus) { return 'unknown' }
    $value = -1
    try { $value = [int]$BusyStatus } catch { return 'unknown' }
    switch ($value) {
        0 { return 'free' }
        1 { return 'tentative' }
        2 { return 'busy' }
        3 { return 'out_of_office' }
        4 { return 'working_elsewhere' }
    }
    return 'unknown'
}

function New-SyncoraReadState {
    <#
    .SYNOPSIS
    The state of one read: the policy (compiled once), the window, the
    counters and the events kept so far.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Config,
        [Parameter(Mandatory = $true)][DateTime]$WindowStartUtc,
        [Parameter(Mandatory = $true)][DateTime]$WindowEndUtc
    )

    $privacy = $Config['privacy']
    $subjectFilters = New-SyncoraSubjectFilter -Patterns @($Config['filters']['excludeSubjectPatterns'])
    return @{
        WindowStart       = $WindowStartUtc
        WindowEnd         = $WindowEndUtc
        Privacy           = $privacy
        IncludeAllDay     = [bool]$Config['outlook']['includeAllDay']
        IncludeAvailable  = @($Config['outlook']['includeAvailability'])
        ExcludeCategories = @($Config['filters']['excludeCategories'])
        SubjectFilters    = $subjectFilters
        NeedSubject       = ($privacy['subject'] -eq 'send' -or $subjectFilters.Count -gt 0)
        NeedLocation      = ($privacy['location'] -eq 'send')
        MaxEvents         = [int]$Config['limits']['maxEvents']
        Events            = New-Object System.Collections.ArrayList
        Ids               = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([StringComparer]::Ordinal)
        Filtered          = 0
        Duplicates        = 0
        Invalid           = 0
        Visited           = 0
        Truncated         = $false
        TruncatedBy       = $null
    }
}

function ConvertFrom-SyncoraAppointment {
    <#
    .SYNOPSIS
    One Outlook appointment through the filters and the policy. Returns
    @{ Result = 'event' | 'filtered' | 'outside' | 'skipped' | 'invalid'; Event }.
    The event is a snapshot event (New-SyncoraSnapshotEvent).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Item, [Parameter(Mandatory = $true)] $State)

    if ([int]$Item.Class -ne $script:SyncoraOlAppointmentClass) { return @{ Result = 'skipped'; Event = $null } }

    $startUtc = [DateTime]$Item.StartUTC
    $endUtc = [DateTime]$Item.EndUTC
    # The exact window, whatever Restrict returned.
    if (-not ($startUtc -lt $State.WindowEnd -and $endUtc -gt $State.WindowStart)) { return @{ Result = 'outside'; Event = $null } }

    $allDay = [bool]$Item.AllDayEvent
    if ($allDay -and -not $State.IncludeAllDay) { return @{ Result = 'filtered'; Event = $null } }

    $availability = ConvertTo-SyncoraAvailability -BusyStatus $Item.BusyStatus
    if (-not (Test-SyncoraAvailabilityIncluded -Availability $availability -Include $State.IncludeAvailable)) { return @{ Result = 'filtered'; Event = $null } }

    $subject = $null
    if ($State.NeedSubject) { $subject = [string]$Item.Subject }
    $categories = $null
    if ($State.ExcludeCategories.Count -gt 0) { $categories = [string]$Item.Categories }
    if (Test-SyncoraEventExcluded -Subject $subject -Categories $categories -ExcludeCategories $State.ExcludeCategories -SubjectFilters $State.SubjectFilters) {
        return @{ Result = 'filtered'; Event = $null }
    }

    $sensitivity = 0
    try { $sensitivity = [int]$Item.Sensitivity } catch { $sensitivity = 0 }
    $isPrivate = ($sensitivity -eq 2 -or $sensitivity -eq 3)
    $recurring = [bool]$Item.IsRecurring

    $location = $null
    if ($State.NeedLocation) { $location = [string]$Item.Location }
    $fields = Get-SyncoraPolicyContent -Privacy $State.Privacy -Subject $subject -Location $location -Private $isPrivate

    $zone = $null
    $tz = $null
    try {
        $tz = $Item.StartTimeZone
        if ($null -ne $tz) { $zone = Get-SyncoraIanaTimeZone -WindowsId ([string]$tz.ID) }
    }
    catch {
        $zone = $null
    }
    finally {
        Remove-SyncoraComObject -InputObject $tz
    }

    $startText = Format-SyncoraUtcInstant -Value ([DateTime]::SpecifyKind($startUtc, [DateTimeKind]::Utc))
    $globalId = [string]$Item.GlobalAppointmentID
    $entryId = $null
    if (-not $globalId) { $entryId = [string]$Item.EntryID }
    $id = Get-SyncoraEventId -GlobalId $globalId -EntryId $entryId -StartUtc $startText
    $globalId = $null
    $entryId = $null
    if (-not $id) { return @{ Result = 'invalid'; Event = $null } }

    if ($allDay) {
        $start = Format-SyncoraDate -Value ([DateTime]$Item.Start)
        $end = Format-SyncoraDate -Value ([DateTime]$Item.End)
    }
    else {
        $start = $startText
        $end = Format-SyncoraUtcInstant -Value ([DateTime]::SpecifyKind($endUtc, [DateTimeKind]::Utc))
    }

    $snapshotEvent = New-SyncoraSnapshotEvent -Id $id -Start $start -End $end -AllDay $allDay -TimeZone $zone -Subject $fields.Subject -Location $fields.Location -Availability $availability -Private $isPrivate -Recurring $recurring
    $issues = New-Object System.Collections.Generic.List[string]
    Test-SyncoraSnapshotEvent -SnapshotEvent $snapshotEvent -Issues $issues
    if ($issues.Count -gt 0) { return @{ Result = 'invalid'; Event = $null } }
    return @{ Result = 'event'; Event = $snapshotEvent }
}

function Read-SyncoraCalendarFolder {
    <#
    .SYNOPSIS
    Reads one calendar folder over the window into -State. Returns $true when
    the folder was read to its end, $false when the event limit stopped it.

    .DESCRIPTION
    Items.Sort('[Start]'), IncludeRecurrences = $true (occurrences, never the
    series master), Restrict on the window, then GetFirst/GetNext (foreach over
    a recurrence-expanded collection is unreliable). Every item is released.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)] $Folder, [Parameter(Mandatory = $true)] $State)

    $items = $null
    $restricted = $null
    $item = $null
    try {
        $items = $Folder.Items
        $items.Sort('[Start]')
        $items.IncludeRecurrences = $true
        $restricted = $items.Restrict((Get-SyncoraRestrictFilter -WindowStartUtc $State.WindowStart -WindowEndUtc $State.WindowEnd))
        $item = $restricted.GetFirst()
        while ($null -ne $item) {
            $State.Visited++
            if ($State.Visited -gt $script:SyncoraMaxOutlookItems) {
                $State.Truncated = $true
                $State.TruncatedBy = 'items'
                return $false
            }
            $converted = ConvertFrom-SyncoraAppointment -Item $item -State $State
            switch ($converted.Result) {
                'filtered' { $State.Filtered++ }
                'invalid' { $State.Invalid++ }
                'event' {
                    if (-not $State.Ids.Add($converted.Event['id'])) {
                        # The same occurrence in two selected calendars.
                        $State.Duplicates++
                    }
                    elseif ($State.Events.Count -ge $State.MaxEvents) {
                        $State.Truncated = $true
                        $State.TruncatedBy = 'maxEvents'
                        return $false
                    }
                    else {
                        [void]$State.Events.Add($converted.Event)
                    }
                }
            }
            $next = $restricted.GetNext()
            Remove-SyncoraComObject -InputObject $item
            $item = $next
        }
        return $true
    }
    finally {
        Remove-SyncoraComObject -InputObject $item
        Remove-SyncoraComObject -InputObject $restricted
        Remove-SyncoraComObject -InputObject $items
    }
}

function Read-SyncoraOutlook {
    <#
    .SYNOPSIS
    Reads outlook.calendars over the window and applies the privacy policy.

    .DESCRIPTION
    Returns @{ Events; Filtered; Duplicates; Invalid; Calendars; CalendarsRead;
    Truncated; TruncatedBy; CalendarResults; Complete }. Events are snapshot
    events in calendar order, then start order. CalendarResults holds one
    @{ Index; Status; Events } per configured calendar, Status one of read,
    not_found, read_failed, stopped (the limit stopped it) and not_read (a
    limit was reached before it); TruncatedBy is maxEvents, items or $null.
    They are for the console (test mode) and the log's counts, never content. Complete is $true only when every configured calendar was
    found and read without error, no event had to be left out as invalid, and
    the events kept did not exceed limits.maxEvents.

    A calendar that cannot be found is logged as CALENDAR_NOT_FOUND with its
    index (never its name) and makes the snapshot incomplete; so does a
    calendar whose reading fails (CALENDAR_READ_FAILED, hresult and errorType).
    Throws a typed error (exit 4) when Outlook itself is unavailable.

    .PARAMETER Session
    An open session (Connect-SyncoraOutlook); when omitted the reader opens and
    releases its own.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Config,
        [Parameter(Mandatory = $true)][DateTime]$WindowStartUtc,
        [Parameter(Mandatory = $true)][DateTime]$WindowEndUtc,
        $Session = $null
    )

    $state = New-SyncoraReadState -Config $Config -WindowStartUtc $WindowStartUtc -WindowEndUtc $WindowEndUtc
    $calendars = @($Config['outlook']['calendars'])
    $complete = $true
    $calendarsRead = 0
    $results = New-Object System.Collections.ArrayList

    $own = $null -eq $Session
    if ($own) { $Session = Connect-SyncoraOutlook }
    try {
        for ($index = 0; $index -lt $calendars.Count; $index++) {
            $result = @{ Index = $index; Status = 'not_read'; Events = 0 }
            [void]$results.Add($result)
            if ($state.Truncated) { continue }
            $folder = $null
            $before = $state.Events.Count
            try {
                try {
                    $folder = Resolve-SyncoraCalendarFolder -Namespace $Session.Namespace -Name ([string]$calendars[$index])
                }
                catch {
                    $folder = $null
                }
                if ($null -eq $folder) {
                    $complete = $false
                    $result.Status = 'not_found'
                    Write-SyncoraLog -Event 'outlook.calendar' -Level 'warn' -Data @{ code = 'CALENDAR_NOT_FOUND'; calendarIndex = $index }
                    continue
                }
                try {
                    $finished = Read-SyncoraCalendarFolder -Folder $folder -State $state
                    if ($finished) {
                        $calendarsRead++
                        $result.Status = 'read'
                    }
                    else {
                        $complete = $false
                        $result.Status = 'stopped'
                    }
                }
                catch {
                    $complete = $false
                    $result.Status = 'read_failed'
                    $detail = Get-SyncoraExceptionDetail -ErrorRecord $_
                    Write-SyncoraLog -Event 'outlook.calendar' -Level 'warn' -Data @{ code = 'CALENDAR_READ_FAILED'; calendarIndex = $index; hresult = $detail.HResult; errorType = $detail.ErrorType }
                }
            }
            finally {
                $result.Events = $state.Events.Count - $before
                Remove-SyncoraComObject -InputObject $folder
            }
        }
    }
    finally {
        if ($own) { Disconnect-SyncoraOutlook -Session $Session }
    }

    if ($state.Truncated) {
        $complete = $false
        Write-SyncoraLog -Event 'outlook.limit' -Level 'warn' -Data @{ code = 'EVENT_LIMIT'; events = $state.Events.Count }
    }
    if ($state.Invalid -gt 0) { $complete = $false }

    return @{
        Events          = $state.Events.ToArray()
        Filtered        = $state.Filtered
        Duplicates      = $state.Duplicates
        Invalid         = $state.Invalid
        Calendars       = $calendars.Count
        CalendarsRead   = $calendarsRead
        Truncated       = $state.Truncated
        TruncatedBy     = $state.TruncatedBy
        CalendarResults = $results.ToArray()
        Complete        = $complete
    }
}
