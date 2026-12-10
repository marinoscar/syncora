# Get-SyncoraStatus.ps1 and lib/StatusReport.ps1 (E02.8, #26): the last run
# with its code and meaning, the task's Last Run Result, the token's expiry,
# the last problems in the log, -Json and -History.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Install.ps1'))
    . ([IO.Path]::Combine($ConnectorRoot, 'lib', 'StatusReport.ps1'))
    $script:StatusScript = [IO.Path]::Combine($ConnectorRoot, 'Get-SyncoraStatus.ps1')

    function New-TestRun {
        param([int]$ExitCode = 0, [string]$Code = 'OK', [DateTime]$StartedAt = [DateTime]::UtcNow.AddMinutes(-5), [hashtable]$Extra = @{})
        $run = [ordered]@{
            runId            = [guid]::NewGuid().ToString()
            startedAt        = $StartedAt
            endedAt          = $StartedAt.AddSeconds(3)
            durationMs       = 3000
            mode             = 'sync'
            exitCode         = $ExitCode
            code             = $Code
            connectorVersion = '0.1.0'
            psVersion        = '5.1.22621.4391'
        }
        $next = Get-SyncoraNextStep -ExitCode $ExitCode -Code $Code
        if ($null -ne $next) { $run['nextStep'] = $next }
        foreach ($k in $Extra.Keys) { $run[$k] = $Extra[$k] }
        return $run
    }
}

Describe 'Get-SyncoraTaskResultText' {
    It 'explains connector exit codes 0-8' {
        Get-SyncoraTaskResultText -Result 0 | Should -Be 'Connector exit 0: Success (including test mode)'
        Get-SyncoraTaskResultText -Result 5 | Should -Be 'Connector exit 5: Server unreachable after retries (network, 5xx, 429)'
        Get-SyncoraTaskResultText -Result 3 | Should -Match '^Connector exit 3: Token'
    }

    It 'shows Task Scheduler and Windows codes in hex, signed or unsigned' {
        Get-SyncoraTaskResultText -Result 267009 | Should -Be 'Task Scheduler: the task is running now (0x00041301)'
        Get-SyncoraTaskResultText -Result 267011 | Should -Match 'has not run yet \(0x00041303\)'
        Get-SyncoraTaskResultText -Result 2147750687 | Should -Match 'already running.*\(0x8004131F\)$'
        Get-SyncoraTaskResultText -Result (-2147216609) | Should -Match 'already running.*\(0x8004131F\)$'
        Get-SyncoraTaskResultText -Result 2147946720 | Should -Match 'refused.*\(0x800710E0\)$'
        Get-SyncoraTaskResultText -Result 4294770688 | Should -Match 'script file was not found.*\(0xFFFD0000\)$'
    }

    It 'names an unknown code as a Windows or Task Scheduler code' {
        Get-SyncoraTaskResultText -Result 0x12345678 | Should -Be 'A Windows or Task Scheduler code, not the connector''s (0x12345678); search for it in Microsoft''s documentation.'
        Get-SyncoraTaskResultText -Result 9 | Should -Match '\(0x00000009\)'
    }
}

Describe 'Get-SyncoraNextStepText' {
    It 'explains every nextStep word Get-SyncoraNextStep returns' {
        foreach ($exit in 1..8) {
            foreach ($code in @('', 'NEW_OUTLOOK', 'SOURCE_NOT_FOUND', 'TOKEN_FORBIDDEN')) {
                $word = Get-SyncoraNextStep -ExitCode $exit -Code $code
                $script:SyncoraNextStepText.ContainsKey($word) | Should -BeTrue -Because $word
            }
        }
        Get-SyncoraNextStepText -NextStep 'check_network' | Should -Match 'network'
        Get-SyncoraNextStepText -NextStep '' | Should -BeNullOrEmpty
    }
}

Describe 'Get-SyncoraStatusReport' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Mock Get-SyncoraScheduledTaskInfo {
            return @{ Available = $true; Exists = $true; State = 'Ready'; LastRunTime = (New-Object DateTime 2026, 12, 10, 8, 0, 0); LastTaskResult = 5L; NextRunTime = (New-Object DateTime 2026, 12, 10, 9, 0, 0); Execute = 'C:\Windows\System32\conhost.exe'; Arguments = '--headless ...' }
        }
    }
    AfterEach {
        Restore-SyncoraTestEnvironment
    }

    It 'reports a failed run''s code, meaning and next step, and the task''s last result' {
        $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -ExitCode 0 -StartedAt ([DateTime]::UtcNow.AddHours(-2)))
        $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -ExitCode 5 -Code 'SERVER_UNREACHABLE' -Extra @{ events = 12; attempts = 4 })
        $report = Get-SyncoraStatusReport
        $report.lastRun['exitCode'] | Should -Be 5
        $report.lastRun['code'] | Should -Be 'SERVER_UNREACHABLE'
        $report.lastRun['meaning'] | Should -Be 'Server unreachable after retries (network, 5xx, 429)'
        $report.lastRun['nextStep'] | Should -Be 'check_network'
        $report.lastRun['nextStepText'] | Should -Match 'Check the network'
        $report.lastSuccessAt | Should -Not -BeNullOrEmpty
        $report.task.exists | Should -BeTrue
        $report.task.state | Should -Be 'Ready'
        $report.task.lastTaskResult | Should -Be 5
        $report.task.lastTaskResultHex | Should -Be '0x00000005'
        $report.task.lastTaskResultText | Should -Match '^Connector exit 5: Server unreachable'
        $report.task.nextRunTime | Should -Match '^2026-12-10T09:00:00'

        $text = (Format-SyncoraStatusReport -Report $report) -join "`n"
        $text | Should -Match 'Result\s+exit 5, SERVER_UNREACHABLE: Server unreachable after retries'
        $text | Should -Match 'Next step\s+Check the network'
        $text | Should -Match 'Task result\s+0x00000005 = Connector exit 5'
        $text | Should -Match 'Counts\s+events 12'
    }

    It 'shows a Windows result in hex with its meaning' {
        Mock Get-SyncoraScheduledTaskInfo { return @{ Available = $true; Exists = $true; State = 'Running'; LastRunTime = $null; LastTaskResult = 267009L; NextRunTime = $null; Execute = 'x'; Arguments = 'y' } }
        $text = (Format-SyncoraStatusReport -Report (Get-SyncoraStatusReport)) -join "`n"
        $text | Should -Match 'Task result\s+0x00041301 = Task Scheduler: the task is running now'
        $text | Should -Match 'Last run\s+none recorded yet'
    }

    It 'reports the token''s expiry from the newest run that knew it, and a needed token' {
        $expires = [DateTime]::UtcNow.AddDays(10).AddHours(1)
        Write-SyncoraTestFile -Path (Get-SyncoraCredentialPath) -Text '<saved/>'
        $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -Extra @{ tokenExpiresAt = $expires; daysToExpiry = 30 })
        $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -ExitCode 3 -Code 'TOKEN_REJECTED' -Extra @{ state = 'token_required' })
        $report = Get-SyncoraStatusReport
        $report.token.saved | Should -BeTrue
        $report.token.required | Should -BeTrue
        $report.token.expiresAt | Should -Be (Format-SyncoraTimestamp -Value $expires)
        $report.token.daysToExpiry | Should -Be 10
        $report.lastRun['nextStep'] | Should -Be 'run_set_token'
        ((Format-SyncoraStatusReport -Report $report) -join "`n") | Should -Match 'Token\s+saved, expires .* \(10 day\(s\)\); the last run needed a new token'
    }

    It 'lists the last 5 warn and error lines with ts, level, event and code only' {
        $lines = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt 8; $i++) {
            $lines.Add(('{{"ts":"2026-12-10T08:0{0}:00.000Z","level":"error","runId":"{1}","event":"snapshot.unreachable","code":"SERVER_UNREACHABLE","serverHost":"syncora.example.test","attempts":{0}}}' -f $i, [guid]::NewGuid()))
            $lines.Add(('{{"ts":"2026-12-10T08:0{0}:30.000Z","level":"info","event":"run.end","code":"OK"}}' -f $i))
        }
        $lines.Add('{"ts":"2026-12-10T08:09:00.000Z","level":"warn","event":"token.expiring","code":"SUBJECT-MARKER-7f3a"}')
        $lines.Add('not json')
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($envInfo.LogDir, 'connector-2026-12-10.jsonl')) -Text (($lines -join "`n") + "`n")
        $problems = @((Get-SyncoraStatusReport).recentProblems)
        $problems.Count | Should -Be 5
        $problems[0].level | Should -Be 'warn'
        $problems[0].event | Should -Be 'token.expiring'
        $problems[0].code | Should -BeNullOrEmpty
        $problems[1].ts | Should -Be '2026-12-10T08:07:00.000Z'
        $problems[1].code | Should -Be 'SERVER_UNREACHABLE'
        @($problems[1].Keys) | Should -Be @('ts', 'level', 'event', 'code')
    }

    It 'reads the installed version through current' {
        $version = [IO.Path]::Combine($envInfo.Local, 'Syncora', 'Connector', '0.4.2')
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($version, 'VERSION')) -Text '0.4.2'
        New-SyncoraJunction -Path (Get-SyncoraCurrentPath) -Target $version
        $report = Get-SyncoraStatusReport
        $report.installedVersion | Should -Be '0.4.2'
        $report.installPath | Should -Be ([IO.Path]::GetFullPath($version))
    }

    It 'adds the last 20 runs with -History' {
        for ($i = 0; $i -lt 22; $i++) { $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -ExitCode ($i % 2) -Code (@('OK', 'UNEXPECTED')[$i % 2])) }
        $report = Get-SyncoraStatusReport -History
        @($report.history).Count | Should -Be 20
        $report.history[0]['exitCode'] | Should -Be 1
        (Get-SyncoraStatusReport).Contains('history') | Should -BeFalse
        ((Format-SyncoraStatusReport -Report $report) -join "`n") | Should -Match 'Last 20 run\(s\), newest first'
    }

    It 'says what is missing on a machine with nothing installed' {
        Mock Get-SyncoraScheduledTaskInfo { return @{ Available = $true; Exists = $false } }
        $report = Get-SyncoraStatusReport
        $report.installedVersion | Should -BeNullOrEmpty
        $report.lastRun | Should -BeNullOrEmpty
        $report.configExists | Should -BeFalse
        $text = (Format-SyncoraStatusReport -Report $report) -join "`n"
        $text | Should -Match 'Installed\s+\(not installed\)'
        $text | Should -Match 'is not registered'
        $text | Should -Match 'Token\s+not saved'
    }
}

Describe 'Get-SyncoraStatus.ps1' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $null = Write-SyncoraStatus -Path $envInfo.StatusPath -Run (New-TestRun -ExitCode 6 -Code 'SOURCE_NOT_FOUND' -Extra @{ httpStatus = 404; serverCode = 'NOT_FOUND' })
    }
    AfterEach {
        Restore-SyncoraTestEnvironment
    }

    It '-Json prints one object that parses' {
        $result = Invoke-SyncoraTestProcess -Script $StatusScript -Arguments @('-Json', '-History')
        $result.ExitCode | Should -Be 0
        $parsed = ConvertFrom-Json -InputObject $result.StdOut
        $parsed.lastRun.exitCode | Should -Be 6
        $parsed.lastRun.code | Should -Be 'SOURCE_NOT_FOUND'
        $parsed.lastRun.meaning | Should -Match '^Refused by the server'
        $parsed.lastRun.nextStep | Should -Be 'check_config'
        $parsed.configPath | Should -Be $envInfo.ConfigPath
        $parsed.configValid | Should -BeTrue
        @($parsed.history).Count | Should -Be 1
        $parsed.task.name | Should -Be '\Syncora\Connector Sync'
    }

    It 'prints the text report' {
        $result = Invoke-SyncoraTestProcess -Script $StatusScript
        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Match 'exit 6, SOURCE_NOT_FOUND: Refused by the server'
        $result.StdOut | Should -Match 'Next step\s+Check config\.json'
    }
}
