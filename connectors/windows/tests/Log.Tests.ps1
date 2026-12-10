BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function New-TestLogDirectory {
        $dir = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($dir)
        return $dir
    }
}

Describe 'Write-SyncoraLog' {
    BeforeEach {
        $runId = [guid]::NewGuid().ToString()
        $dir = New-TestLogDirectory
        Initialize-SyncoraLog -RunId $runId -ConnectorVersion '1.2.3' -Level 'info' -Interactive $false -Quiet
    }

    It 'writes one JSON line with the fixed fields to connector-YYYY-MM-DD.jsonl' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'run.start' -Data @{ mode = 'sync' }
        $today = [DateTime]::Now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        $file = [IO.Path]::Combine($dir, "connector-$today.jsonl")
        [IO.File]::Exists($file) | Should -BeTrue
        $lines = [IO.File]::ReadAllLines($file)
        $lines.Count | Should -Be 1
        $line = ConvertFrom-Json -InputObject $lines[0]
        $line.event | Should -Be 'run.start'
        $line.level | Should -Be 'info'
        $line.runId | Should -Be $runId
        $line.connectorVersion | Should -Be '1.2.3'
        $line.psVersion | Should -Be $PSVersionTable.PSVersion.ToString()
        $line.mode | Should -Be 'sync'
        # Raw text: PowerShell 7's ConvertFrom-Json turns the timestamp into a DateTime.
        $lines[0] | Should -Match '^\{"ts":"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z","level":"info","runId":"'
    }

    It 'writes UTF-8 without a byte order mark' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'run.start'
        $bytes = [IO.File]::ReadAllBytes([IO.Directory]::GetFiles($dir)[0])
        $bytes[0] | Should -Be ([byte][char]'{')
    }

    It 'keeps lines in memory until the directory is known, then writes them in order' {
        Write-SyncoraLog -Event 'run.start' -Always
        Write-SyncoraLog -Event 'config.loaded' -Level 'debug'
        Write-SyncoraLog -Event 'step.one'
        [IO.Directory]::GetFiles($dir).Count | Should -Be 0
        Initialize-SyncoraLogTarget -Directory $dir -Level 'info'
        $lines = @(Get-SyncoraTestLogLine -Directory $dir)
        @($lines | ForEach-Object { $_.event }) | Should -Be @('run.start', 'step.one')
    }

    It 'filters by level, but always writes -Always lines' {
        Initialize-SyncoraLogTarget -Directory $dir -Level 'error'
        Write-SyncoraLog -Event 'a.debug' -Level 'debug'
        Write-SyncoraLog -Event 'a.info' -Level 'info'
        Write-SyncoraLog -Event 'a.warn' -Level 'warn'
        Write-SyncoraLog -Event 'a.error' -Level 'error'
        Write-SyncoraLog -Event 'run.end' -Level 'info' -Always
        @(Get-SyncoraTestLogLine -Directory $dir | ForEach-Object { $_.event }) | Should -Be @('a.error', 'run.end')
    }

    It 'keeps whitelisted fields and counts dropped ones' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'snapshot.sent' -Data @{ received = 5; added = 1; complete = $true; httpStatus = 201; subject = 'x'; location = 'y'; body = 'z' }
        $line = @(Get-SyncoraTestLogLine -Directory $dir)[0]
        $line.received | Should -Be 5
        $line.added | Should -Be 1
        $line.complete | Should -BeTrue
        $line.httpStatus | Should -Be 201
        $line.droppedFields | Should -Be 3
        @($line.PSObject.Properties.Name) | Should -Not -Contain 'subject'
        @($line.PSObject.Properties.Name) | Should -Not -Contain 'location'
        @($line.PSObject.Properties.Name) | Should -Not -Contain 'body'
    }

    It 'keeps the Outlook reader''s counts (duplicates, invalid, issues, calendarIndex) as counts only' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'outlook.calendar' -Data @{ duplicates = 2; invalid = 0; issues = 3; calendarIndex = 1 }
        Write-SyncoraLog -Event 'outlook.calendar' -Data @{ duplicates = -1; invalid = 'x'; issues = 1.5; calendarIndex = 'Team calendar' }
        $lines = @(Get-SyncoraTestLogLine -Directory $dir)
        $lines[0].duplicates | Should -Be 2
        $lines[0].invalid | Should -Be 0
        $lines[0].issues | Should -Be 3
        $lines[0].calendarIndex | Should -Be 1
        foreach ($field in @('duplicates', 'invalid', 'issues', 'calendarIndex')) { $lines[1].$field | Should -Be '<redacted>' }
    }

    It 'keeps the token step''s words (state, windowSource) as lower-case words only' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'token.required' -Data @{ state = 'token_required'; windowSource = 'server' }
        Write-SyncoraLog -Event 'token.required' -Data @{ state = 'pat_TOKENMARKER0000'; windowSource = 'Server Window' }
        $lines = @(Get-SyncoraTestLogLine -Directory $dir)
        $lines[0].state | Should -Be 'token_required'
        $lines[0].windowSource | Should -Be 'server'
        $lines[1].state | Should -Be '<redacted>'
        $lines[1].windowSource | Should -Be '<redacted>'
    }

    It 'matches field names case-sensitively' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'x' -Data @{ Code = 'OK'; RECEIVED = 1 }
        $line = @(Get-SyncoraTestLogLine -Directory $dir)[0]
        $line.droppedFields | Should -Be 2
    }

    It 'does not let data replace a fixed field' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'x' -Data @{ runId = [guid]::NewGuid().ToString(); connectorVersion = '9.9.9' }
        $line = @(Get-SyncoraTestLogLine -Directory $dir)[0]
        $line.runId | Should -Be $runId
        $line.connectorVersion | Should -Be '1.2.3'
        $line.droppedFields | Should -Be 2
    }

    It 'redacts <Field> = <Value>' -TestCases @(
        @{ Field = 'received'; Value = 'five' }
        @{ Field = 'received'; Value = -1 }
        @{ Field = 'received'; Value = 1.5 }
        @{ Field = 'complete'; Value = 'true' }
        @{ Field = 'code'; Value = 'SUBJECT-MARKER-7f3a' }
        @{ Field = 'code'; Value = 'lower_case' }
        @{ Field = 'status'; Value = 'LOCATION-MARKER-9c2e' }
        @{ Field = 'mode'; Value = 'two words' }
        @{ Field = 'errorType'; Value = 'Exception: something happened' }
        @{ Field = 'sourceId'; Value = 'pat_TOKENMARKER0000' }
        @{ Field = 'idempotencyKey'; Value = 'not-a-guid' }
        @{ Field = 'windowStart'; Value = 'yesterday' }
        @{ Field = 'serverHost'; Value = 'https://syncora.example.test/path?x=1' }
        @{ Field = 'connectorVersion'; Value = 'a b' }
    ) {
        $safe = ConvertTo-SyncoraSafeRecord -Data @{ $Field = $Value }
        $safe[$Field] | Should -Be '<redacted>'
    }

    It 'accepts empty data' {
        (ConvertTo-SyncoraSafeRecord -Data @{}).Count | Should -Be 0
        $ErrorActionPreference = 'Stop'
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'x' -Data @{}
        @(Get-SyncoraTestLogLine -Directory $dir).Count | Should -Be 1
    }

    It 'redacts a list, an object or a script block' {
        $safe = ConvertTo-SyncoraSafeRecord -Data @{ events = @(1, 2); status = @{ a = 1 }; code = { 'x' } }
        $safe['events'] | Should -Be '<redacted>'
        $safe['status'] | Should -Be '<redacted>'
        $safe['code'] | Should -Be '<redacted>'
    }

    It 'keeps <Field> = <Value>' -TestCases @(
        @{ Field = 'code'; Value = 'RUN_IN_PROGRESS' }
        @{ Field = 'status'; Value = 'applied' }
        @{ Field = 'errorType'; Value = 'System.Net.WebException' }
        @{ Field = 'serverHost'; Value = 'syncora.example.test:8443' }
        @{ Field = 'sourceId'; Value = '3f2504e0-4f89-11d3-9a0c-0305e82c3301' }
        @{ Field = 'windowStart'; Value = '2026-12-03T00:00:00.000Z' }
        @{ Field = 'hresult'; Value = -2146233087 }
        @{ Field = 'daysToExpiry'; Value = -3 }
    ) {
        $safe = ConvertTo-SyncoraSafeRecord -Data @{ $Field = $Value }
        $safe[$Field] | Should -Be $Value
    }

    It 'formats DateTime values as UTC ISO 8601' {
        $safe = ConvertTo-SyncoraSafeRecord -Data @{ tokenExpiresAt = [DateTime]::SpecifyKind([DateTime]'2027-01-09 18:00:00', [DateTimeKind]::Utc) }
        $safe['tokenExpiresAt'] | Should -Be '2027-01-09T18:00:00.000Z'
    }

    It 'replaces an invalid event name' {
        Initialize-SyncoraLogTarget -Directory $dir
        Write-SyncoraLog -Event 'SUBJECT-MARKER-7f3a'
        @(Get-SyncoraTestLogLine -Directory $dir)[0].event | Should -Be 'invalid_event'
    }

    It 'never throws, even when the directory cannot be created' {
        $file = [IO.Path]::Combine($dir, 'a-file')
        [IO.File]::WriteAllText($file, 'x')
        { Initialize-SyncoraLogTarget -Directory ([IO.Path]::Combine($file, 'sub')) } | Should -Not -Throw
        { Write-SyncoraLog -Event 'x' -Data 'not a dictionary' } | Should -Not -Throw
        { Write-SyncoraLog -Event 'x' -Level 'loud' -Data @{ received = [double]::NaN } } | Should -Not -Throw
    }

    It 'never throws before it is initialised' {
        $saved = $script:SyncoraLogState
        $script:SyncoraLogState = $null
        try {
            { Write-SyncoraLog -Event 'x' } | Should -Not -Throw
            { Complete-SyncoraLog -DefaultDirectory $dir } | Should -Not -Throw
        }
        finally {
            $script:SyncoraLogState = $saved
        }
    }

    It 'Complete-SyncoraLog writes kept lines to the default directory' {
        Write-SyncoraLog -Event 'run.start' -Always
        Complete-SyncoraLog -DefaultDirectory $dir
        @(Get-SyncoraTestLogLine -Directory $dir)[0].event | Should -Be 'run.start'
    }
}

Describe 'Rotation' {
    It 'rolls to connector-DATE.1.jsonl, .2 ... when a file reaches the size limit' {
        $dir = New-TestLogDirectory
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Quiet
        Initialize-SyncoraLogTarget -Directory $dir -MaxFileBytes 1500
        for ($i = 0; $i -lt 40; $i++) { Write-SyncoraLog -Event 'tick' -Data @{ attempt = $i } }

        $today = [DateTime]::Now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        $files = @([IO.Directory]::GetFiles($dir) | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object)
        $files.Count | Should -BeGreaterThan 2
        $files | Should -Contain "connector-$today.jsonl"
        $files | Should -Contain "connector-$today.1.jsonl"
        $files | Should -Contain "connector-$today.2.jsonl"
        foreach ($f in [IO.Directory]::GetFiles($dir)) { (New-Object IO.FileInfo $f).Length | Should -BeLessOrEqual 1500 }
        $attempts = @(Get-SyncoraTestLogLine -Directory $dir | ForEach-Object { [int]$_.attempt } | Sort-Object)
        $attempts.Count | Should -Be 40
        $attempts[39] | Should -Be 39
    }

    It 'continues the last file of the day in a later run' {
        $dir = New-TestLogDirectory
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Quiet
        Initialize-SyncoraLogTarget -Directory $dir -MaxFileBytes 1500
        for ($i = 0; $i -lt 12; $i++) { Write-SyncoraLog -Event 'tick' -Data @{ attempt = $i } }
        $before = [IO.Directory]::GetFiles($dir).Count

        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Quiet
        Initialize-SyncoraLogTarget -Directory $dir -MaxFileBytes 1500
        Write-SyncoraLog -Event 'tick' -Data @{ attempt = 99 }
        $after = [IO.Directory]::GetFiles($dir).Count
        ($after - $before) | Should -BeLessOrEqual 1
        foreach ($f in [IO.Directory]::GetFiles($dir)) { (New-Object IO.FileInfo $f).Length | Should -BeLessOrEqual 1500 }
    }
}

Describe 'Retention' {
    It 'deletes connector log files older than retentionDays, and nothing else' {
        $dir = New-TestLogDirectory
        $old = [IO.Path]::Combine($dir, 'connector-2026-01-01.jsonl')
        $oldRolled = [IO.Path]::Combine($dir, 'connector-2026-01-01.3.jsonl')
        $recent = [IO.Path]::Combine($dir, 'connector-2026-12-01.jsonl')
        $other = [IO.Path]::Combine($dir, 'notes.txt')
        $lookalike = [IO.Path]::Combine($dir, 'connector-old.jsonl')
        foreach ($f in @($old, $oldRolled, $recent, $other, $lookalike)) { [IO.File]::WriteAllText($f, '{}') }
        $now = [DateTime]::UtcNow
        foreach ($f in @($old, $oldRolled, $other, $lookalike)) { [IO.File]::SetLastWriteTimeUtc($f, $now.AddDays(-20)) }
        [IO.File]::SetLastWriteTimeUtc($recent, $now.AddDays(-13))

        $deleted = Remove-SyncoraExpiredLog -Directory $dir -RetentionDays 14 -Now $now
        $deleted | Should -Be 2
        [IO.File]::Exists($old) | Should -BeFalse
        [IO.File]::Exists($oldRolled) | Should -BeFalse
        [IO.File]::Exists($recent) | Should -BeTrue
        [IO.File]::Exists($other) | Should -BeTrue
        [IO.File]::Exists($lookalike) | Should -BeTrue
    }

    It 'deletes nothing with -WhatIf' {
        $dir = New-TestLogDirectory
        $old = [IO.Path]::Combine($dir, 'connector-2026-01-01.jsonl')
        [IO.File]::WriteAllText($old, '{}')
        [IO.File]::SetLastWriteTimeUtc($old, [DateTime]::UtcNow.AddDays(-30))
        Remove-SyncoraExpiredLog -Directory $dir -RetentionDays 14 -WhatIf | Should -Be 0
        [IO.File]::Exists($old) | Should -BeTrue
    }

    It 'returns 0 for a missing directory' {
        Remove-SyncoraExpiredLog -Directory ([IO.Path]::Combine($TestDrive, 'missing')) -RetentionDays 1 | Should -Be 0
    }
}

Describe 'ConvertTo-SyncoraJson' {
    It 'produces ASCII JSON that round-trips' {
        $value = [ordered]@{ s = "quote "" backslash \ tab `t e-acute " + [char]0x00E9 + ' <tag> & '; n = 12; d = 1.25; b = $false; z = $null; list = @(1, 'two'); nested = [ordered]@{ ok = $true } }
        $json = ConvertTo-SyncoraJson -Value $value
        $json | Should -Match '^[\x20-\x7E]+$'
        $back = ConvertFrom-Json -InputObject $json
        $back.s | Should -Be $value.s
        $back.n | Should -Be 12
        $back.d | Should -Be 1.25
        $back.b | Should -BeFalse
        $back.z | Should -BeNullOrEmpty
        $back.list[1] | Should -Be 'two'
        $back.nested.ok | Should -BeTrue
    }

    It 'writes numbers with an invariant decimal point' {
        $saved = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
            ConvertTo-SyncoraJson -Value 1.5 | Should -Be '1.5'
        }
        finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $saved
        }
    }
}

Describe 'Test-SyncoraInteractive' {
    It 'is false with -NonInteractive' {
        Test-SyncoraInteractive -NonInteractive | Should -BeFalse
    }
}
