# The Outlook reader (issue #22) over a fake COM object model: mapping, the
# window, recurrences, daylight saving, availability, private events, the
# filters, ids, the calendars, the limits, and the four "Outlook unavailable"
# codes. Runs on any OS (no Outlook needed).

BeforeDiscovery {
    # -Skip is evaluated at discovery, before BeforeAll loads TestHelpers.ps1.
    $IsWindowsLike = ($PSVersionTable.PSEdition -eq 'Desktop') -or ((Test-Path variable:IsWindows) -and $IsWindows)
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')

    $script:WinStart = [DateTime]::SpecifyKind([DateTime]'2026-03-01T00:00:00', [DateTimeKind]::Utc)
    $script:WinEnd = [DateTime]::SpecifyKind([DateTime]'2026-04-15T00:00:00', [DateTimeKind]::Utc)
    $script:Pacific = Get-FakeTimeZone -Ids @('Pacific Standard Time', 'America/Los_Angeles')

    function Read-Fake {
        # Reads -Appointments from a default calendar; returns the reader's result.
        param([object[]]$Appointments, $Config = (New-FakeConfig), $Log = (New-FakeLog))
        $ns = New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments $Appointments -Log $Log)
        return (Read-SyncoraOutlook -Config $Config -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Session (New-FakeSession -Namespace $ns))
    }

    function Get-Sha256Hex {
        param([string]$Text)
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)) } finally { $sha.Dispose() }
        return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    }
}

Describe 'Mapping an appointment' {
    It 'maps a timed event to UTC instants with its IANA zone and the contract key order' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Start '2026-03-10 09:00' -End '2026-03-10 10:30' -TimeZoneId 'W. Europe Standard Time' -Log $log
        $r = Read-Fake -Appointments @($a) -Log $log
        $r.Complete | Should -BeTrue
        @($r.Events).Count | Should -Be 1
        $e = $r.Events[0]
        @($e.Keys) | Should -Be @('id', 'start', 'end', 'allDay', 'timeZone', 'availability', 'private', 'recurring')
        $e['start'] | Should -Be '2026-03-10T09:00:00Z'
        $e['end'] | Should -Be '2026-03-10T10:30:00Z'
        $e['allDay'] | Should -BeFalse
        $e['timeZone'] | Should -Be 'Europe/Berlin'
        $e['availability'] | Should -Be 'busy'
        $e['private'] | Should -BeFalse
        $e['recurring'] | Should -BeFalse
    }

    It 'maps an all-day event to local dates (end exclusive), whatever the UTC offset' {
        $log = New-FakeLog
        $a = New-FakeAppointment -AllDay -Start '2026-03-12 00:00' -End '2026-03-13 00:00' -UserZone $script:Pacific -TimeZoneId 'Pacific Standard Time' -Log $log
        $e = (Read-Fake -Appointments @($a) -Log $log).Events[0]
        $e['allDay'] | Should -BeTrue
        $e['start'] | Should -Be '2026-03-12'
        $e['end'] | Should -Be '2026-03-13'
        $e['timeZone'] | Should -Be 'America/Los_Angeles'
    }

    It 'maps multi-day timed and all-day events' {
        $log = New-FakeLog
        $timed = New-FakeAppointment -GlobalId 'G-T' -Start '2026-03-20 22:00' -End '2026-03-22 06:00' -Log $log
        $days = New-FakeAppointment -GlobalId 'G-D' -AllDay -Start '2026-03-23 00:00' -End '2026-03-26 00:00' -Log $log
        $r = Read-Fake -Appointments @($timed, $days) -Log $log
        $r.Events[0]['start'] | Should -Be '2026-03-20T22:00:00Z'
        $r.Events[0]['end'] | Should -Be '2026-03-22T06:00:00Z'
        $r.Events[1]['start'] | Should -Be '2026-03-23'
        $r.Events[1]['end'] | Should -Be '2026-03-26'
    }

    It 'gives each occurrence of a recurring series, and a moved exception, its own id' {
        $log = New-FakeLog
        $occ = @(
            (New-FakeAppointment -GlobalId 'SERIES-1' -Recurring -RecurrenceState 2 -Start '2026-03-02 09:00' -End '2026-03-02 09:30' -Log $log)
            (New-FakeAppointment -GlobalId 'SERIES-1' -Recurring -RecurrenceState 3 -Start '2026-03-09 11:00' -End '2026-03-09 11:45' -Log $log)
            (New-FakeAppointment -GlobalId 'SERIES-1' -Recurring -RecurrenceState 2 -Start '2026-03-16 09:00' -End '2026-03-16 09:30' -Log $log)
        )
        $r = Read-Fake -Appointments $occ -Log $log
        $r.Complete | Should -BeTrue
        @($r.Events).Count | Should -Be 3
        @($r.Events | ForEach-Object { $_['id'] } | Sort-Object -Unique).Count | Should -Be 3
        @($r.Events | ForEach-Object { $_['recurring'] }) | Should -Be @($true, $true, $true)
        $r.Events[1]['start'] | Should -Be '2026-03-09T11:00:00Z'
        $r.Events[1]['end'] | Should -Be '2026-03-09T11:45:00Z'
        $r.Events[1]['id'] | Should -Be (Get-Sha256Hex -Text 'SERIES-1|2026-03-09T11:00:00Z')
    }

    It 'converts across the daylight saving change (Pacific, 2026-03-08)' {
        $log = New-FakeLog
        $before = New-FakeAppointment -GlobalId 'G1' -Start '2026-03-07 09:00' -End '2026-03-07 10:00' -UserZone $script:Pacific -TimeZoneId 'Pacific Standard Time' -Log $log
        $across = New-FakeAppointment -GlobalId 'G2' -Start '2026-03-08 01:30' -End '2026-03-08 03:30' -UserZone $script:Pacific -TimeZoneId 'Pacific Standard Time' -Log $log
        $after = New-FakeAppointment -GlobalId 'G3' -Start '2026-03-09 09:00' -End '2026-03-09 10:00' -UserZone $script:Pacific -TimeZoneId 'Pacific Standard Time' -Log $log
        $r = Read-Fake -Appointments @($before, $across, $after) -Log $log
        $r.Events[0]['start'] | Should -Be '2026-03-07T17:00:00Z'
        $r.Events[1]['start'] | Should -Be '2026-03-08T09:30:00Z'
        # 01:30 PST to 03:30 PDT is one hour.
        $r.Events[1]['end'] | Should -Be '2026-03-08T10:30:00Z'
        $r.Events[2]['start'] | Should -Be '2026-03-09T16:00:00Z'
        @($r.Events | ForEach-Object { $_['timeZone'] } | Sort-Object -Unique) | Should -Be @('America/Los_Angeles')
    }

    It 'maps BusyStatus <Busy> to <Expected>' -TestCases @(
        @{ Busy = 0; Expected = 'free' }
        @{ Busy = 1; Expected = 'tentative' }
        @{ Busy = 2; Expected = 'busy' }
        @{ Busy = 3; Expected = 'out_of_office' }
        @{ Busy = 4; Expected = 'working_elsewhere' }
        @{ Busy = 7; Expected = 'unknown' }
    ) {
        $log = New-FakeLog
        $a = New-FakeAppointment -BusyStatus $Busy -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        (Read-Fake -Appointments @($a) -Log $log).Events[0]['availability'] | Should -Be $Expected
    }

    It 'leaves timeZone out when the zone is unknown or missing' {
        $log = New-FakeLog
        $a = New-FakeAppointment -GlobalId 'A' -TimeZoneId 'tzone://Microsoft/Custom' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $b = New-FakeAppointment -GlobalId 'B' -TimeZoneId $null -Start '2026-03-11 09:00' -End '2026-03-11 10:00' -Log $log
        $r = Read-Fake -Appointments @($a, $b) -Log $log
        $r.Events[0].Contains('timeZone') | Should -BeFalse
        $r.Events[1].Contains('timeZone') | Should -BeFalse
    }

    It 'skips items that are not appointments' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Class 53 -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $r = Read-Fake -Appointments @($a) -Log $log
        @($r.Events).Count | Should -Be 0
        $r.Filtered | Should -Be 0
    }
}

Describe 'The window' {
    It 'sorts, expands recurrences, then restricts, and iterates with GetFirst/GetNext' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $null = Read-Fake -Appointments @($a) -Log $log
        $calls = @($log | Where-Object { $_ -notlike 'read:*' })
        $calls[0] | Should -Be 'Sort:[Start]'
        $calls[1] | Should -Be 'Restrict:IncludeRecurrences=True'
        $calls[2] | Should -Match "^Filter:\[Start\] < '.+' AND \[End\] > '.+'$"
        $calls[3] | Should -Be 'GetFirst'
    }

    It 'drops what Restrict returned outside the window (safety filter), without counting it as filtered' {
        $log = New-FakeLog
        $inside = New-FakeAppointment -GlobalId 'IN' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $early = New-FakeAppointment -GlobalId 'EARLY' -Start '2026-02-27 09:00' -End '2026-03-01 00:00' -Log $log
        $late = New-FakeAppointment -GlobalId 'LATE' -Start '2026-04-15 00:00' -End '2026-04-15 01:00' -Log $log
        $straddle = New-FakeAppointment -GlobalId 'STRADDLE' -Start '2026-02-28 23:00' -End '2026-03-01 01:00' -Log $log
        $r = Read-Fake -Appointments @($inside, $early, $late, $straddle) -Log $log
        @($r.Events).Count | Should -Be 2
        $r.Filtered | Should -Be 0
        $r.Complete | Should -BeTrue
    }

    It 'formats the Restrict filter in the culture''s short date and time, one day wider' {
        $us = [Globalization.CultureInfo]::GetCultureInfo('en-US')
        $de = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
        Get-SyncoraRestrictFilter -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Culture $us -TimeZone ([TimeZoneInfo]::Utc) |
            Should -Be "[Start] < '4/16/2026 12:00 AM' AND [End] > '2/28/2026 12:00 AM'"
        Get-SyncoraRestrictFilter -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Culture $de -TimeZone ([TimeZoneInfo]::Utc) |
            Should -Be "[Start] < '16.04.2026 00:00' AND [End] > '28.02.2026 00:00'"
    }

    It 'converts the filter to the local zone' {
        $us = [Globalization.CultureInfo]::GetCultureInfo('en-US')
        Get-SyncoraRestrictFilter -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Culture $us -TimeZone $script:Pacific |
            Should -Be "[Start] < '4/15/2026 5:00 PM' AND [End] > '2/27/2026 4:00 PM'"
    }
}

Describe 'Privacy and filters in the reader' {
    It 'never reads the subject or the location when both are omitted (the defaults)' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Subject 'SUBJECT-MARKER-7f3a' -Location 'LOCATION-MARKER-9c2e' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $r = Read-Fake -Appointments @($a) -Log $log
        @($log | Where-Object { $_ -like 'read:*' }) | Should -BeNullOrEmpty
        $r.Events[0].Contains('subject') | Should -BeFalse
        $r.Events[0].Contains('location') | Should -BeFalse
    }

    It 'never reads recipients, organizer, body, attachments or other content properties' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.subject' = 'send'; 'privacy.location' = 'send'; 'filters.excludeCategories' = @('X'); 'filters.excludeSubjectPatterns' = @('^zzz') }
        $a = New-FakeAppointment -Sensitivity 2 -Recurring -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $b = New-FakeAppointment -GlobalId '' -EntryId 'E2' -AllDay -Start '2026-03-11 00:00' -End '2026-03-12 00:00' -Log $log
        $null = Read-Fake -Appointments @($a, $b) -Config $cfg -Log $log
        @($log | Where-Object { $_ -like 'forbidden:*' }) | Should -BeNullOrEmpty
    }

    It 'the fake records a forbidden read (so the test above can fail)' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        # PowerShell turns a getter's exception into $null on member access; the log is the proof.
        $a.Body | Should -BeNullOrEmpty
        $null = $a.Recipients
        @($log) | Should -Be @('forbidden:Body', 'forbidden:Recipients')
    }

    It 'sends a sanitised subject and location when the policy says send' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.subject' = 'send'; 'privacy.location' = 'send' }
        $a = New-FakeAppointment -Subject '  Budget   review with person.a@example.test ' -Location 'Room 5; https://teams.example.test/l/meet/1, +1 555 010 0199' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $e = (Read-Fake -Appointments @($a) -Config $cfg -Log $log).Events[0]
        $e['subject'] | Should -Be 'Budget review with'
        $e['location'] | Should -Be 'Room 5'
        @($e.Keys) | Should -Be @('id', 'start', 'end', 'allDay', 'timeZone', 'subject', 'location', 'availability', 'private', 'recurring')
    }

    It 'only trims the location when stripLinksFromLocation is false' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.location' = 'send'; 'privacy.stripLinksFromLocation' = $false }
        $a = New-FakeAppointment -Location '  Room 5; https://teams.example.test/l/meet/1 ' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        (Read-Fake -Appointments @($a) -Config $cfg -Log $log).Events[0]['location'] | Should -Be 'Room 5; https://teams.example.test/l/meet/1'
    }

    It 'sends a private event (Sensitivity <Sensitivity>) as availability only by default' -TestCases @(
        @{ Sensitivity = 2 }
        @{ Sensitivity = 3 }
    ) {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.subject' = 'send'; 'privacy.location' = 'send' }
        $a = New-FakeAppointment -Sensitivity $Sensitivity -Subject 'Doctor' -Location 'Clinic' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $e = (Read-Fake -Appointments @($a) -Config $cfg -Log $log).Events[0]
        $e['private'] | Should -BeTrue
        $e.Contains('subject') | Should -BeFalse
        $e.Contains('location') | Should -BeFalse
    }

    It 'applies the ordinary policy to private events with privateEvents applyPolicy' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.subject' = 'send'; 'privacy.location' = 'send'; 'privacy.privateEvents' = 'applyPolicy' }
        $a = New-FakeAppointment -Sensitivity 2 -Subject 'Doctor' -Location 'Clinic' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $e = (Read-Fake -Appointments @($a) -Config $cfg -Log $log).Events[0]
        $e['private'] | Should -BeTrue
        $e['subject'] | Should -Be 'Doctor'
        $e['location'] | Should -Be 'Clinic'
    }

    It 'treats Sensitivity personal (1) as not private' {
        $log = New-FakeLog
        $a = New-FakeAppointment -Sensitivity 1 -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        (Read-Fake -Appointments @($a) -Log $log).Events[0]['private'] | Should -BeFalse
    }

    It 'drops and counts events by category, subject pattern, all-day and availability' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{
            'filters.excludeCategories'      = @('personal')
            'filters.excludeSubjectPatterns' = @('^ooo\b', 'interview')
            'outlook.includeAllDay'          = $false
            'outlook.includeAvailability'    = @('busy', 'tentative')
        }
        $list = @(
            (New-FakeAppointment -GlobalId 'KEEP' -Subject 'Planning' -Categories 'Blue Category' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log)
            (New-FakeAppointment -GlobalId 'CAT' -Subject 'Gym' -Categories 'Red Category, Personal' -Start '2026-03-10 11:00' -End '2026-03-10 12:00' -Log $log)
            (New-FakeAppointment -GlobalId 'PAT1' -Subject 'OOO lunch' -Start '2026-03-10 12:00' -End '2026-03-10 13:00' -Log $log)
            (New-FakeAppointment -GlobalId 'PAT2' -Subject 'Final INTERVIEW round' -Start '2026-03-10 14:00' -End '2026-03-10 15:00' -Log $log)
            (New-FakeAppointment -GlobalId 'ALLDAY' -AllDay -Start '2026-03-11 00:00' -End '2026-03-12 00:00' -Log $log)
            (New-FakeAppointment -GlobalId 'FREE' -BusyStatus 0 -Start '2026-03-12 09:00' -End '2026-03-12 10:00' -Log $log)
            (New-FakeAppointment -GlobalId 'UNKNOWN' -BusyStatus 9 -Start '2026-03-13 09:00' -End '2026-03-13 10:00' -Log $log)
        )
        $r = Read-Fake -Appointments $list -Config $cfg -Log $log
        @($r.Events).Count | Should -Be 2
        $r.Filtered | Should -Be 5
        $r.Complete | Should -BeTrue
        # Subject patterns are matched even though the subject is not sent.
        @($r.Events | Where-Object { $_.Contains('subject') }) | Should -BeNullOrEmpty
        $r.Events[1]['availability'] | Should -Be 'unknown'
    }

    It 'drops unknown availability when busy is not included' {
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'outlook.includeAvailability' = @('free', 'tentative') }
        $a = New-FakeAppointment -BusyStatus 9 -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log
        $r = Read-Fake -Appointments @($a) -Config $cfg -Log $log
        @($r.Events).Count | Should -Be 0
        $r.Filtered | Should -Be 1
    }
}

Describe 'Ids' {
    It 'are the SHA-256 of GlobalAppointmentID and the start, stable across two reads' {
        $first = Read-Fake -Appointments @((New-FakeAppointment -GlobalId 'GAID-STABLE' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log (New-FakeLog)))
        $second = Read-Fake -Appointments @((New-FakeAppointment -GlobalId 'GAID-STABLE' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log (New-FakeLog)))
        $first.Events[0]['id'] | Should -Be $second.Events[0]['id']
        $first.Events[0]['id'] | Should -Match '^[0-9a-f]{64}$'
        $first.Events[0]['id'] | Should -Be (Get-Sha256Hex -Text 'GAID-STABLE|2026-03-10T09:00:00Z')
    }

    It 'fall back to EntryID when GlobalAppointmentID is empty' {
        $r = Read-Fake -Appointments @((New-FakeAppointment -GlobalId '' -EntryId 'ENTRY-42' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log (New-FakeLog)))
        $r.Events[0]['id'] | Should -Be (Get-Sha256Hex -Text 'ENTRY-42|2026-03-10T09:00:00Z')
    }

    It 'make the snapshot incomplete when an item has neither id' {
        $r = Read-Fake -Appointments @((New-FakeAppointment -GlobalId '' -EntryId '' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log (New-FakeLog)))
        @($r.Events).Count | Should -Be 0
        $r.Invalid | Should -Be 1
        $r.Complete | Should -BeFalse
    }
}

Describe 'Calendars' {
    BeforeEach {
        $log = New-FakeLog
        $default = New-FakeFolder -Name 'Calendar' -Log $log -Appointments @((New-FakeAppointment -GlobalId 'D1' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log))
        $team = New-FakeFolder -Name 'Team' -Log $log -Appointments @((New-FakeAppointment -GlobalId 'T1' -Start '2026-03-11 09:00' -End '2026-03-11 10:00' -Log $log))
        $teamParent = New-FakeFolder -Name 'Calendar' -Log $log -Children @($team)
        $inbox = New-FakeFolder -Name 'Inbox' -DefaultItemType 0 -Log $log
        $mailbox = New-FakeFolder -Name 'Mailbox - Person A' -Log $log -Children @($inbox, $teamParent)
        $sharedCal = New-FakeFolder -Name 'Calendar' -Log $log -Appointments @(
            (New-FakeAppointment -GlobalId 'S1' -Start '2026-03-12 09:00' -End '2026-03-12 10:00' -Log $log)
            # The same occurrence as in the default calendar.
            (New-FakeAppointment -GlobalId 'D1' -Start '2026-03-10 09:00' -End '2026-03-10 10:00' -Log $log)
        )
        $ns = New-FakeNamespace -DefaultCalendar $default -Roots @($mailbox) -Stores @((New-FakeStore -DisplayName 'Shared Store' -Calendar $sharedCal))
        $session = New-FakeSession -Namespace $ns
    }

    It 'resolves default, a folder path (any case) and a store name, and removes duplicates' {
        $cfg = New-FakeConfig @{ 'outlook.calendars' = @('default', '\\mailbox - person a\Calendar\TEAM', 'Shared Store') }
        $r = Read-SyncoraOutlook -Config $cfg -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Session $session
        $r.Complete | Should -BeTrue
        $r.Calendars | Should -Be 3
        $r.CalendarsRead | Should -Be 3
        @($r.Events).Count | Should -Be 3
        $r.Duplicates | Should -Be 1
    }

    It 'marks the snapshot incomplete for a calendar that is not found (<Name>), logging only its index' -TestCases @(
        @{ Name = 'an unknown path'; Entry = '\\Mailbox - Person A\Calendar\Nope' }
        @{ Name = 'an unknown store'; Entry = 'Nobody' }
        @{ Name = 'a mail folder'; Entry = '\\Mailbox - Person A\Inbox' }
        @{ Name = 'an empty path'; Entry = '\\' }
    ) {
        Mock Write-SyncoraLog {}
        $cfg = New-FakeConfig @{ 'outlook.calendars' = @('default', $Entry) }
        $r = Read-SyncoraOutlook -Config $cfg -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Session $session
        $r.Complete | Should -BeFalse
        $r.CalendarsRead | Should -Be 1
        @($r.Events).Count | Should -Be 1
        Should -Invoke Write-SyncoraLog -Times 1 -Exactly -ParameterFilter { $Name -eq 'outlook.calendar' -and $Data.code -eq 'CALENDAR_NOT_FOUND' -and $Data.calendarIndex -eq 1 -and $Data.Count -eq 2 }
    }

    It 'marks the snapshot incomplete when reading a calendar fails, and reads the others' {
        Mock Write-SyncoraLog {}
        $broken = New-FakeFolder -Name 'Broken' -ThrowOnRestrict -Log $log
        $ns2 = New-FakeNamespace -DefaultCalendar $broken -Stores @((New-FakeStore -DisplayName 'Shared Store' -Calendar $sharedCal))
        $cfg = New-FakeConfig @{ 'outlook.calendars' = @('default', 'Shared Store') }
        $r = Read-SyncoraOutlook -Config $cfg -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd -Session (New-FakeSession -Namespace $ns2)
        $r.Complete | Should -BeFalse
        @($r.Events).Count | Should -Be 2
        Should -Invoke Write-SyncoraLog -Times 1 -Exactly -ParameterFilter { $Name -eq 'outlook.calendar' -and $Data.code -eq 'CALENDAR_READ_FAILED' -and $Data.calendarIndex -eq 0 }
    }
}

Describe 'limits.maxEvents' {
    It 'stops after the limit and marks the snapshot incomplete' {
        Mock Write-SyncoraLog {}
        $log = New-FakeLog
        $list = 1..4 | ForEach-Object { New-FakeAppointment -GlobalId ('L' + $_) -Start ([DateTime]'2026-03-10 09:00').AddDays($_) -End ([DateTime]'2026-03-10 10:00').AddDays($_) -Log $log }
        $r = Read-Fake -Appointments $list -Config (New-FakeConfig @{ 'limits.maxEvents' = 2 }) -Log $log
        @($r.Events).Count | Should -Be 2
        $r.Truncated | Should -BeTrue
        $r.Complete | Should -BeFalse
        Should -Invoke Write-SyncoraLog -Times 1 -Exactly -ParameterFilter { $Name -eq 'outlook.limit' -and $Data.code -eq 'EVENT_LIMIT' }
    }

    It 'is complete at exactly the limit' {
        $log = New-FakeLog
        $list = 1..2 | ForEach-Object { New-FakeAppointment -GlobalId ('L' + $_) -Start ([DateTime]'2026-03-10 09:00').AddDays($_) -End ([DateTime]'2026-03-10 10:00').AddDays($_) -Log $log }
        $r = Read-Fake -Appointments $list -Config (New-FakeConfig @{ 'limits.maxEvents' = 2 }) -Log $log
        @($r.Events).Count | Should -Be 2
        $r.Complete | Should -BeTrue
    }
}

Describe 'Outlook unavailable (exit 4)' {
    BeforeEach {
        Mock Write-SyncoraLog {}
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        $script:FakeApp = New-FakeApplication -Namespace (New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Log (New-FakeLog)))
        Mock New-SyncoraOutlookApplication { $script:FakeApp }

        function Get-ConnectError {
            try { $null = Connect-SyncoraOutlook; return $null } catch { return (Get-SyncoraErrorInfo -ErrorRecord $_) }
        }
    }

    It 'connects to a working (fake) Outlook' {
        $s = Connect-SyncoraOutlook
        $s.Namespace | Should -Not -BeNullOrEmpty
        Disconnect-SyncoraOutlook -Session $s
        $s.Namespace | Should -BeNullOrEmpty
    }

    It 'NEW_OUTLOOK when New Outlook is switched on, checked first' {
        Mock Test-SyncoraNewOutlookDefault { $true }
        $info = Get-ConnectError
        $info.Code | Should -Be 'NEW_OUTLOOK'
        $info.ExitCode | Should -Be 4
        Should -Invoke New-SyncoraOutlookApplication -Times 0 -Exactly
    }

    It 'NEW_OUTLOOK when the class is missing and olk.exe is installed' {
        Mock New-SyncoraOutlookApplication { $null }
        Mock Test-SyncoraNewOutlookInstalled { $true }
        $info = Get-ConnectError
        $info.Code | Should -Be 'NEW_OUTLOOK'
        $info.ExitCode | Should -Be 4
    }

    It 'OUTLOOK_NOT_INSTALLED when the class is not registered' {
        Mock New-SyncoraOutlookApplication { $null }
        $info = Get-ConnectError
        $info.Code | Should -Be 'OUTLOOK_NOT_INSTALLED'
        $info.ExitCode | Should -Be 4
    }

    It 'OUTLOOK_NOT_INSTALLED when COM says class not registered (0x80040154)' {
        Mock New-SyncoraOutlookApplication { throw (New-Object System.Runtime.InteropServices.COMException 'Class not registered', -2147221164) }
        (Get-ConnectError).Code | Should -Be 'OUTLOOK_NOT_INSTALLED'
    }

    It 'COM_ERROR for any other COM failure, logging the HResult and type only' {
        Mock New-SyncoraOutlookApplication { throw (New-Object System.Runtime.InteropServices.COMException 'SUBJECT-MARKER-7f3a', -2146959355) }
        $info = Get-ConnectError
        $info.Code | Should -Be 'COM_ERROR'
        $info.ExitCode | Should -Be 4
        $info.Message | Should -Match '0x80080005'
        $info.Message | Should -Not -Match 'MARKER'
        Should -Invoke Write-SyncoraLog -Times 1 -Exactly -ParameterFilter { $Name -eq 'outlook.unavailable' -and $Data.code -eq 'COM_ERROR' -and $Data.hresult -eq -2146959355 -and $Data.errorType -eq 'System.Runtime.InteropServices.COMException' }
    }

    It 'NO_PROFILE when the logon fails' {
        $script:FakeApp = New-FakeApplication -Namespace (New-FakeNamespace -ThrowOnLogon)
        $info = Get-ConnectError
        $info.Code | Should -Be 'NO_PROFILE'
        $info.ExitCode | Should -Be 4
    }

    It 'NO_PROFILE when there is no default store' {
        $script:FakeApp = New-FakeApplication -Namespace (New-FakeNamespace -NoDefaultStore)
        (Get-ConnectError).Code | Should -Be 'NO_PROFILE'
    }

    It 'Read-SyncoraOutlook passes the error on (exit 4)' {
        Mock New-SyncoraOutlookApplication { $null }
        try {
            $null = Read-SyncoraOutlook -Config (New-FakeConfig) -WindowStartUtc $script:WinStart -WindowEndUtc $script:WinEnd
            throw 'expected an error'
        }
        catch {
            (Get-SyncoraErrorInfo -ErrorRecord $_).Code | Should -Be 'OUTLOOK_NOT_INSTALLED'
        }
    }

    It 'the real probes report nothing outside Windows' -Skip:$IsWindowsLike {
        Test-SyncoraWindows | Should -BeFalse
    }
}

Describe 'COM release' {
    It 'ignores what is not a COM object' {
        { Remove-SyncoraComObject -InputObject $null } | Should -Not -Throw
        { Remove-SyncoraComObject -InputObject ([pscustomobject]@{ a = 1 }) } | Should -Not -Throw
        { Remove-SyncoraComObject -InputObject 'text' } | Should -Not -Throw
    }
}
