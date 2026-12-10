# Privacy (VISION section 7, epic #18): a run over data holding a marker
# subject, location and token leaves no marker in any log or status file, nor
# in what the script prints.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')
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
        # 3: a headless run without a saved token stops before Outlook (Token.Tests.ps1).
        $result.ExitCode | Should -Be 3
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

    It 'a sync run that sends a marker subject: in the request body only (in process, <Name>)' -TestCases @(
        @{ Name = 'applied'; Answer = { @{ Status = 201; Headers = @{}; Body = (ConvertFrom-Json -InputObject '{"data":{"id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d","status":"applied","received":1,"added":1,"updated":0,"deleted":0,"unchanged":0,"pushJobId":null}}'); NetworkError = $null } }; Exit = 0 }
        @{ Name = 'refused, echoing the subject'; Answer = { @{ Status = 400; Headers = @{}; Body = (ConvertFrom-Json -InputObject '{"statusCode":400,"code":"INVALID_SNAPSHOT","message":"SUBJECT-MARKER-7f3a","issues":["events.0.subject: SUBJECT-MARKER-7f3a"]}'); NetworkError = $null } }; Exit = 6 }
        @{ Name = 'unreachable'; Answer = { @{ Status = 503; Headers = @{ 'retry-after' = '0' }; Body = (ConvertFrom-Json -InputObject '{"message":"SUBJECT-MARKER-7f3a"}'); NetworkError = $null } }; Exit = 5 }
    ) {
        $cfg = New-SyncoraTestConfig
        $cfg['window'] = [ordered]@{ fromServer = $false }
        $cfg['privacy'] = [ordered]@{ subject = 'send'; location = 'send' }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        Mock New-SyncoraOutlookApplication {
            $log = New-FakeLog
            $day = [DateTime]::Today.AddDays(1)
            $item = New-FakeAppointment -GlobalId 'M1' -UserZone ([TimeZoneInfo]::Local) -Start $day.AddHours(9) -End $day.AddHours(10) -Subject 'SUBJECT-MARKER-7f3a' -Location 'LOCATION-MARKER-9c2e' -Log $log
            New-FakeApplication -Namespace (New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments @($item) -Log $log))
        }
        Mock Resolve-SyncoraToken {
            $Context['Token'] = ConvertTo-SyncoraSecureString -Text 'pat_TOKENMARKER0000'
            $Context['Session'] = ConvertFrom-Json -InputObject '{"server":{"maxSnapshotEvents":3000}}'
            $null
        }
        $script:SentBodies = New-Object System.Collections.ArrayList
        $script:SentAuth = New-Object System.Collections.ArrayList
        $script:Reply = & $Answer
        Mock Invoke-SyncoraHttp {
            [void]$script:SentBodies.Add($Body)
            [void]$script:SentAuth.Add([string]$Headers['Authorization'])
            $script:Reply
        }
        Mock Wait-SyncoraRetry { }
        # Interactive, so the console mirror and the messages are printed too.
        Mock Test-SyncoraInteractive { $true }

        $out = New-Object System.IO.StringWriter
        $err = New-Object System.IO.StringWriter
        $savedOut = [Console]::Out
        $savedErr = [Console]::Error
        $streams = $null
        try {
            [Console]::SetOut($out)
            [Console]::SetError($err)
            $streams = Invoke-SyncoraMain -LogLevel debug *>&1
        }
        finally {
            [Console]::SetOut($savedOut)
            [Console]::SetError($savedErr)
        }
        $exit = @($streams | Where-Object { $_ -is [int] })[-1]
        $exit | Should -Be $Exit
        # Expected: the subject and location leave the machine in the request body ...
        $script:SentBodies.Count | Should -BeGreaterThan 0
        $script:SentBodies[0] | Should -Match 'SUBJECT-MARKER-7f3a'
        $script:SentBodies[0] | Should -Match 'LOCATION-MARKER-9c2e'
        $script:SentAuth[0] | Should -Be 'Bearer pat_TOKENMARKER0000'
        # ... and nowhere else.
        $err.ToString() | Should -Match 'snapshot\.'
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local) -Where 'the log and status files'
        Assert-NoMarker -Texts @($out.ToString(), $err.ToString(), (@($streams | ForEach-Object { [string]$_ }) -join "`n")) -Where 'the console output'
    }
}
