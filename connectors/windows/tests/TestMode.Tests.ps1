# Test mode (-Test, issue #23): the table and JSON outputs against golden
# files, the JSON against the contract's schema, -OutFile (UTF-8, no byte
# order mark), exit codes, logs with counts only, and network isolation.
#
# The golden files are built from the fake Outlook with invented events, a
# fixed clock and a fixed custom time zone (UTC-05:00, no daylight saving), so
# they are the same on every machine and culture. To regenerate them after a
# deliberate change: $env:SYNCORA_UPDATE_FIXTURES = '1', run the tests, review
# the diff of tests/fixtures/test-mode-*.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')
    . $EntryPoint

    $script:TableFixture = [IO.Path]::Combine($PSScriptRoot, 'fixtures', 'test-mode-table.txt')
    $script:JsonFixture = [IO.Path]::Combine($PSScriptRoot, 'fixtures', 'test-mode-snapshot.json')
    $script:Update = $env:SYNCORA_UPDATE_FIXTURES -eq '1'
    $script:Zone = [TimeZoneInfo]::CreateCustomTimeZone('Syncora Test Zone', [TimeSpan]::FromHours(-5), 'Syncora Test Zone', 'Syncora Test Zone')
    # Local wall clock of the run, in $script:Zone.
    $script:Now = [DateTime]'2026-03-09 12:00'

    function New-GoldenApplication {
        # Invented events over two calendars (the default and a store), one
        # filtered by category, one duplicate, one private, one all-day, one
        # with a long title and location (cut with "..."), a link in a location.
        $log = New-FakeLog
        $z = $script:Zone
        $main = @(
            (New-FakeAppointment -GlobalId 'GOLD-1' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-10 09:30' -End '2026-03-10 10:30' -Recurring -Subject 'Team planning' -Location 'Room 5 https://meet.example.test/abc' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-2' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-10 13:00' -End '2026-03-10 15:00' -BusyStatus 1 -Subject 'Quarterly budget review with the regional finance group and Product X leads' -Location 'Building B, floor 2, the large meeting room near the elevators' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-3' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-11 08:00' -End '2026-03-11 09:00' -Sensitivity 2 -Subject 'Private appointment' -Location 'Clinic' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-4' -UserZone $z -TimeZoneId 'Eastern Standard Time' -AllDay -Start '2026-03-12 00:00' -End '2026-03-14 00:00' -BusyStatus 3 -Subject 'Conference' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-5' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-13 14:00' -End '2026-03-13 16:00' -BusyStatus 4 -Subject 'Focus time' -Location 'Home office' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-6' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-13 18:00' -End '2026-03-13 19:00' -Categories 'Personal' -Subject 'Filtered out' -Log $log)
        )
        $shared = @(
            (New-FakeAppointment -GlobalId 'GOLD-1' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-10 09:30' -End '2026-03-10 10:30' -Recurring -Subject 'Team planning' -Location 'Room 5 https://meet.example.test/abc' -Log $log)
            (New-FakeAppointment -GlobalId 'GOLD-7' -UserZone $z -TimeZoneId 'Eastern Standard Time' -Start '2026-03-16 11:00' -End '2026-03-16 11:30' -BusyStatus 0 -Subject '' -Log $log)
        )
        $store = New-FakeStore -DisplayName 'Org Alpha shared' -Calendar (New-FakeFolder -Name 'Calendar' -Appointments $shared -Log $log)
        $ns = New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments $main -Log $log) -Stores @($store)
        return (New-FakeApplication -Namespace $ns)
    }

    function New-GoldenConfig {
        param([hashtable]$Set = @{})
        $values = @{
            'privacy.subject'           = 'send'
            'privacy.location'          = 'send'
            'filters.excludeCategories' = @('personal')
            'outlook.calendars'         = @('default', 'Org Alpha shared')
            'window.pastDays'           = 7
            'window.futureDays'         = 30
        }
        foreach ($k in $Set.Keys) { $values[$k] = $Set[$k] }
        return (New-FakeConfig $values)
    }

    function Invoke-GoldenPipeline {
        # The pipeline in test mode, in process, with the fixed clock and zone.
        param([string]$Format = 'Table', [string]$OutFile = $null, $Config = (New-GoldenConfig))
        $context = @{
            Mode             = 'test'
            Config           = $Config
            RunId            = [guid]::NewGuid().ToString()
            ConnectorVersion = '0.5.0'
            Format           = $Format
            OutFile          = $OutFile
            Output           = (New-Object System.Collections.Generic.List[string])
            Quiet            = $true
            Cmdlet           = $null
            Now              = $script:Now
            TimeZone         = $script:Zone
        }
        $result = Invoke-SyncoraPipeline -Context $context
        return @{ Result = $result; Context = $context; Text = (($context.Output.ToArray()) -join "`n") }
    }

    function Assert-Golden {
        param([string]$Path, [string]$Actual)
        if ($script:Update) { Write-SyncoraTestFile -Path $Path -Text ($Actual + "`n") }
        $expected = [IO.File]::ReadAllText($Path).Replace("`r`n", "`n").TrimEnd("`n")
        $Actual | Should -BeExactly $expected
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'Test mode output' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        Mock New-SyncoraOutlookApplication { New-GoldenApplication }
        $script:Culture = [Threading.Thread]::CurrentThread.CurrentCulture
    }

    AfterEach {
        [Threading.Thread]::CurrentThread.CurrentCulture = $script:Culture
    }

    It 'prints the table as the golden file, in any culture (<Culture>)' -TestCases @(
        @{ Culture = 'en-US' }
        @{ Culture = 'de-DE' }
        @{ Culture = 'ar-SA' }
    ) {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($Culture)
        $run = Invoke-GoldenPipeline -Format 'Table'
        $run.Result.ExitCode | Should -Be 0
        Assert-Golden -Path $script:TableFixture -Actual $run.Text
    }

    It 'keeps every table line within 119 columns, cutting long text with "..."' {
        $run = Invoke-GoldenPipeline -Format 'Table'
        foreach ($line in $run.Context.Output) { $line.Length | Should -BeLessOrEqual 119 }
        $run.Text | Should -Match 'Quarterly budget review\.\.\. '
    }

    It 'prints the exact snapshot body as the golden JSON, and nothing else' {
        $run = Invoke-GoldenPipeline -Format 'Json'
        $run.Result.ExitCode | Should -Be 0
        Assert-Golden -Path $script:JsonFixture -Actual $run.Text
        $run.Text | Should -BeExactly (ConvertTo-SyncoraSnapshotJson -Snapshot $run.Context.Snapshot -Pretty)
        @(Test-SyncoraSnapshot -Snapshot $run.Context.Snapshot) | Should -BeNullOrEmpty
        @($run.Context.Snapshot['events']).Count | Should -Be 6
        # Text, not ConvertFrom-Json: PowerShell 7 turns ISO strings into dates.
        $run.Text | Should -Match '"generatedAt": "2026-03-09T17:00:00Z"'
        $run.Text | Should -Match '"start": "2026-03-02T05:00:00Z"'
    }

    It 'the golden JSON passes the contract''s schema (Test-Json, PowerShell 7.4+)' {
        $json = [IO.File]::ReadAllText($script:JsonFixture)
        $json | Should -Not -BeNullOrEmpty
        if (-not $script:HasValidator) { Set-ItResult -Skipped -Because 'Test-Json with draft 2020-12 needs PowerShell 7.4+ and the repository checkout'; return }
        Test-WithSchema -Json $json | Should -BeTrue
    }

    It 'the golden JSON passes the contract''s schema (ajv)' {
        if (-not $script:HasAjv) { Set-ItResult -Skipped -Because 'node and the repository node_modules (ajv) are not installed'; return }
        Test-WithAjv -Json ([IO.File]::ReadAllText($script:JsonFixture)) | Should -BeTrue
    }

    It 'shows a withheld subject and location by default, and says what the server shows' {
        $run = Invoke-GoldenPipeline -Format 'Table' -Config (New-GoldenConfig @{ 'privacy.subject' = 'omit'; 'privacy.location' = 'omit' })
        $run.Text.Contains('Team planning') | Should -BeFalse
        $run.Text.Contains('Room 5') | Should -BeFalse
        $run.Text | Should -Match '\(withheld\)'
        $run.Text | Should -Match 'generic title'
    }

    It 'writes -OutFile as UTF-8 without a byte order mark, with the table, and says where (<Format>)' -TestCases @(
        @{ Format = 'Table' }
        @{ Format = 'Json' }
    ) {
        $path = [IO.Path]::Combine($TestDrive, ('out-' + $Format + '.json'))
        $run = Invoke-GoldenPipeline -Format $Format -OutFile $path
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be ([byte][char]'{')
        $text = [IO.File]::ReadAllText($path)
        $text.TrimEnd("`n") | Should -BeExactly ([IO.File]::ReadAllText($script:JsonFixture).Replace("`r`n", "`n").TrimEnd("`n"))
        if ($Format -eq 'Table') {
            $run.Text | Should -Match 'Summary'
            $run.Context.Output[$run.Context.Output.Count - 1] | Should -BeExactly ('Snapshot JSON written to ' + $path)
        }
        else {
            # Standard output holds the JSON only; the note goes to standard error.
            $run.Text | Should -BeExactly (ConvertTo-SyncoraSnapshotJson -Snapshot $run.Context.Snapshot -Pretty)
        }
    }

    It 'warns that window.fromServer is ignored, and uses pastDays/futureDays' {
        $run = Invoke-GoldenPipeline -Format 'Table'
        $run.Text | Should -Match 'window\.fromServer is ignored in test mode'
        $run.Text | Should -Match '2026-03-02 00:00 to 2026-04-08 00:00 local'
        $quiet = Invoke-GoldenPipeline -Format 'Table' -Config (New-GoldenConfig @{ 'window.fromServer' = $false })
        $quiet.Text | Should -Not -Match 'window\.fromServer'
    }

    It 'exits 8 for an incomplete snapshot, still printing, with the reason' {
        $run = Invoke-GoldenPipeline -Format 'Table' -Config (New-GoldenConfig @{ 'outlook.calendars' = @('default', 'Org Beta calendar') })
        $run.Result.ExitCode | Should -Be 8
        $run.Result.Code | Should -Be 'SNAPSHOT_INCOMPLETE'
        $run.Text | Should -Match 'Complete +no'
        $run.Text | Should -Match 'calendar #1 "Org Beta calendar" was not found in Outlook'
        $run.Text | Should -Match '#1 "Org Beta calendar": not found'

        $limited = Invoke-GoldenPipeline -Format 'Json' -Config (New-GoldenConfig @{ 'limits.maxEvents' = 2 })
        $limited.Result.ExitCode | Should -Be 8
        (ConvertFrom-Json -InputObject $limited.Text).complete | Should -BeFalse
        $table = Invoke-GoldenPipeline -Format 'Table' -Config (New-GoldenConfig @{ 'limits.maxEvents' = 2 })
        $table.Text | Should -Match 'limits\.maxEvents \(2\) was reached'
        $table.Text | Should -Match '#1 "Org Alpha shared": not read'
    }

    It 'a run through the entry point: exit 0, output lines, log with mode test and counts only' {
        $cfg = [ordered]@{ privacy = [ordered]@{ subject = 'send'; location = 'send' }; outlook = [ordered]@{ calendars = @('default', 'Org Alpha shared') } }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $out = New-Object System.Collections.Generic.List[string]
        Invoke-SyncoraMain -Test -Format Json -Quiet -NonInteractive -Output $out | Should -Be 0
        $json = ($out.ToArray() -join "`n")
        $json | Should -Match '^\{\n  "version": 1,'
        $json | Should -Match '"events": '
        { ConvertFrom-Json -InputObject $json } | Should -Not -Throw

        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        $printed = @($lines | Where-Object { $_.event -eq 'test.output' })
        $printed.Count | Should -Be 1
        $printed[0].mode | Should -Be 'test'
        $printed[0].format | Should -Be 'json'
        $printed[0].files | Should -Be 0
        @($lines | Where-Object { $_.event -eq 'run.end' })[0].mode | Should -Be 'test'
        $logText = (Get-SyncoraTestFileText -Directory $envInfo.Local) -join "`n"
        foreach ($content in @('Team planning', 'Room 5', 'Quarterly', 'Focus time')) { $logText.Contains($content) | Should -BeFalse }
    }

    It 'refuses an -OutFile whose folder does not exist (exit 2) before reading Outlook' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{}'
        $missing = [IO.Path]::Combine($TestDrive, 'no-such-folder', 'snapshot.json')
        Invoke-SyncoraMain -Test -OutFile $missing -Quiet -NonInteractive | Should -Be 2
        Should -Invoke New-SyncoraOutlookApplication -Times 0 -Exactly
    }
}

Describe 'Test mode in a new process (standard output and error)' {
    BeforeAll {
        # A wrapper that puts the fake Outlook in front of the real entry point
        # with aliases (an alias wins over a function, as Pester's mocks do),
        # then runs the entry point unchanged, top-level code included.
        $script:Wrapper = [IO.Path]::Combine($TestDrive, 'Invoke-WithFakeOutlook.ps1')
        $fake = [IO.Path]::Combine($PSScriptRoot, 'FakeOutlook.ps1')
        $text = @"
`$ErrorActionPreference = 'Stop'
. '$fake'
function New-ProcessFakeApplication {
    `$log = New-FakeLog
    `$day = [DateTime]::Today.AddDays(1)
    `$list = @(
        (New-FakeAppointment -GlobalId 'PROC-1' -UserZone ([TimeZoneInfo]::Local) -Start `$day.AddHours(9) -End `$day.AddHours(10) -Subject ('Caf' + [char]0xE9 + ' planning') -Location 'Room 5' -Log `$log)
        (New-FakeAppointment -GlobalId 'PROC-2' -UserZone ([TimeZoneInfo]::Local) -AllDay -Start `$day.AddDays(1) -End `$day.AddDays(2) -Subject 'Offsite' -Log `$log)
    )
    return (New-FakeApplication -Namespace (New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments `$list -Log `$log)))
}
function Get-FakeFalse { return `$false }
Set-Alias -Name New-SyncoraOutlookApplication -Value New-ProcessFakeApplication
Set-Alias -Name Test-SyncoraNewOutlookDefault -Value Get-FakeFalse
Set-Alias -Name Test-SyncoraNewOutlookInstalled -Value Get-FakeFalse
& '$EntryPoint' @args
exit `$LASTEXITCODE
"@
        Write-SyncoraTestFile -Path $script:Wrapper -Text $text
    }

    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        # The log mirror is on (console always), so standard error has lines to separate.
        $cfg = [ordered]@{ privacy = [ordered]@{ subject = 'send'; location = 'send' }; logging = [ordered]@{ console = 'always' } }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
    }

    It '-Format Json: standard output is the JSON body and nothing else; the log mirror is on standard error' {
        $result = Invoke-SyncoraTestProcess -Script $script:Wrapper -Arguments @('-Test', '-Format', 'Json')
        $result.ExitCode | Should -Be 0
        $out = $result.StdOut.Trim()
        $out | Should -Match '^\{'
        $out | Should -Match '\}$'
        { ConvertFrom-Json -InputObject $out } | Should -Not -Throw
        $out | Should -Match 'Caf\\u00e9 planning'
        $out.Contains('snapshot.built') | Should -BeFalse
        $result.StdErr | Should -Match 'snapshot\.built'
        $result.StdErr | Should -Match 'test\.output'
        # The logs hold counts only.
        ((Get-SyncoraTestFileText -Directory $envInfo.Local) -join "`n").Contains('planning') | Should -BeFalse
    }

    It '-OutFile with -Format Json: the note goes to standard error, the file is valid UTF-8 JSON without a BOM' {
        $path = [IO.Path]::Combine($TestDrive, 'process-snapshot.json')
        $result = Invoke-SyncoraTestProcess -Script $script:Wrapper -Arguments @('-Test', '-Format', 'Json', '-OutFile', $path)
        $result.ExitCode | Should -Be 0
        $result.StdOut.Contains('written to') | Should -BeFalse
        $result.StdErr.Contains('Snapshot JSON written to ' + $path) | Should -BeTrue
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be ([byte][char]'{')
        [IO.File]::ReadAllText($path).Trim() | Should -BeExactly $result.StdOut.Trim().Replace("`r`n", "`n")
    }

    It 'the -OutFile is accepted by syncora snapshot validate (when the CLI is built)' {
        $cli = [IO.Path]::GetFullPath([IO.Path]::Combine($ConnectorRoot, '..', '..', 'apps', 'cli', 'dist', 'cli.js'))
        if (-not [IO.File]::Exists($cli) -or $null -eq (Get-Command -Name node -ErrorAction SilentlyContinue)) { Set-ItResult -Skipped -Because 'node and the built CLI (apps/cli/dist) are not available'; return }
        $path = [IO.Path]::Combine($TestDrive, 'for-cli.json')
        (Invoke-SyncoraTestProcess -Script $script:Wrapper -Arguments @('-Test', '-OutFile', $path)).ExitCode | Should -Be 0
        $said = & node $cli snapshot validate $path 2>&1
        $LASTEXITCODE | Should -Be 0
        ($said -join ' ') | Should -Match 'Valid: 2 event'
    }

    It '-Format Table prints the table and the summary on standard output' {
        $result = Invoke-SyncoraTestProcess -Script $script:Wrapper -Arguments @('-Test')
        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Match 'Start +End +Title +Location +Availability +Private +Recurring'
        $result.StdOut | Should -Match 'Offsite'
        $result.StdOut | Should -Match 'Complete +yes'
    }
}

Describe 'Test mode never uses the token or the network' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        Mock New-SyncoraOutlookApplication { New-GoldenApplication }
        Mock Invoke-WebRequest { throw 'NETWORK' }
        Mock Invoke-RestMethod { throw 'NETWORK' }
        Mock New-Object { throw 'NETWORK' } -ParameterFilter { $TypeName -match 'Net\.(WebClient|Http\.HttpClient|WebRequest|Sockets)' }
        Mock Invoke-SyncoraSnapshotSend { $Result }
    }

    It 'makes no web call, creates no HTTP client and never reaches the send step (<Format>)' -TestCases @(
        @{ Format = 'Table' }
        @{ Format = 'Json' }
    ) {
        # No server URL, no sourceId and no credential.xml anywhere.
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{}'
        $out = New-Object System.Collections.Generic.List[string]
        $path = [IO.Path]::Combine($TestDrive, 'isolated.json')
        Invoke-SyncoraMain -Test -Format $Format -OutFile $path -Quiet -NonInteractive -Output $out | Should -Be 0
        $out.Count | Should -BeGreaterThan 0
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Should -Invoke New-Object -Times 0 -Exactly -ParameterFilter { $TypeName -match 'Net\.(WebClient|Http\.HttpClient|WebRequest|Sockets)' }
        Should -Invoke Invoke-SyncoraSnapshotSend -Times 0 -Exactly
        @(Get-ChildItem -Path $envInfo.Base -Recurse -File -Filter 'credential*') | Should -BeNullOrEmpty
    }

    It 'a sync run does reach the send step (the guard is what #25 calls)' {
        Mock Resolve-SyncoraToken { $null }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        Should -Invoke Invoke-SyncoraSnapshotSend -Times 1 -Exactly
    }

    It 'Assert-SyncoraNetworkAllowed throws NETWORK_IN_TEST_MODE in test mode, and not in sync mode' {
        $script:SyncoraNetworkDenied = $false
        { Assert-SyncoraNetworkAllowed -Context @{ Mode = 'sync' } } | Should -Not -Throw
        $err = $null
        try { Assert-SyncoraNetworkAllowed -Context @{ Mode = 'test' } } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
        (Get-SyncoraErrorInfo -ErrorRecord $err).ExitCode | Should -Be 1

        # -Test sets the run-wide flag, so a call without the context is refused too.
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{}'
        Invoke-SyncoraMain -Test -Quiet -NonInteractive -Output (New-Object System.Collections.Generic.List[string]) | Should -Be 0
        { Assert-SyncoraNetworkAllowed } | Should -Throw
        Invoke-SyncoraMain -ResetToken -Quiet -NonInteractive | Should -Be 0
        { Assert-SyncoraNetworkAllowed } | Should -Not -Throw
    }
}

Describe 'The send step' {
    It 'refuses to run in test mode' {
        $err = $null
        try { Invoke-SyncoraSnapshotSend -Context @{ Mode = 'test' } -Result @{} } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
    }
}

Describe 'The connector''s network surface' {
    It 'no file but lib/Api.ps1 names a web cmdlet or an HTTP type' {
        $found = New-Object System.Collections.ArrayList
        $files = @(Get-ChildItem -Path $ConnectorRoot -Recurse -File -Include '*.ps1' | Where-Object { $_.FullName -notmatch '[\\/]tests[\\/]' -and $_.Name -ne 'Api.ps1' })
        foreach ($f in $files) {
            $text = [IO.File]::ReadAllText($f.FullName)
            if ($text -match 'Invoke-WebRequest|Invoke-RestMethod|Net\.WebClient|HttpClient|Net\.WebRequest|Net\.Sockets') { [void]$found.Add($f.Name) }
        }
        $files.Count | Should -BeGreaterThan 5
        $found | Should -BeNullOrEmpty
    }
}
