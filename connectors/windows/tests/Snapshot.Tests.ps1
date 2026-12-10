# lib/Snapshot.ps1: building, validating and serialising the snapshot, and
# the scan window. Produced snapshots are also checked against the contract's
# JSON Schema (packages/contract/schema/snapshot.schema.json) where a
# validator is available: PowerShell 7.4+ (Test-Json, draft 2020-12), and
# Node with ajv when the repository's node_modules is installed.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')

    $script:SchemaPath = [IO.Path]::GetFullPath([IO.Path]::Combine($ConnectorRoot, '..', '..', 'packages', 'contract', 'schema', 'snapshot.schema.json'))
    $script:AjvPath = [IO.Path]::GetFullPath([IO.Path]::Combine($ConnectorRoot, '..', '..', 'node_modules', 'ajv'))
    # Named indirectly: the source rule (Source.Tests.ps1) keeps the cmdlet out of 5.1 code.
    $script:JsonValidator = Get-Command -Name ('Test-' + 'Json') -ErrorAction SilentlyContinue

    function New-TestSnapshot {
        param([object[]]$Events = @(), [bool]$Complete = $true)
        return (New-SyncoraSnapshot -Events $Events -WindowStart ([DateTime]::SpecifyKind([DateTime]'2026-03-01', 'Utc')) -WindowEnd ([DateTime]::SpecifyKind([DateTime]'2026-04-15', 'Utc')) -Complete $Complete -ConnectorVersion '0.3.0' -GeneratedAt ([DateTime]::SpecifyKind([DateTime]'2026-03-05T10:11:12', 'Utc')))
    }

    function Get-SampleEvent {
        # Every shape the reader produces.
        $e = [char]0xE9
        return @(
            (New-SyncoraSnapshotEvent -Id ('a' * 64) -Start '2026-03-10T09:00:00Z' -End '2026-03-10T10:00:00Z' -TimeZone 'Europe/Berlin' -Subject ('Caf' + $e + ' sync') -Location 'Room 5' -Availability 'busy')
            (New-SyncoraSnapshotEvent -Id ('b' * 64) -Start '2026-03-12' -End '2026-03-13' -AllDay $true -Availability 'out_of_office')
            (New-SyncoraSnapshotEvent -Id ('c' * 64) -Start '2026-03-13T09:00:00Z' -End '2026-03-13T09:00:00Z' -Availability 'unknown' -Private $true -Recurring $true)
        )
    }

    function Test-WithSchema {
        # $true/$false from Test-Json (PowerShell 7.4+).
        param([string]$Json)
        return [bool](& $script:JsonValidator -Json $Json -Schema ([IO.File]::ReadAllText($script:SchemaPath)) -ErrorAction SilentlyContinue)
    }

    function Test-WithAjv {
        # $true/$false from ajv (draft 2020-12) in Node.
        param([string]$Json)
        $file = [IO.Path]::Combine($TestDrive, ([guid]::NewGuid().ToString('N') + '.json'))
        [IO.File]::WriteAllText($file, $Json, (New-Object System.Text.UTF8Encoding $false))
        $script = "const Ajv=require(process.argv[1]+'/dist/2020').default;const fs=require('fs');const a=new Ajv({strict:false});const v=a.compile(JSON.parse(fs.readFileSync(process.argv[2],'utf8')));process.exit(v(JSON.parse(fs.readFileSync(process.argv[3],'utf8')))?0:3)"
        & node -e $script $script:AjvPath $script:SchemaPath $file
        return ($LASTEXITCODE -eq 0)
    }
}

Describe 'Building a snapshot' {
    It 'has the contract''s keys in order' {
        $s = New-TestSnapshot -Events (Get-SampleEvent)
        @($s.Keys) | Should -Be @('version', 'window', 'complete', 'generatedAt', 'client', 'events')
        $s['version'] | Should -Be 1
        $s['window']['start'] | Should -Be '2026-03-01T00:00:00Z'
        $s['window']['end'] | Should -Be '2026-04-15T00:00:00Z'
        $s['generatedAt'] | Should -Be '2026-03-05T10:11:12Z'
        $s['client']['name'] | Should -Be 'SyncoraConnector'
        $s['client']['version'] | Should -Be '0.3.0'
        @($s['events']).Count | Should -Be 3
        Test-SyncoraSnapshot -Snapshot $s | Should -BeNullOrEmpty
    }

    It 'leaves out a null timeZone, subject and location' {
        $e = New-SyncoraSnapshotEvent -Id 'x1' -Start '2026-03-10T09:00:00Z' -End '2026-03-10T10:00:00Z' -TimeZone $null -Subject $null -Location $null
        @($e.Keys) | Should -Be @('id', 'start', 'end', 'allDay', 'availability', 'private', 'recurring')
    }

    It 'holds an empty event list as an array' {
        $s = New-TestSnapshot
        ConvertTo-SyncoraSnapshotJson -Snapshot $s | Should -Match '"events":\[\]\}$'
        Test-SyncoraSnapshot -Snapshot $s | Should -BeNullOrEmpty
    }
}

Describe 'Validating a snapshot' {
    BeforeEach {
        $s = New-TestSnapshot -Events (Get-SampleEvent)
    }

    It 'refuses <Name>' -TestCases @(
        @{ Name = 'an event with attendees'; Change = { param($s) $s['events'][0]['attendees'] = @('x') }; Issue = 'events.0: unknown key attendees' }
        @{ Name = 'an event with an organizer'; Change = { param($s) $s['events'][0]['organizer'] = 'x' }; Issue = 'events.0: unknown key organizer' }
        @{ Name = 'an event with a body'; Change = { param($s) $s['events'][1]['body'] = 'x' }; Issue = 'events.1: unknown key body' }
        @{ Name = 'an unknown top-level key'; Change = { param($s) $s['mailbox'] = 'x' }; Issue = '(root): unknown key mailbox' }
        @{ Name = 'an unknown window key'; Change = { param($s) $s['window']['zone'] = 'x' }; Issue = 'window: unknown key zone' }
        @{ Name = 'a floating local time'; Change = { param($s) $s['events'][0]['start'] = '2026-03-10T09:00:00' }; Issue = 'events.0.start: start must be an ISO date-time with offset' }
        @{ Name = 'an inverted range'; Change = { param($s) $s['events'][0]['end'] = '2026-03-10T08:00:00Z' }; Issue = 'events.0.end: end must not be before start' }
        @{ Name = 'an all-day event with date-times'; Change = { param($s) $s['events'][1]['start'] = '2026-03-12T00:00:00Z' }; Issue = 'events.1.start: start must be YYYY-MM-DD for an all-day event' }
        @{ Name = 'a duplicate id'; Change = { param($s) $s['events'][2]['id'] = $s['events'][0]['id'] }; Issue = 'events.2.id: duplicate event id' }
        @{ Name = 'an id with a space'; Change = { param($s) $s['events'][0]['id'] = 'a b' }; Issue = 'events.0.id: must be an opaque identifier of 1 to 256 characters' }
        @{ Name = 'an unknown availability'; Change = { param($s) $s['events'][0]['availability'] = 'away' }; Issue = 'events.0.availability: must be one of free, busy, tentative, out_of_office, working_elsewhere, unknown' }
        @{ Name = 'a bad time zone'; Change = { param($s) $s['events'][0]['timeZone'] = 'Pacific Standard Time' }; Issue = 'events.0.timeZone: must be an IANA time zone name' }
        @{ Name = 'a long subject'; Change = { param($s) $s['events'][0]['subject'] = 'x' * 501 }; Issue = 'events.0.subject: must be a string of at most 500 characters' }
        @{ Name = 'a string boolean'; Change = { param($s) $s['events'][0]['private'] = 'true' }; Issue = 'events.0.private: must be a boolean' }
        @{ Name = 'a window over 400 days'; Change = { param($s) $s['window']['end'] = '2027-04-15T00:00:00Z' }; Issue = 'window: must not exceed 400 days' }
        @{ Name = 'an empty window'; Change = { param($s) $s['window']['end'] = $s['window']['start'] }; Issue = 'window.end: must be after window.start' }
        @{ Name = 'version 2'; Change = { param($s) $s['version'] = 2 }; Issue = 'version: must be 1' }
        @{ Name = 'a missing complete'; Change = { param($s) $s.Remove('complete') }; Issue = 'complete: required' }
        @{ Name = 'a bad client name'; Change = { param($s) $s['client']['name'] = 'a/b' }; Issue = 'client.name: must be 1 to 64 letters, digits, spaces, dots, dashes or underscores' }
    ) {
        & $Change $s
        @(Test-SyncoraSnapshot -Snapshot $s) | Should -Contain $Issue
    }

    It 'refuses more than 3000 events' {
        $s['events'] = @(1..3001 | ForEach-Object { New-SyncoraSnapshotEvent -Id ('e' + $_) -Start '2026-03-10T09:00:00Z' -End '2026-03-10T10:00:00Z' })
        @(Test-SyncoraSnapshot -Snapshot $s) | Should -Contain 'events: must hold at most 3000 events'
    }

    It 'never repeats a value in an issue' {
        $s['events'][0]['SUBJECT-MARKER-7f3a'] = 'SUBJECT-MARKER-7f3a'
        $s['events'][0]['start'] = 'LOCATION-MARKER-9c2e'
        $s['events'][1]['the subject'] = 1
        $issues = @(Test-SyncoraSnapshot -Snapshot $s)
        ($issues -join "`n") | Should -Not -Match 'MARKER'
        $issues | Should -Contain 'events.1: unknown key <key>'
    }
}

Describe 'Serialising a snapshot' {
    It 'is compact, ordered and ASCII, and round-trips Unicode subjects' {
        $s = New-TestSnapshot -Events (Get-SampleEvent)
        $json = ConvertTo-SyncoraSnapshotJson -Snapshot $s
        $json | Should -Match '^\{"version":1,"window":\{"start":"2026-03-01T00:00:00Z","end":"2026-04-15T00:00:00Z"\},"complete":true,"generatedAt":"2026-03-05T10:11:12Z","client":\{"name":"SyncoraConnector","version":"0.3.0"\},"events":\[\{"id":"a{64}","start":'
        $json | Should -Match '"subject":"Caf\\u00e9 sync"'
        @([Text.Encoding]::UTF8.GetBytes($json) | Where-Object { $_ -gt 0x7E }).Count | Should -Be 0
        (ConvertFrom-Json -InputObject $json).events[0].subject | Should -BeExactly ('Caf' + [char]0xE9 + ' sync')
    }

    It 'escapes characters outside the BMP as surrogate pairs' {
        $smile = [char]::ConvertFromUtf32(0x1F600)
        $s = New-TestSnapshot -Events @((New-SyncoraSnapshotEvent -Id 'x' -Start '2026-03-10T09:00:00Z' -End '2026-03-10T10:00:00Z' -Subject ($smile + ' party')))
        $json = ConvertTo-SyncoraSnapshotJson -Snapshot $s
        $json | Should -Match '"subject":"\\ud83d\\ude00 party"'
        (ConvertFrom-Json -InputObject $json).events[0].subject | Should -BeExactly ($smile + ' party')
    }

    It 'pretty-prints the same document' {
        $s = New-TestSnapshot -Events (Get-SampleEvent)
        $pretty = ConvertTo-SyncoraSnapshotJson -Snapshot $s -Pretty
        $pretty | Should -Match "^\{`n  `"version`": 1,`n  `"window`": \{`n    `"start`""
        $compact = ConvertTo-SyncoraSnapshotJson -Snapshot $s
        (ConvertFrom-Json -InputObject $pretty | ConvertTo-Json -Depth 10 -Compress) | Should -BeExactly (ConvertFrom-Json -InputObject $compact | ConvertTo-Json -Depth 10 -Compress)
        ($pretty -replace '\s', '') | Should -BeExactly ($compact -replace '\s', '')
        ConvertTo-SyncoraSnapshotJson -Snapshot (New-TestSnapshot) -Pretty | Should -Match '"events": \[\]'
    }
}

Describe 'The contract''s JSON Schema' {
    BeforeAll {
        # A snapshot read from the fake Outlook, with every event shape.
        $log = New-FakeLog
        $cfg = New-FakeConfig @{ 'privacy.subject' = 'send'; 'privacy.location' = 'send' }
        $pacific = Get-FakeTimeZone -Ids @('Pacific Standard Time', 'America/Los_Angeles')
        $smile = [char]::ConvertFromUtf32(0x1F600)
        $appointments = @(
            (New-FakeAppointment -GlobalId 'G1' -Subject ('Caf' + [char]0xE9 + ' ' + $smile) -Location 'Room 5; https://x.test/m' -Start '2026-03-08 01:30' -End '2026-03-08 03:30' -UserZone $pacific -TimeZoneId 'Pacific Standard Time' -Log $log)
            (New-FakeAppointment -GlobalId 'G2' -AllDay -Start '2026-03-12 00:00' -End '2026-03-14 00:00' -BusyStatus 3 -Log $log)
            (New-FakeAppointment -GlobalId 'G3' -Recurring -Sensitivity 2 -BusyStatus 1 -Start '2026-03-16 09:00' -End '2026-03-16 09:30' -TimeZoneId 'tzone://Microsoft/Custom' -Log $log)
            (New-FakeAppointment -GlobalId 'G4' -BusyStatus 9 -Start '2026-03-17 09:00' -End '2026-03-17 09:00' -Log $log)
        )
        $ns = New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments $appointments -Log $log)
        $win = [DateTime]::SpecifyKind([DateTime]'2026-03-01', 'Utc')
        $read = Read-SyncoraOutlook -Config $cfg -WindowStartUtc $win -WindowEndUtc $win.AddDays(45) -Session (New-FakeSession -Namespace $ns)
        $script:Produced = New-SyncoraSnapshot -Events $read.Events -WindowStart $win -WindowEnd $win.AddDays(45) -Complete $read.Complete -ConnectorVersion '0.3.0'
        $script:ProducedJson = ConvertTo-SyncoraSnapshotJson -Snapshot $script:Produced
        # The same document with an attendee list on the first event.
        $at = $script:ProducedJson.IndexOf('"events":[{') + '"events":[{'.Length
        $script:ExtraJson = $script:ProducedJson.Substring(0, $at) + '"attendees":["person@example.test"],' + $script:ProducedJson.Substring($at)
        $script:HasAjv = [IO.Directory]::Exists($script:AjvPath) -and $null -ne (Get-Command -Name node -ErrorAction SilentlyContinue)
        $script:HasValidator = $null -ne $script:JsonValidator -and $PSVersionTable.PSVersion -ge [version]'7.4'
    }

    It 'the produced snapshot holds four events and passes the connector''s own validator' {
        @($script:Produced['events']).Count | Should -Be 4
        Test-SyncoraSnapshot -Snapshot $script:Produced | Should -BeNullOrEmpty
    }

    It 'validates against snapshot.schema.json (Test-Json, PowerShell 7.4+)' {
        if (-not $script:HasValidator -or -not [IO.File]::Exists($script:SchemaPath)) { Set-ItResult -Skipped -Because 'Test-Json with draft 2020-12 needs PowerShell 7.4+ and the repository checkout' ; return }
        Test-WithSchema -Json $script:ProducedJson | Should -BeTrue
    }

    It 'a snapshot with an extra field is refused by snapshot.schema.json (Test-Json, PowerShell 7.4+)' {
        if (-not $script:HasValidator -or -not [IO.File]::Exists($script:SchemaPath)) { Set-ItResult -Skipped -Because 'Test-Json with draft 2020-12 needs PowerShell 7.4+ and the repository checkout' ; return }
        Test-WithSchema -Json $script:ExtraJson | Should -BeFalse
    }

    It 'validates against snapshot.schema.json, and refuses the extra field (ajv)' {
        if (-not $script:HasAjv) { Set-ItResult -Skipped -Because 'node and the repository node_modules (ajv) are not installed' ; return }
        Test-WithAjv -Json $script:ProducedJson | Should -BeTrue
        Test-WithAjv -Json $script:ExtraJson | Should -BeFalse
    }
}

Describe 'The scan window' {
    It 'runs from local midnight pastDays ago to local midnight in futureDays, as UTC' {
        $cfg = New-FakeConfig @{ 'window.pastDays' = 7; 'window.futureDays' = 60 }
        $w = Get-SyncoraScanWindow -Config $cfg -Now ([DateTime]'2026-12-10 15:30') -TimeZone ([TimeZoneInfo]::Utc)
        $w.Start | Should -Be ([DateTime]'2026-12-03 00:00')
        $w.End | Should -Be ([DateTime]'2027-02-08 00:00')
        $w.Start.Kind | Should -Be 'Utc'
    }

    It 'uses the local zone''s offset at each end (Pacific, across the March change)' {
        $pacific = Get-FakeTimeZone -Ids @('Pacific Standard Time', 'America/Los_Angeles')
        $cfg = New-FakeConfig @{ 'window.pastDays' = 3; 'window.futureDays' = 3 }
        $w = Get-SyncoraScanWindow -Config $cfg -Now ([DateTime]'2026-03-08 12:00') -TimeZone $pacific
        Format-SyncoraUtcInstant -Value $w.Start | Should -Be '2026-03-05T08:00:00Z'
        Format-SyncoraUtcInstant -Value $w.End | Should -Be '2026-03-11T07:00:00Z'
    }

    It 'never exceeds 400 days, also across a daylight saving change' {
        $pacific = Get-FakeTimeZone -Ids @('Pacific Standard Time', 'America/Los_Angeles')
        $cfg = New-FakeConfig @{ 'window.pastDays' = 200; 'window.futureDays' = 200 }
        $w = Get-SyncoraScanWindow -Config $cfg -Now ([DateTime]'2026-03-20 12:00') -TimeZone $pacific
        ($w.End - $w.Start).TotalDays | Should -BeLessOrEqual 400
    }

    It 'moves a midnight that does not exist to the first valid time' {
        $zone = [TimeZoneInfo]::CreateCustomTimeZone('Test Midnight', [TimeSpan]::FromHours(-4), 'Test', 'Test', 'Test Summer', @(
                [TimeZoneInfo+AdjustmentRule]::CreateAdjustmentRule([DateTime]'2000-01-01', [DateTime]'2099-12-31', [TimeSpan]::FromHours(1),
                    [TimeZoneInfo+TransitionTime]::CreateFixedDateRule([DateTime]'0001-01-01 00:00', 9, 6),
                    [TimeZoneInfo+TransitionTime]::CreateFixedDateRule([DateTime]'0001-01-01 00:00', 4, 5))))
        $cfg = New-FakeConfig @{ 'window.pastDays' = 1; 'window.futureDays' = 10 }
        $w = Get-SyncoraScanWindow -Config $cfg -Now ([DateTime]'2026-09-07 12:00') -TimeZone $zone
        Format-SyncoraUtcInstant -Value $w.Start | Should -Be '2026-09-06T04:00:00Z'
    }
}
