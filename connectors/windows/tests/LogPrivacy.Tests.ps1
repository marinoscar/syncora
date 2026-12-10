# Privacy (VISION section 7, epic #18): a run over data holding a marker
# subject, location and token leaves no marker in any log or status file, nor
# in what the script prints.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . $EntryPoint

    function Assert-NoMarker {
        param([string[]]$Texts, [string]$Where)
        $joined = $Texts -join "`n"
        foreach ($marker in $PrivacyMarkers) {
            $joined.Contains($marker) | Should -BeFalse -Because ("{0} must not contain {1}" -f $Where, $marker)
        }
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'No content in logs or status' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'a run whose pipeline logs, reports and throws marker content (in process)' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Mock Invoke-SyncoraPipeline {
            # Content offered under field names that are not whitelisted ...
            Write-SyncoraLog -Event 'outlook.read' -Data @{ subject = 'SUBJECT-MARKER-7f3a'; location = 'LOCATION-MARKER-9c2e'; token = 'pat_TOKENMARKER0000'; body = 'SUBJECT-MARKER-7f3a'; events = 2 }
            # ... under whitelisted names, with values of the wrong kind ...
            Write-SyncoraLog -Event 'outlook.read' -Level 'error' -Data @{ code = 'SUBJECT-MARKER-7f3a'; status = 'LOCATION-MARKER-9c2e'; errorType = 'pat_TOKENMARKER0000 failed'; serverHost = 'https://x.test/?t=pat_TOKENMARKER0000'; idempotencyKey = 'SUBJECT-MARKER-7f3a' }
            # ... as an event name ...
            Write-SyncoraLog -Event 'LOCATION-MARKER-9c2e'
            # ... and in an exception message.
            throw (New-Object System.InvalidOperationException 'SUBJECT-MARKER-7f3a at LOCATION-MARKER-9c2e with pat_TOKENMARKER0000')
        }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 1

        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        @($lines | Where-Object { $_.event -eq 'run.end' }).Count | Should -Be 1
        @($lines | Where-Object { $_.event -eq 'outlook.read' })[0].events | Should -Be 2
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
    }

    It 'a pipeline returning marker status fields (in process)' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Mock Invoke-SyncoraPipeline { return @{ ExitCode = 0; Code = 'OK'; Status = @{ subject = 'SUBJECT-MARKER-7f3a'; code = 'pat_TOKENMARKER0000'; received = 1; windowStart = 'LOCATION-MARKER-9c2e' } } }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['received'] | Should -Be 1
    }

    It 'a valid configuration holding marker filters and calendar names (new process)' {
        $cfg = New-SyncoraTestConfig
        $cfg['outlook'] = [ordered]@{ calendars = @('SUBJECT-MARKER-7f3a') }
        $cfg['filters'] = [ordered]@{ excludeCategories = @('LOCATION-MARKER-9c2e'); excludeSubjectPatterns = @('pat_TOKENMARKER0000') }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $result = Invoke-SyncoraTestProcess -Arguments @('-LogLevel', 'debug')
        # 4 without classic Outlook; 8 with it (the marker calendar is not found).
        $result.ExitCode | Should -BeIn @(4, 8)
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
        Assert-NoMarker -Texts @($result.StdOut, $result.StdErr) -Where 'the console output'
    }

    It 'an invalid configuration holding marker values and keys (new process)' {
        $cfg = New-SyncoraTestConfig
        $cfg['privacy'] = [ordered]@{ location = 'LOCATION-MARKER-9c2e'; subject = 'SUBJECT-MARKER-7f3a' }
        $cfg['filters'] = [ordered]@{ excludeSubjectPatterns = @('(SUBJECT-MARKER-7f3a') }
        $cfg['token'] = [ordered]@{ value = 'pat_TOKENMARKER0000' }
        $cfg['pat_TOKENMARKER0000'] = $true
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        [Environment]::SetEnvironmentVariable('SYNCORA_SERVER_URL', 'https://LOCATION-MARKER-9c2e.example.test/?token=pat_TOKENMARKER0000')
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 2
        $result.StdErr | Should -Match 'privacy\.location'
        $result.StdErr | Should -Match 'SYNCORA_SERVER_URL'
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
        Assert-NoMarker -Texts @($result.StdOut, $result.StdErr) -Where 'the console output'
    }

    It 'a configuration file that is not JSON, holding a marker (new process)' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "privacy": { "location": SUBJECT-MARKER-7f3a } }'
        $result = Invoke-SyncoraTestProcess
        $result.ExitCode | Should -Be 2
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
        Assert-NoMarker -Texts @($result.StdOut, $result.StdErr) -Where 'the console output'
    }
}
