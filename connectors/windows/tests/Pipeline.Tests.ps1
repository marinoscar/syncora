# The pipeline in sync and test modes (issue #22), in process, over the fake
# Outlook: it reads, applies the policy, builds and validates the snapshot,
# logs counts only, and exits 0, 8 (incomplete) or 4 (Outlook unavailable).

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')
    . $EntryPoint

    function New-FakeOutlookWithMarker {
        # Three events from tomorrow on, in this machine's zone, holding the
        # privacy markers; one is filtered by category.
        $log = New-FakeLog
        $zone = [TimeZoneInfo]::Local
        $day = [DateTime]::Today.AddDays(1)
        $list = @(
            (New-FakeAppointment -GlobalId 'P1' -UserZone $zone -Start $day.AddHours(9) -End $day.AddHours(10) -Subject 'SUBJECT-MARKER-7f3a' -Location 'LOCATION-MARKER-9c2e' -Log $log)
            (New-FakeAppointment -GlobalId 'P2' -UserZone $zone -AllDay -Start $day.AddDays(1) -End $day.AddDays(2) -Subject 'SUBJECT-MARKER-7f3a all day' -Log $log)
            (New-FakeAppointment -GlobalId 'P3' -UserZone $zone -Start $day.AddHours(13) -End $day.AddHours(14) -Categories 'Personal' -Subject 'SUBJECT-MARKER-7f3a filtered' -Log $log)
        )
        $ns = New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments $list -Log $log)
        return (New-FakeApplication -Namespace $ns)
    }

    function Write-PipelineConfig {
        param($EnvInfo, [hashtable]$Extra = @{})
        $cfg = New-SyncoraTestConfig
        $cfg['privacy'] = [ordered]@{ subject = 'send'; location = 'send' }
        $cfg['filters'] = [ordered]@{ excludeCategories = @('personal') }
        foreach ($k in $Extra.Keys) { $cfg[$k] = $Extra[$k] }
        Write-SyncoraTestConfig -Path $EnvInfo.ConfigPath -Config $cfg
    }

    function Assert-NoMarker {
        param([string[]]$Texts)
        $joined = $Texts -join "`n"
        foreach ($marker in $PrivacyMarkers) { $joined.Contains($marker) | Should -BeFalse -Because ('no {0} in logs or status' -f $marker) }
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'sync and test modes over a (fake) Outlook' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        $script:FakeApp = New-FakeOutlookWithMarker
        Mock New-SyncoraOutlookApplication { $script:FakeApp }
        # The token step (Token.Tests.ps1) passes: a valid token, no session window.
        Mock Resolve-SyncoraToken { $null }
        # Sending is Send.Tests.ps1's subject: here it passes the build's result through.
        Mock Invoke-SyncoraSnapshotSend { $Result }
    }

    It 'builds a complete snapshot: exit 0, counts in the log and status, no content (<Mode>)' -TestCases @(
        @{ Mode = 'sync'; Test = $false }
        @{ Mode = 'test'; Test = $true }
    ) {
        Write-PipelineConfig -EnvInfo $envInfo
        Invoke-SyncoraMain -Test:$Test -Quiet -NonInteractive | Should -Be 0

        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        $built = @($lines | Where-Object { $_.event -eq 'snapshot.built' })
        $built.Count | Should -Be 1
        $built[0].events | Should -Be 2
        $built[0].filtered | Should -Be 1
        $built[0].calendars | Should -Be 1
        $built[0].complete | Should -BeTrue
        $built[0].windowStart | Should -Not -BeNullOrEmpty
        @($lines | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be 'OK'

        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['events'] | Should -Be 2
        $status.lastRun['filtered'] | Should -Be 1
        $status.lastRun['complete'] | Should -BeTrue
        $status.lastRun['mode'] | Should -Be $Mode

        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local)
    }

    It 'stores the validated snapshot on the context, over the configured window' {
        $config = New-FakeConfig @{ 'privacy.subject' = 'send'; 'filters.excludeCategories' = @('personal') }
        $context = @{ Mode = 'test'; Config = $config; RunId = [guid]::NewGuid().ToString(); ConnectorVersion = '0.3.0' }
        $result = Invoke-SyncoraPipeline -Context $context
        $result.ExitCode | Should -Be 0
        $snapshot = $context.Snapshot
        $snapshot | Should -Not -BeNullOrEmpty
        @(Test-SyncoraSnapshot -Snapshot $snapshot) | Should -BeNullOrEmpty
        $snapshot['complete'] | Should -BeTrue
        @($snapshot['events']).Count | Should -Be 2
        $snapshot['events'][0]['subject'] | Should -Be 'SUBJECT-MARKER-7f3a'
        $snapshot['events'][0].Contains('location') | Should -BeFalse
        $window = Get-SyncoraScanWindow -Config $config
        $snapshot['window']['start'] | Should -Be (Format-SyncoraUtcInstant -Value $window.Start)
        $snapshot['window']['end'] | Should -Be (Format-SyncoraUtcInstant -Value $window.End)
        $snapshot['client']['version'] | Should -Be '0.3.0'
    }

    It 'exits 8 (SNAPSHOT_INCOMPLETE) when a calendar is not found' {
        Write-PipelineConfig -EnvInfo $envInfo -Extra @{ outlook = [ordered]@{ calendars = @('default', 'SUBJECT-MARKER-7f3a') } }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 8
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        $missing = @($lines | Where-Object { $_.event -eq 'outlook.calendar' })
        $missing[0].code | Should -Be 'CALENDAR_NOT_FOUND'
        $missing[0].calendarIndex | Should -Be 1
        @($lines | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be 'SNAPSHOT_INCOMPLETE'
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['complete'] | Should -BeFalse
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local)
    }

    It 'exits 8 when limits.maxEvents is passed' {
        Write-PipelineConfig -EnvInfo $envInfo -Extra @{ limits = [ordered]@{ maxEvents = 1 } }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 8
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['events'] | Should -Be 1
    }

    It 'exits 4 with code <Code>' -TestCases @(
        @{ Code = 'NEW_OUTLOOK'; Setup = { Mock Test-SyncoraNewOutlookDefault { $true } } }
        @{ Code = 'OUTLOOK_NOT_INSTALLED'; Setup = { Mock New-SyncoraOutlookApplication { $null } } }
        @{ Code = 'NO_PROFILE'; Setup = { $script:FakeApp = New-FakeApplication -Namespace (New-FakeNamespace -ThrowOnLogon) } }
        @{ Code = 'COM_ERROR'; Setup = { Mock New-SyncoraOutlookApplication { throw (New-Object System.Runtime.InteropServices.COMException 'SUBJECT-MARKER-7f3a', -2147023170) } } }
    ) {
        . $Setup
        Write-PipelineConfig -EnvInfo $envInfo
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 4
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        @($lines | Where-Object { $_.event -eq 'outlook.unavailable' })[0].code | Should -Be $Code
        $end = @($lines | Where-Object { $_.event -eq 'run.end' })[0]
        $end.code | Should -Be $Code
        $end.exitCode | Should -Be 4
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.Local)
    }

    It 'exits 1 (SNAPSHOT_INVALID) when the built snapshot fails the contract' {
        Mock Test-SyncoraSnapshot { 'events.0.start: start must be an ISO date-time with offset' }
        Write-PipelineConfig -EnvInfo $envInfo
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 1
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
        @($lines | Where-Object { $_.event -eq 'snapshot.invalid' })[0].issues | Should -Be 1
        @($lines | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be 'SNAPSHOT_INVALID'
    }

    It 'set_token and reset_token never read Outlook' {
        Write-PipelineConfig -EnvInfo $envInfo
        Invoke-SyncoraMain -ResetToken -Quiet -NonInteractive | Should -Be 0
        Invoke-SyncoraMain -SetToken -Quiet -NonInteractive | Should -Be 3
        Should -Invoke New-SyncoraOutlookApplication -Times 0 -Exactly
    }

    It 'resolves the token before reading Outlook, and stops there without one (exit 3)' {
        Mock Resolve-SyncoraToken { @{ ExitCode = 3; Code = 'TOKEN_REQUIRED'; Status = @{ state = 'token_required' } } }
        Write-PipelineConfig -EnvInfo $envInfo
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 3
        Should -Invoke New-SyncoraOutlookApplication -Times 0 -Exactly
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['state'] | Should -Be 'token_required'
    }
}
