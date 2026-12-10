# A fake Outlook object model for the Pester tests: PSCustomObjects with
# ScriptMethods (Items.Sort/Restrict/GetFirst/GetNext, Folders.Item,
# Namespace.GetDefaultFolder ...), so the reader runs on any machine.
#
# Every appointment refuses the properties the connector must never touch
# (Body, Recipients, Organizer, Attachments, the attendee lists ...): reading
# one records "forbidden:<name>" in the shared -Log and throws (PowerShell
# turns a getter's exception into $null on member access, so the log, not the
# exception, is what the tests check). Subject and Location reads are recorded
# as "read:<name>".
#
# Dot-source after TestHelpers.ps1:  . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')

$FakeForbiddenProperties = @(
    'Body', 'RTFBody', 'Recipients', 'Organizer', 'RequiredAttendees', 'OptionalAttendees', 'Resources',
    'Attachments', 'ReplyRecipients', 'ReplyRecipientNames', 'SendUsingAccount', 'GetOrganizer',
    'PropertyAccessor', 'UserProperties', 'ItemProperties', 'Links', 'MeetingWorkspaceURL',
    'NetMeetingOrganizerAlias', 'ConversationID', 'ConversationTopic', 'SenderEmailAddress', 'SenderName',
    'Companies', 'BillingInformation', 'Mileage'
)

function New-FakeLog {
    # A shared list: forbidden reads, content reads, calls.
    return , (New-Object System.Collections.ArrayList)
}

function Get-FakeTimeZone {
    # A TimeZoneInfo by Windows id or IANA name (Windows and Linux).
    param([string[]]$Ids)
    foreach ($id in $Ids) {
        try { return [TimeZoneInfo]::FindSystemTimeZoneById($id) } catch { $null = $_ }
    }
    throw ('No time zone among ' + ($Ids -join ', '))
}

function New-FakeAppointment {
    <#
    An AppointmentItem (or an occurrence). -Start and -End are the wall-clock
    times in -UserZone (what Outlook's Start/End return); StartUTC and EndUTC
    are computed from them, as Outlook does. -TimeZoneId is StartTimeZone.ID
    ($null: no StartTimeZone object).
    #>
    param(
        [Parameter(Mandatory = $true)][DateTime]$Start,
        [Parameter(Mandatory = $true)][DateTime]$End,
        [TimeZoneInfo]$UserZone = [TimeZoneInfo]::Utc,
        [AllowNull()][string]$TimeZoneId = 'UTC',
        [string]$GlobalId = 'GAID-0001',
        [string]$EntryId = 'ENTRY-0001',
        [switch]$AllDay,
        [int]$BusyStatus = 2,
        [int]$Sensitivity = 0,
        [switch]$Recurring,
        [int]$RecurrenceState = 0,
        [string]$Subject = 'A subject',
        [string]$Location = '',
        [string]$Categories = '',
        [int]$Class = 26,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()] $Log
    )

    $s = [DateTime]::SpecifyKind($Start, [DateTimeKind]::Unspecified)
    $e = [DateTime]::SpecifyKind($End, [DateTimeKind]::Unspecified)
    # COM returns dates of kind Unspecified.
    $su = [DateTime]::SpecifyKind([TimeZoneInfo]::ConvertTimeToUtc($s, $UserZone), [DateTimeKind]::Unspecified)
    $eu = [DateTime]::SpecifyKind([TimeZoneInfo]::ConvertTimeToUtc($e, $UserZone), [DateTimeKind]::Unspecified)
    $zone = $null
    if ($null -ne $TimeZoneId -and $TimeZoneId -ne '') { $zone = [pscustomobject]@{ ID = $TimeZoneId } }

    $item = [pscustomobject][ordered]@{
        Class               = $Class
        Start               = $s
        End                 = $e
        StartUTC            = $su
        EndUTC              = $eu
        AllDayEvent         = [bool]$AllDay
        StartTimeZone       = $zone
        BusyStatus          = $BusyStatus
        Sensitivity         = $Sensitivity
        IsRecurring         = [bool]$Recurring
        RecurrenceState     = $RecurrenceState
        GlobalAppointmentID = $GlobalId
        EntryID             = $EntryId
        Categories          = $Categories
        _subject            = $Subject
        _location           = $Location
        _log                = $Log
    }
    $item | Add-Member -MemberType ScriptProperty -Name Subject -Value { [void]$this._log.Add('read:Subject'); $this._subject }
    $item | Add-Member -MemberType ScriptProperty -Name Location -Value { [void]$this._log.Add('read:Location'); $this._location }
    foreach ($name in $FakeForbiddenProperties) {
        $getter = [scriptblock]::Create(("[void]`$this._log.Add('forbidden:{0}'); throw 'FORBIDDEN PROPERTY {0}'" -f $name))
        $item | Add-Member -MemberType ScriptProperty -Name $name -Value $getter
    }
    return $item
}

function New-FakeItemCollection {
    # Folder.Items: Sort, IncludeRecurrences, Restrict -> a collection with
    # GetFirst/GetNext. Restrict returns every item given (the reader must
    # enforce the window itself); the calls are recorded in -Log.
    param([object[]]$Appointments = @(), [Parameter(Mandatory = $true)][AllowEmptyCollection()] $Log, [switch]$ThrowOnRestrict)

    $restricted = [pscustomobject]@{ _items = @($Appointments); _index = 0; _log = $Log }
    $restricted | Add-Member -MemberType ScriptProperty -Name Count -Value { @($this._items).Count }
    $restricted | Add-Member -MemberType ScriptMethod -Name GetFirst -Value {
        [void]$this._log.Add('GetFirst')
        $this._index = 0
        if (@($this._items).Count -eq 0) { return $null }
        $this._index = 1
        return $this._items[0]
    }
    $restricted | Add-Member -MemberType ScriptMethod -Name GetNext -Value {
        if ($this._index -ge @($this._items).Count) { return $null }
        $i = $this._index
        $this._index = $i + 1
        return $this._items[$i]
    }

    $items = [pscustomobject]@{ IncludeRecurrences = $false; _restricted = $restricted; _log = $Log; _throw = [bool]$ThrowOnRestrict }
    $items | Add-Member -MemberType ScriptMethod -Name Sort -Value { param($Property) [void]$this._log.Add('Sort:' + $Property) }
    $items | Add-Member -MemberType ScriptMethod -Name Restrict -Value {
        param($Filter)
        [void]$this._log.Add('Restrict:IncludeRecurrences=' + $this.IncludeRecurrences)
        [void]$this._log.Add('Filter:' + $Filter)
        if ($this._throw) { throw (New-Object System.Runtime.InteropServices.COMException 'restrict failed', -2147352567) }
        return $this._restricted
    }
    return $items
}

function New-FakeFolderCollection {
    # A Folders (or Stores) collection: Count and Item(1-based index).
    param([object[]]$List = @())
    $c = [pscustomobject]@{ _list = @($List) }
    $c | Add-Member -MemberType ScriptProperty -Name Count -Value { @($this._list).Count }
    $c | Add-Member -MemberType ScriptMethod -Name Item -Value { param($Index) return $this._list[[int]$Index - 1] }
    return $c
}

function New-FakeFolder {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [object[]]$Appointments = @(),
        [object[]]$Children = @(),
        [int]$DefaultItemType = 1,
        [switch]$ThrowOnRestrict,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()] $Log
    )
    return [pscustomobject]@{
        Name            = $Name
        DefaultItemType = $DefaultItemType
        Items           = (New-FakeItemCollection -Appointments $Appointments -Log $Log -ThrowOnRestrict:$ThrowOnRestrict)
        Folders         = (New-FakeFolderCollection -List $Children)
    }
}

function New-FakeStore {
    param([Parameter(Mandatory = $true)][string]$DisplayName, [Parameter(Mandatory = $true)] $Calendar)
    $store = [pscustomobject]@{ DisplayName = $DisplayName; _calendar = $Calendar }
    $store | Add-Member -MemberType ScriptMethod -Name GetDefaultFolder -Value { param($Type) if ([int]$Type -eq 9) { return $this._calendar }; return $null }
    return $store
}

function New-FakeNamespace {
    <#
    The MAPI namespace: GetDefaultFolder(9) is -DefaultCalendar; Folders are
    -Roots (the top-level mailbox folders); Stores are -Stores.
    #>
    param(
        $DefaultCalendar = $null,
        [object[]]$Roots = @(),
        [object[]]$Stores = @(),
        [switch]$NoDefaultStore,
        [switch]$ThrowOnLogon
    )
    $defaultStore = $null
    if (-not $NoDefaultStore) { $defaultStore = [pscustomobject]@{ DisplayName = 'Default store' } }
    $ns = [pscustomobject]@{
        _calendar    = $DefaultCalendar
        _throw       = [bool]$ThrowOnLogon
        Folders      = (New-FakeFolderCollection -List $Roots)
        Stores       = (New-FakeFolderCollection -List $Stores)
        DefaultStore = $defaultStore
    }
    $ns | Add-Member -MemberType ScriptMethod -Name GetDefaultFolder -Value { param($Type) if ([int]$Type -eq 9) { return $this._calendar }; return $null }
    $ns | Add-Member -MemberType ScriptMethod -Name Logon -Value {
        # Logon(profile, password, showDialog, newSession): the arguments are not used.
        $null = $args
        if ($this._throw) { throw (New-Object System.Runtime.InteropServices.COMException 'no profile', -2147221219) }
    }
    return $ns
}

function New-FakeApplication {
    param([Parameter(Mandatory = $true)] $Namespace)
    $app = [pscustomobject]@{ _ns = $Namespace }
    $app | Add-Member -MemberType ScriptMethod -Name GetNamespace -Value { param($Type) if ($Type -ne 'MAPI') { throw 'not MAPI' }; return $this._ns }
    return $app
}

function New-FakeSession {
    # What Connect-SyncoraOutlook returns, over a fake namespace.
    param([Parameter(Mandatory = $true)] $Namespace)
    return @{ Application = (New-FakeApplication -Namespace $Namespace); Namespace = $Namespace }
}

function New-FakeConfig {
    # The defaults, with dotted-path overrides: New-FakeConfig @{ 'privacy.subject' = 'send' }.
    param([hashtable]$Set = @{})
    $c = Get-SyncoraConfigDefault
    foreach ($path in $Set.Keys) {
        $segments = $path.Split('.')
        $node = $c
        for ($i = 0; $i -lt $segments.Count - 1; $i++) { $node = $node[$segments[$i]] }
        $node[$segments[$segments.Count - 1]] = $Set[$path]
    }
    return $c
}
