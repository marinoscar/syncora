# The entry point, end to end: each run is a new process of the same shell
# (Windows PowerShell 5.1 or PowerShell 7), as Task Scheduler starts it.
# Tests of the run's mechanics (log, status, configuration, mutex) use
# -ResetToken, which needs neither Outlook nor the server; -Test runs read
# Outlook, which these machines do not have (exit 4); a sync run without a
# saved token stops before Outlook (exit 3).

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function Get-RunLine {
        # The log lines of one run id.
        param([string]$Directory, [string]$RunId)
        return @(Get-SyncoraTestLogLine -Directory $Directory | Where-Object { $_.runId -eq $RunId })
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'A run (new process)' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'logs start and end with the run id and duration, and records status (exit 0)' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $result = Invoke-SyncoraTestProcess -Arguments @('-ResetToken')
        $result.ExitCode | Should -Be 0

        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        $start = @($lines | Where-Object { $_.event -eq 'run.start' })
        $end = @($lines | Where-Object { $_.event -eq 'run.end' })
        $start.Count | Should -Be 1
        $end.Count | Should -Be 1
        $start[0].runId | Should -Match '^[0-9a-f-]{36}$'
        $end[0].runId | Should -Be $start[0].runId
        $end[0].exitCode | Should -Be 0
        $end[0].code | Should -Be 'OK'
        $end[0].durationMs | Should -BeGreaterOrEqual 0
        $end[0].connectorVersion | Should -Be ([IO.File]::ReadAllText((Join-Path $ConnectorRoot 'VERSION')).Trim())

        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['runId'] | Should -Be $start[0].runId
        $status.lastRun['exitCode'] | Should -Be 0
        $status.lastSuccessAt | Should -Not -BeNullOrEmpty
    }

    It 'exits 2 for a missing configuration, still logging start and end and status' {
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 2
        $result.StdErr | Should -Match 'config\.example\.json'
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        @($lines | ForEach-Object { $_.event }) | Should -Be @('run.start', 'run.error', 'run.end')
        $lines[2].code | Should -Be 'CONFIG_MISSING'
        $lines[2].exitCode | Should -Be 2
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['exitCode'] | Should -Be 2
    }

    It 'exits 2 for an invalid configuration, naming the field and the file' {
        $cfg = New-SyncoraTestConfig
        $cfg['privacy'] = [ordered]@{ location = 'nowhere' }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 2
        $result.StdErr | Should -Match 'privacy\.location: expected one of "send", "omit"'
        $result.StdErr.Contains($envInfo.ConfigPath) | Should -BeTrue
    }

    It 'exits 2 when sourceId is the placeholder' {
        $cfg = New-SyncoraTestConfig
        $cfg['sourceId'] = '00000000-0000-0000-0000-000000000000'
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 2
        $result.StdErr | Should -Match 'sourceId: not configured'
    }

    It 'runs -Test without sourceId, up to reading Outlook (exit 4 without classic Outlook)' -Skip:$OutlookPresent {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{}'
        $result = Invoke-SyncoraTestProcess -Arguments @('-Test')
        $result.ExitCode | Should -Be 4
        $result.StdErr | Should -Match 'Outlook'
        $end = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'run.end' })
        $end[0].mode | Should -Be 'test'
        # NEW_OUTLOOK on a machine that has only New Outlook (olk.exe).
        $end[0].code | Should -BeIn @('OUTLOOK_NOT_INSTALLED', 'NEW_OUTLOOK')
    }

    It 'a headless sync run without a token exits 3 before reading Outlook, never prompting' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 3
        $result.StdErr | Should -Match '-SetToken'
        $result.StdErr | Should -Match 'https://syncora\.example\.test/settings/tokens'
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        @($lines | Where-Object { $_.event -eq 'outlook.unavailable' }) | Should -BeNullOrEmpty
        @($lines | Where-Object { $_.event -eq 'token.required' })[0].code | Should -Be 'TOKEN_REQUIRED'
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['exitCode'] | Should -Be 3
        $status.lastRun['code'] | Should -Be 'TOKEN_REQUIRED'
        $status.lastRun['state'] | Should -Be 'token_required'
    }

    It '-SetToken in a headless run exits 3 without prompting' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $result = Invoke-SyncoraTestProcess -Arguments @('-SetToken')
        $result.ExitCode | Should -Be 3
        $result.StdErr | Should -Match 'console'
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['state'] | Should -Be 'token_required'
    }

    It 'reads -ConfigPath and SYNCORA_CONFIG' {
        $other = [IO.Path]::Combine($envInfo.Base, 'other.json')
        Write-SyncoraTestConfig -Path $other -Config (New-SyncoraTestConfig)
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken', '-ConfigPath', $other)).ExitCode | Should -Be 0
        [Environment]::SetEnvironmentVariable('SYNCORA_CONFIG', $other)
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken')).ExitCode | Should -Be 0
    }

    It 'writes the log to logging.directory, at its level' {
        $dir = [IO.Path]::Combine($envInfo.Base, 'custom logs')
        $cfg = New-SyncoraTestConfig
        $cfg['logging'] = [ordered]@{ directory = $dir; level = 'debug' }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken')).ExitCode | Should -Be 0
        $events = @(Get-SyncoraTestLogLine -Directory $dir | ForEach-Object { $_.event })
        $events | Should -Contain 'run.start'
        $events | Should -Contain 'config.loaded'
        $events | Should -Contain 'run.end'
        [IO.Directory]::Exists($envInfo.LogDir) | Should -BeFalse
    }

    It '-LogLevel error keeps only start, end and errors' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken', '-LogLevel', 'error')).ExitCode | Should -Be 0
        @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | ForEach-Object { $_.event }) | Should -Be @('run.start', 'run.end')
    }

    It 'exits 2 for <Name>' -TestCases @(
        @{ Name = '-Test with -SetToken'; Arguments = @('-Test', '-SetToken') }
        @{ Name = '-Format without -Test'; Arguments = @('-Format', 'Json') }
        @{ Name = 'an unknown -Format'; Arguments = @('-Test', '-Format', 'Xml') }
        @{ Name = 'an unknown -LogLevel'; Arguments = @('-LogLevel', 'loud') }
    ) {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        (Invoke-SyncoraTestProcess -Arguments $Arguments).ExitCode | Should -Be 2
    }

    It 'deletes expired log files at the start of a run' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        [void][IO.Directory]::CreateDirectory($envInfo.LogDir)
        $old = [IO.Path]::Combine($envInfo.LogDir, 'connector-2025-01-01.jsonl')
        [IO.File]::WriteAllText($old, '{}')
        [IO.File]::SetLastWriteTimeUtc($old, [DateTime]::UtcNow.AddDays(-30))
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken')).ExitCode | Should -Be 0
        [IO.File]::Exists($old) | Should -BeFalse
    }

    It 'changes nothing but the log and status with -WhatIf' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        [void][IO.Directory]::CreateDirectory($envInfo.LogDir)
        $old = [IO.Path]::Combine($envInfo.LogDir, 'connector-2025-01-01.jsonl')
        [IO.File]::WriteAllText($old, '{}')
        [IO.File]::SetLastWriteTimeUtc($old, [DateTime]::UtcNow.AddDays(-30))
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken', '-WhatIf')).ExitCode | Should -Be 0
        [IO.File]::Exists($old) | Should -BeTrue
    }

    It 'prints nothing with -Quiet' {
        $result = Invoke-SyncoraTestProcess -Arguments @('-Quiet')
        $result.ExitCode | Should -Be 2
        $result.StdOut.Trim() | Should -BeNullOrEmpty
        $result.StdErr.Trim() | Should -BeNullOrEmpty
    }
}

Describe 'Single instance' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $ready = [IO.Path]::Combine($envInfo.Base, 'ready')
        $stop = [IO.Path]::Combine($envInfo.Base, 'stop')
    }

    It 'a second concurrent run exits 7 and logs it' {
        $holder = Start-SyncoraMutexHolder -ReadyFile $ready -StopFile $stop
        try {
            $result = Invoke-SyncoraTestProcess
        }
        finally {
            [IO.File]::WriteAllText($stop, 'stop')
            $null = $holder.WaitForExit(30000)
        }
        $result.ExitCode | Should -Be 7
        $result.StdErr | Should -Match 'in progress'
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        $busy = @($lines | Where-Object { $_.event -eq 'run.in_progress' })
        $busy.Count | Should -Be 1
        $busy[0].code | Should -Be 'RUN_IN_PROGRESS'
        $end = @($lines | Where-Object { $_.event -eq 'run.end' })
        $end[0].exitCode | Should -Be 7
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['exitCode'] | Should -Be 7

        # Released: the next run proceeds.
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken')).ExitCode | Should -Be 0
    }

    It 'takes over a mutex abandoned by a run that died' {
        $holder = Start-SyncoraMutexHolder -ReadyFile $ready -StopFile $stop -NoRelease
        [IO.File]::WriteAllText($stop, 'stop')
        $null = $holder.WaitForExit(30000)
        (Invoke-SyncoraTestProcess -Arguments @('-ResetToken')).ExitCode | Should -Be 0
    }
}

Describe 'Errors in the pipeline (in process)' {
    BeforeAll {
        . $EntryPoint
    }

    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
    }

    It 'maps a typed error to its exit code' {
        Mock Invoke-SyncoraPipeline { throw (New-SyncoraError -Code 'OUTLOOK_UNAVAILABLE' -Exit 4 -Message 'Outlook is not installed.') }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 4
        $end = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'run.end' })
        $end[0].code | Should -Be 'OUTLOOK_UNAVAILABLE'
        $end[0].exitCode | Should -Be 4
    }

    It 'maps any other exception to exit 1, logging only its type and HResult' {
        Mock Invoke-SyncoraPipeline { throw (New-Object System.IO.IOException 'disk is full') }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 1
        $error1 = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'run.error' })
        $error1[0].errorType | Should -Be 'System.IO.IOException'
        $error1[0].code | Should -Be 'UNEXPECTED'
        # ConvertFrom-Json gives [int] on 5.1 and [long] on 7: either is a number, never text
        ($error1[0].hresult -is [int] -or $error1[0].hresult -is [long]) | Should -BeTrue
        (Get-SyncoraTestFileText -Directory $envInfo.Local) -join "`n" | Should -Not -Match 'disk is full'
    }

    It 'returns the pipeline result and records its whitelisted status fields' {
        Mock Invoke-SyncoraPipeline { return @{ ExitCode = 8; Code = 'PARTIAL'; Status = @{ received = 3; complete = $false } } }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 8
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['exitCode'] | Should -Be 8
        $status.lastRun['received'] | Should -Be 3
        $status.lastRun['complete'] | Should -BeFalse
    }

    It 'passes the mode and configuration to the pipeline' {
        Mock Invoke-SyncoraPipeline { return @{ ExitCode = 0; Code = 'OK'; Status = @{} } } -ParameterFilter { $Context.Mode -eq 'test' -and $Context.Config['limits']['maxEvents'] -eq 3000 -and $Context.RunId }
        Invoke-SyncoraMain -Test -Quiet -NonInteractive | Should -Be 0
        Should -Invoke Invoke-SyncoraPipeline -Times 1 -Exactly
    }
}
