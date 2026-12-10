# Sending the snapshot (issue #25): the request, the Idempotency-Key, the
# retries (backoff, Retry-After), the cap at maxSnapshotEvents, the exit codes
# 0/3/5/6/8, what is logged and what status.json keeps.
#
# A fake HTTP layer replaces Invoke-SyncoraHttp and Wait-SyncoraRetry records
# the waits instead of sleeping. The last Describe drives the real HTTP layer
# against the loopback test server (tests/TestHelpers.ps1).

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')
    . $EntryPoint

    $script:SourceId = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
    $script:SnapshotPath = '/api/sources/' + $script:SourceId + '/snapshots'
    $script:SnapshotRunId = 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d'
    $script:PushJobId = '6f1c2b9e-3d4a-4e5f-8a7b-9c0d1e2f3a4b'
    $script:TokenText = 'pat_TOKENMARKER0000good'

    function New-SendSnapshot {
        param([int]$Events = 2, [bool]$Complete = $true, [string]$Subject = $null)
        $list = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $Events; $i++) {
            $start = (New-Object DateTime 2026, 12, 14, 9, 0, 0, ([DateTimeKind]::Utc)).AddHours($i)
            [void]$list.Add((New-SyncoraSnapshotEvent -Id ('evt-{0:d4}' -f $i) -Start (Format-SyncoraUtcInstant -Value $start) -End (Format-SyncoraUtcInstant -Value $start.AddMinutes(30)) -Subject $Subject))
        }
        return (New-SyncoraSnapshot -Events $list.ToArray() -WindowStart '2026-12-03T00:00:00Z' -WindowEnd '2027-02-09T00:00:00Z' -Complete $Complete -ConnectorVersion '0.1.0' -GeneratedAt (New-Object DateTime 2026, 12, 10, 15, 0, 0, ([DateTimeKind]::Utc)))
    }

    function New-SendContext {
        param([int]$Events = 2, [bool]$Complete = $true, [int]$Retries = 3, $MaxSnapshotEvents = 3000, [bool]$Interactive = $false, [string]$Url = 'https://syncora.example.test', [string]$Subject = $null)
        $config = New-FakeConfig @{ 'server.url' = $Url; 'sourceId' = $script:SourceId; 'server.retries' = $Retries; 'server.timeoutSeconds' = 30 }
        $session = ConvertFrom-Json -InputObject ('{"server":{"version":"0.2.0","maxSnapshotEvents":' + $MaxSnapshotEvents + ',"maxWindowDays":400,"snapshotVersion":1}}')
        return @{
            Mode             = 'sync'
            Config           = $config
            RunId            = [guid]::NewGuid().ToString()
            ConnectorVersion = '0.1.0'
            Interactive      = $Interactive
            NonInteractive   = (-not $Interactive)
            Quiet            = $true
            Cmdlet           = $null
            Token            = (ConvertTo-SyncoraSecureString -Text $script:TokenText)
            Session          = $session
            Snapshot         = (New-SendSnapshot -Events $Events -Complete $Complete -Subject $Subject)
        }
    }

    function New-BuildResult {
        param([bool]$Complete = $true, [int]$Events = 2)
        if ($Complete) { return @{ ExitCode = 0; Code = 'OK'; Status = @{ events = $Events; complete = $true } } }
        return @{ ExitCode = 8; Code = 'SNAPSHOT_INCOMPLETE'; Status = @{ events = $Events; complete = $false } }
    }

    function New-Accepted {
        param([string]$Status = 'applied', [int]$Received = 2, [int]$Added = 2, [int]$Updated = 0, [int]$Deleted = 0, [int]$Unchanged = 0, [AllowNull()][string]$PushJobId = $script:PushJobId, [switch]$NoPushJobId)
        $push = 'null'
        if ($PushJobId) { $push = '"' + $PushJobId + '"' }
        $pushPart = ',"pushJobId":' + $push
        if ($NoPushJobId) { $pushPart = '' }
        $json = '{"data":{"id":"' + $script:SnapshotRunId + '","sourceId":"' + $script:SourceId + '","status":"' + $Status + '","complete":true,' +
        '"windowStart":"2026-12-03T00:00:00.000Z","windowEnd":"2027-02-09T00:00:00.000Z","received":' + $Received + ',"added":' + $Added +
        ',"updated":' + $Updated + ',"deleted":' + $Deleted + ',"unchanged":' + $Unchanged +
        ',"clientName":"SyncoraConnector","clientVersion":"0.1.0","errorCode":null,"createdAt":"2026-12-10T15:00:01.000Z"' + $pushPart + '}}'
        return @{ Status = 201; Headers = @{}; Body = (ConvertFrom-Json -InputObject $json); NetworkError = $null }
    }

    function New-HttpStatus {
        param([int]$Status, [hashtable]$Headers = @{}, [string]$Json = $null)
        $body = $null
        if ($Json) { $body = ConvertFrom-Json -InputObject $Json }
        return @{ Status = $Status; Headers = $Headers; Body = $body; NetworkError = $null }
    }

    function New-NetworkFailure {
        param([string]$Code = 'NETWORK_CONNECT')
        return @{ Status = 0; Headers = @{}; Body = $null; NetworkError = $Code }
    }

    function Reset-SendServer {
        # The fake server answers these, in order; the last one repeats.
        param([object[]]$Responses)
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Waits = New-Object System.Collections.ArrayList
        $script:Answers = New-Object System.Collections.Queue
        foreach ($r in $Responses) { $script:Answers.Enqueue($r) }
    }

    function Get-SendLine {
        param([string]$Name)
        return @(Get-SyncoraTestLogLine -Directory $script:LogDir | Where-Object { $_.event -eq $Name })
    }

    function Assert-NoMarker {
        param([string[]]$Texts, [string]$Where)
        $joined = $Texts -join "`n"
        foreach ($marker in $PrivacyMarkers) {
            $joined.Contains($marker) | Should -BeFalse -Because ('{0} must not contain {1}' -f $Where, $marker)
        }
    }

    $script:SyncoraNetworkDenied = $false
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'Invoke-SyncoraSnapshotSend (fake HTTP layer)' {
    BeforeEach {
        $script:SyncoraNetworkDenied = $false
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        $script:LogDir = $envInfo.LogDir
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Level debug
        Initialize-SyncoraLogTarget -Directory $envInfo.LogDir -Level debug
        Reset-SendServer @((New-Accepted))
        Mock Invoke-SyncoraHttp {
            # Copied now: the caller clears its header table after the call.
            [void]$script:Calls.Add(@{ Method = $Method; Uri = $Uri; Authorization = [string]$Headers['Authorization']; Key = [string]$Headers['Idempotency-Key']; ContentType = [string]$Headers['Content-Type']; Body = $Body; Timeout = $TimeoutSeconds })
            if ($script:Answers.Count -gt 1) { return $script:Answers.Dequeue() }
            return $script:Answers.Peek()
        }
        Mock Wait-SyncoraRetry { [void]$script:Waits.Add($Seconds) }
        Mock Read-SyncoraTokenInput { throw 'The send step must never prompt.' }
        Mock Remove-SyncoraStoredToken { 'deleted' }
    }

    It 'success: one POST with the token, JSON and the run''s Idempotency-Key; exit 0 and the counts' {
        $context = New-SendContext
        $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult)
        $result.ExitCode | Should -Be 0
        $result.Code | Should -Be 'OK'

        $script:Calls.Count | Should -Be 1
        $call = $script:Calls[0]
        $call.Method | Should -Be 'POST'
        $call.Uri | Should -Be ('https://syncora.example.test' + $script:SnapshotPath)
        $call.Authorization | Should -Be ('Bearer ' + $script:TokenText)
        $call.ContentType | Should -Be 'application/json'
        $call.Key | Should -Be $context.RunId
        $call.Timeout | Should -Be 30
        $call.Body | Should -Be (ConvertTo-SyncoraSnapshotJson -Snapshot $context.Snapshot)
        $script:Waits.Count | Should -Be 0

        $result.Status['status'] | Should -Be 'applied'
        $result.Status['received'] | Should -Be 2
        $result.Status['added'] | Should -Be 2
        $result.Status['pushQueued'] | Should -BeTrue
        $result.Status['attempts'] | Should -Be 1
        $result.Status['events'] | Should -Be 2
        $result.Status['complete'] | Should -BeTrue

        $line = (Get-SendLine 'snapshot.sent')[0]
        $line.status | Should -Be 'applied'
        $line.received | Should -Be 2
        $line.added | Should -Be 2
        $line.updated | Should -Be 0
        $line.deleted | Should -Be 0
        $line.unchanged | Should -Be 0
        $line.pushQueued | Should -BeTrue
        $line.pushJobId | Should -Be $script:PushJobId
        $line.snapshotId | Should -Be $script:SnapshotRunId
        $line.attempts | Should -Be 1
        $line.httpStatus | Should -Be 201
        $line.idempotencyKey | Should -Be $context.RunId
        $line.complete | Should -BeTrue
        $line.PSObject.Properties['durationMs'] | Should -Not -BeNullOrEmpty
        $line.PSObject.Properties['droppedFields'] | Should -BeNullOrEmpty
    }

    It 'a replayed answer (the same key seen before), and no push queued (<Name>)' -TestCases @(
        @{ Name = 'pushJobId null'; NoKey = $false }
        @{ Name = 'pushJobId absent'; NoKey = $true }
    ) {
        Reset-SendServer @((New-Accepted -Status 'replayed' -Added 0 -Unchanged 2 -PushJobId $null -NoPushJobId:$NoKey))
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 0
        $line = (Get-SendLine 'snapshot.sent')[0]
        $line.status | Should -Be 'replayed'
        $line.unchanged | Should -Be 2
        $line.pushQueued | Should -BeFalse
        $line.PSObject.Properties['pushJobId'] | Should -BeNullOrEmpty
    }

    It 'a non-GUID RunId still gives one GUID key for every attempt of the run' {
        Reset-SendServer @((New-NetworkFailure), (New-Accepted))
        $context = New-SendContext
        $context.RunId = 'not-a-guid'
        (Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult)).ExitCode | Should -Be 0
        $script:Calls.Count | Should -Be 2
        $script:Calls[0].Key | Should -Match $script:SyncoraGuidPattern
        $script:Calls[1].Key | Should -Be $script:Calls[0].Key
        $context.IdempotencyKey | Should -Be $script:Calls[0].Key
    }

    It 'retries a network error and a 503, then succeeds with the SAME Idempotency-Key' {
        Mock Get-SyncoraJitter { 0 }
        Reset-SendServer @((New-NetworkFailure -Code 'NETWORK_TIMEOUT'), (New-HttpStatus -Status 503), (New-Accepted))
        $context = New-SendContext
        $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult)
        $result.ExitCode | Should -Be 0
        $script:Calls.Count | Should -Be 3
        @($script:Calls | ForEach-Object { $_.Key } | Select-Object -Unique) | Should -Be @($context.RunId)
        @($script:Calls | ForEach-Object { $_.Body } | Select-Object -Unique).Count | Should -Be 1
        # Backoff with the jitter at 0: half of 2 s, then half of 4 s.
        @($script:Waits) | Should -Be @(1, 2)
        $result.Status['attempts'] | Should -Be 3
        (Get-SendLine 'snapshot.sent')[0].attempts | Should -Be 3
        $retries = Get-SendLine 'snapshot.retry'
        $retries.Count | Should -Be 2
        $retries[0].code | Should -Be 'NETWORK_TIMEOUT'
        $retries[0].attempt | Should -Be 1
        $retries[0].waitMs | Should -Be 1000
        $retries[1].httpStatus | Should -Be 503
    }

    It 'honours Retry-After on a 429 (<Name>)' -TestCases @(
        @{ Name = 'seconds'; Value = '7'; Expected = 7 }
        @{ Name = 'over the 300 s cap'; Value = '86400'; Expected = 300 }
    ) {
        Reset-SendServer @((New-HttpStatus -Status 429 -Headers @{ 'retry-after' = $Value } -Json '{"statusCode":429,"code":"TOO_MANY_REQUESTS","message":"Too Many Requests"}'), (New-Accepted))
        (Invoke-SyncoraSnapshotSend -Context (New-SendContext) -Result (New-BuildResult)).ExitCode | Should -Be 0
        @($script:Waits) | Should -Be @($Expected)
        $retry = (Get-SendLine 'snapshot.retry')[0]
        $retry.httpStatus | Should -Be 429
        $retry.retryAfterSeconds | Should -Be $Expected
    }

    It 'honours Retry-After as an HTTP date' {
        $when = [DateTime]::UtcNow.AddSeconds(45).ToString('r', [Globalization.CultureInfo]::InvariantCulture)
        Reset-SendServer @((New-HttpStatus -Status 503 -Headers @{ 'retry-after' = $when }), (New-Accepted))
        (Invoke-SyncoraSnapshotSend -Context (New-SendContext) -Result (New-BuildResult)).ExitCode | Should -Be 0
        $script:Waits.Count | Should -Be 1
        $script:Waits[0] | Should -BeGreaterOrEqual 40
        $script:Waits[0] | Should -BeLessOrEqual 46
    }

    It '5xx on every attempt: exit 5 SERVER_UNREACHABLE after server.retries + 1 attempts (<Retries> retries)' -TestCases @(
        @{ Retries = 0 }
        @{ Retries = 2 }
        @{ Retries = 3 }
    ) {
        Reset-SendServer @((New-HttpStatus -Status 502))
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext -Retries $Retries) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 5
        $result.Code | Should -Be 'SERVER_UNREACHABLE'
        $script:Calls.Count | Should -Be ($Retries + 1)
        $script:Waits.Count | Should -Be $Retries
        $result.Status['attempts'] | Should -Be ($Retries + 1)
        $line = (Get-SendLine 'snapshot.unreachable')[0]
        $line.code | Should -Be 'SERVER_UNREACHABLE'
        $line.attempts | Should -Be ($Retries + 1)
        $line.httpStatus | Should -Be 502
        $line.serverHost | Should -Be 'syncora.example.test'
        Get-SendLine 'snapshot.sent' | Should -BeNullOrEmpty
    }

    It 'a network failure on every attempt: exit 5 with the network code' {
        Reset-SendServer @((New-NetworkFailure -Code 'NETWORK_DNS'))
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext -Retries 1) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 5
        (Get-SendLine 'snapshot.unreachable')[0].serverCode | Should -Be 'NETWORK_DNS'
    }

    It '400 INVALID_SNAPSHOT: exit 6, not retried, the code and the issue count logged, never the message or issue text' {
        $json = '{"statusCode":400,"code":"INVALID_SNAPSHOT","message":"Invalid snapshot SUBJECT-MARKER-7f3a","issues":["events.0.subject: SUBJECT-MARKER-7f3a is too long","events.1.location: LOCATION-MARKER-9c2e"]}'
        Reset-SendServer @((New-HttpStatus -Status 400 -Json $json))
        $context = New-SendContext
        $context.Quiet = $false
        $err = New-Object System.IO.StringWriter
        $saved = [Console]::Error
        try {
            [Console]::SetError($err)
            $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult)
        }
        finally {
            [Console]::SetError($saved)
        }
        $result.ExitCode | Should -Be 6
        $result.Code | Should -Be 'SNAPSHOT_REFUSED'
        $result.Status['serverCode'] | Should -Be 'INVALID_SNAPSHOT'
        $script:Calls.Count | Should -Be 1
        $script:Waits.Count | Should -Be 0
        $line = (Get-SendLine 'snapshot.refused')[0]
        $line.code | Should -Be 'SNAPSHOT_REFUSED'
        $line.serverCode | Should -Be 'INVALID_SNAPSHOT'
        $line.issues | Should -Be 2
        $line.httpStatus | Should -Be 400
        $err.ToString() | Should -Match 'INVALID_SNAPSHOT'
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $script:LogDir) -Where 'the log'
        Assert-NoMarker -Texts @($err.ToString(), (ConvertTo-SyncoraJson -Value $result)) -Where 'the console and the result'
    }

    It 'the platform''s error envelope: code BAD_REQUEST and details.issues' {
        Reset-SendServer @((New-HttpStatus -Status 400 -Json '{"statusCode":400,"code":"BAD_REQUEST","message":"Invalid snapshot","details":{"issues":[{"path":"events.0.start","message":"x"}]},"timestamp":"2026-12-10T15:00:00.000Z","path":"/api/sources/x/snapshots"}'))
        (Invoke-SyncoraSnapshotSend -Context (New-SendContext) -Result (New-BuildResult)).ExitCode | Should -Be 6
        $line = (Get-SendLine 'snapshot.refused')[0]
        $line.serverCode | Should -Be 'BAD_REQUEST'
        $line.issues | Should -Be 1
    }

    It 'HTTP <Status>: exit 6 <Code>, not retried' -TestCases @(
        @{ Status = 403; Code = 'TOKEN_FORBIDDEN' }
        @{ Status = 404; Code = 'SOURCE_NOT_FOUND' }
        @{ Status = 413; Code = 'SNAPSHOT_TOO_LARGE' }
        @{ Status = 409; Code = 'SNAPSHOT_REFUSED' }
        @{ Status = 302; Code = 'SNAPSHOT_REFUSED' }
    ) {
        Reset-SendServer @((New-HttpStatus -Status $Status))
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 6
        $result.Code | Should -Be $Code
        $result.Status['httpStatus'] | Should -Be $Status
        $script:Calls.Count | Should -Be 1
        (Get-SendLine 'snapshot.refused')[0].code | Should -Be $Code
        (Get-SendLine 'snapshot.refused')[0].PSObject.Properties['serverCode'] | Should -BeNullOrEmpty
    }

    It '401 mid-run: exit 3 TOKEN_REJECTED, state token_required, no prompt even when interactive, the token kept' {
        Reset-SendServer @((New-HttpStatus -Status 401 -Json '{"statusCode":401,"code":"UNAUTHORIZED","message":"Unauthorized"}'))
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext -Interactive $true) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 3
        $result.Code | Should -Be 'TOKEN_REJECTED'
        $result.Status['state'] | Should -Be 'token_required'
        $script:Calls.Count | Should -Be 1
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        Should -Invoke Remove-SyncoraStoredToken -Times 0 -Exactly
        (Get-SendLine 'token.rejected')[0].code | Should -Be 'TOKEN_REJECTED'
    }

    It 'caps the events at the session''s maxSnapshotEvents: sent with complete false, exit 8' {
        $context = New-SendContext -Events 5 -MaxSnapshotEvents 3
        $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult -Events 5)
        $result.ExitCode | Should -Be 8
        $result.Code | Should -Be 'SNAPSHOT_PARTIAL'
        $result.Status['complete'] | Should -BeFalse
        $sent = ConvertFrom-Json -InputObject $script:Calls[0].Body
        $sent.complete | Should -BeFalse
        @($sent.events).Count | Should -Be 3
        @($sent.events | ForEach-Object { $_.id }) | Should -Be @('evt-0000', 'evt-0001', 'evt-0002')
        # The context's snapshot is not changed.
        $context.Snapshot['complete'] | Should -BeTrue
        @($context.Snapshot['events']).Count | Should -Be 5
        $capped = (Get-SendLine 'snapshot.capped')[0]
        $capped.code | Should -Be 'SNAPSHOT_CAPPED'
        $capped.events | Should -Be 5
        $capped.maxSnapshotEvents | Should -Be 3
        (Get-SendLine 'snapshot.sent')[0].complete | Should -BeFalse
    }

    It 'an incomplete read is still sent, with complete false: exit 8 SNAPSHOT_PARTIAL' {
        $context = New-SendContext -Complete $false
        $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult -Complete $false)
        $result.ExitCode | Should -Be 8
        $result.Code | Should -Be 'SNAPSHOT_PARTIAL'
        $script:Calls.Count | Should -Be 1
        (ConvertFrom-Json -InputObject $script:Calls[0].Body).complete | Should -BeFalse
        $result.Status['received'] | Should -Be 2
        Get-SendLine 'snapshot.capped' | Should -BeNullOrEmpty
    }

    It 'with -WhatIf (ShouldProcess declined) nothing is sent' {
        $context = New-SendContext
        $fake = New-Object psobject
        $fake | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { param($t, $a) $null = $t; $null = $a; return $false }
        $context.Cmdlet = $fake
        $built = New-BuildResult
        (Invoke-SyncoraSnapshotSend -Context $context -Result $built).ExitCode | Should -Be 0
        $script:Calls.Count | Should -Be 0
        (Get-SendLine 'snapshot.skipped')[0].code | Should -Be 'WHATIF'
    }

    It 'refuses to send without a token or a snapshot (a connector bug): exit 1, no request' {
        $context = New-SendContext
        $context.Remove('Token')
        $err = $null
        try { Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult) } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'SEND_NOT_READY'
        $script:Calls.Count | Should -Be 0
    }

    It 'Send-SyncoraSnapshot is refused in test mode before any request' {
        $err = $null
        try { Send-SyncoraSnapshot -Config (New-SendContext).Config -Token (ConvertTo-SyncoraSecureString -Text 'pat_abc') -Body '{}' -IdempotencyKey ([guid]::NewGuid().ToString()) -Context @{ Mode = 'test' } } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
        $script:Calls.Count | Should -Be 0
    }
}

Describe 'A sync run that sends (in process, fake Outlook and HTTP)' {
    BeforeEach {
        $script:SyncoraNetworkDenied = $false
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        $script:LogDir = $envInfo.LogDir
        $cfg = New-SyncoraTestConfig
        $cfg['window'] = [ordered]@{ fromServer = $false }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        Mock New-SyncoraOutlookApplication {
            $log = New-FakeLog
            $zone = [TimeZoneInfo]::Local
            $day = [DateTime]::Today.AddDays(1)
            $list = @(
                (New-FakeAppointment -GlobalId 'S1' -UserZone $zone -Start $day.AddHours(9) -End $day.AddHours(10) -Log $log)
                (New-FakeAppointment -GlobalId 'S2' -UserZone $zone -Start $day.AddHours(11) -End $day.AddHours(12) -Log $log)
            )
            New-FakeApplication -Namespace (New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments $list -Log $log))
        }
        Mock Resolve-SyncoraToken {
            $Context['Token'] = ConvertTo-SyncoraSecureString -Text $script:TokenText
            $Context['Session'] = ConvertFrom-Json -InputObject '{"server":{"maxSnapshotEvents":3000}}'
            $Context['TokenStatus'] = @{ tokenExpiresAt = (New-Object DateTime 2027, 1, 9, 18, 0, 0, ([DateTimeKind]::Utc)); daysToExpiry = 30 }
            $null
        }
        Reset-SendServer @((New-Accepted))
        Mock Invoke-SyncoraHttp {
            [void]$script:Calls.Add(@{ Body = $Body; Key = [string]$Headers['Idempotency-Key'] })
            if ($script:Answers.Count -gt 1) { return $script:Answers.Dequeue() }
            return $script:Answers.Peek()
        }
        Mock Wait-SyncoraRetry { [void]$script:Waits.Add($Seconds) }
        Mock Read-SyncoraTokenInput { throw 'no prompt' }
    }

    It 'exit 0: status.json has the counts, the token expiry and no nextStep' {
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $run = $status.lastRun
        $run['exitCode'] | Should -Be 0
        $run['code'] | Should -Be 'OK'
        $run['mode'] | Should -Be 'sync'
        $run['events'] | Should -Be 2
        $run['status'] | Should -Be 'applied'
        $run['received'] | Should -Be 2
        $run['added'] | Should -Be 2
        $run['updated'] | Should -Be 0
        $run['deleted'] | Should -Be 0
        $run['unchanged'] | Should -Be 0
        $run['pushQueued'] | Should -BeTrue
        $run['attempts'] | Should -Be 1
        $run['complete'] | Should -BeTrue
        $run['tokenExpiresAt'] | Should -Be '2027-01-09T18:00:00.000Z'
        $run['daysToExpiry'] | Should -Be 30
        $run.Contains('nextStep') | Should -BeFalse
        $run.Contains('droppedFields') | Should -BeFalse
        $status.lastSuccessAt | Should -Not -BeNullOrEmpty
        $script:Calls[0].Key | Should -Be $run['runId']
        @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be 'OK'
    }

    It 'exit <Exit> <Code>: status.json says nextStep <Next>' -TestCases @(
        @{ Exit = 5; Code = 'SERVER_UNREACHABLE'; Next = 'check_network'; Answer = { New-HttpStatus -Status 503 } }
        @{ Exit = 3; Code = 'TOKEN_REJECTED'; Next = 'run_set_token'; Answer = { New-HttpStatus -Status 401 } }
        @{ Exit = 6; Code = 'SNAPSHOT_REFUSED'; Next = 'contact_admin'; Answer = { New-HttpStatus -Status 400 -Json '{"statusCode":400,"code":"INVALID_SNAPSHOT","message":"Invalid snapshot"}' } }
        @{ Exit = 6; Code = 'SOURCE_NOT_FOUND'; Next = 'check_config'; Answer = { New-HttpStatus -Status 404 } }
    ) {
        Reset-SendServer @((& $Answer))
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be $Exit
        $run = (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun
        $run['exitCode'] | Should -Be $Exit
        $run['code'] | Should -Be $Code
        $run['nextStep'] | Should -Be $Next
        $run['events'] | Should -Be 2
        $run['tokenExpiresAt'] | Should -Be '2027-01-09T18:00:00.000Z'
        if ($Exit -eq 5) { $run['attempts'] | Should -Be 4 }
        if ($Exit -eq 3) { $run['state'] | Should -Be 'token_required' }
        if ($Code -eq 'SNAPSHOT_REFUSED') { $run['serverCode'] | Should -Be 'INVALID_SNAPSHOT' }
    }

    It 'keeps the token expiry in status.json when a later step throws (Outlook unavailable, exit 4)' {
        Mock New-SyncoraOutlookApplication { $null }
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 4
        $run = (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun
        $run['tokenExpiresAt'] | Should -Be '2027-01-09T18:00:00.000Z'
        $run['nextStep'] | Should -Be 'open_outlook'
        $script:Calls.Count | Should -Be 0
    }
}

Describe 'Retry delays' {
    It 'backoff: 2 s doubled per attempt, capped at 60 s, 50-100 % with the jitter (<Attempt>, jitter <Jitter>)' -TestCases @(
        @{ Attempt = 1; Jitter = 0.0; Expected = 1 }
        @{ Attempt = 1; Jitter = 1.0; Expected = 2 }
        @{ Attempt = 3; Jitter = 0.5; Expected = 6 }
        @{ Attempt = 5; Jitter = 1.0; Expected = 32 }
        @{ Attempt = 6; Jitter = 1.0; Expected = 60 }
        @{ Attempt = 10; Jitter = 0.0; Expected = 30 }
        @{ Attempt = 200; Jitter = 1.0; Expected = 60 }
    ) {
        Mock Get-SyncoraJitter { $Jitter }
        $delay = Get-SyncoraRetryDelay -Attempt $Attempt
        $delay.Seconds | Should -Be $Expected
        $delay.FromServer | Should -BeFalse
    }

    It 'the real jitter stays within 50-100 % of the backoff' {
        for ($i = 0; $i -lt 50; $i++) {
            $s = (Get-SyncoraRetryDelay -Attempt 2).Seconds
            $s | Should -BeGreaterOrEqual 2
            $s | Should -BeLessOrEqual 4
        }
    }

    It 'Retry-After "<Value>" gives <Expected> s (from the server: <FromServer>)' -TestCases @(
        @{ Value = '0'; Expected = 0; FromServer = $true }
        @{ Value = ' 12 '; Expected = 12; FromServer = $true }
        @{ Value = '301'; Expected = 300; FromServer = $true }
        @{ Value = 'Thu, 10 Dec 2026 15:00:42 GMT'; Expected = 42; FromServer = $true }
        @{ Value = 'Thu, 10 Dec 2026 14:00:00 GMT'; Expected = 0; FromServer = $true }
        @{ Value = 'Fri, 11 Dec 2026 15:00:00 GMT'; Expected = 300; FromServer = $true }
        @{ Value = 'soon'; Expected = 1; FromServer = $false }
        @{ Value = '-5'; Expected = 1; FromServer = $false }
        @{ Value = ''; Expected = 1; FromServer = $false }
    ) {
        Mock Get-SyncoraJitter { 0 }
        $now = New-Object DateTime 2026, 12, 10, 15, 0, 0, ([DateTimeKind]::Utc)
        $delay = Get-SyncoraRetryDelay -Attempt 1 -RetryAfter $Value -NowUtc $now
        $delay.Seconds | Should -Be $Expected
        $delay.FromServer | Should -Be $FromServer
    }

    It 'Wait-SyncoraRetry sleeps (and not for zero)' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Wait-SyncoraRetry -Seconds 0
        Wait-SyncoraRetry -Seconds 0.2
        $watch.ElapsedMilliseconds | Should -BeGreaterOrEqual 190
    }
}

Describe 'Send helpers' {
    It 'maps <Status> <Network> to <Outcome>' -TestCases @(
        @{ Status = 201; Network = $null; Outcome = 'accepted' }
        @{ Status = 200; Network = $null; Outcome = 'accepted' }
        @{ Status = 0; Network = 'NETWORK_TLS'; Outcome = 'retry' }
        @{ Status = 429; Network = $null; Outcome = 'retry' }
        @{ Status = 500; Network = $null; Outcome = 'retry' }
        @{ Status = 503; Network = $null; Outcome = 'retry' }
        @{ Status = 401; Network = $null; Outcome = 'unauthorized' }
        @{ Status = 403; Network = $null; Outcome = 'forbidden' }
        @{ Status = 404; Network = $null; Outcome = 'not_found' }
        @{ Status = 413; Network = $null; Outcome = 'too_large' }
        @{ Status = 400; Network = $null; Outcome = 'refused' }
        @{ Status = 422; Network = $null; Outcome = 'refused' }
        @{ Status = 302; Network = $null; Outcome = 'refused' }
    ) {
        Get-SyncoraSendOutcome -Response @{ Status = $Status; Headers = @{}; Body = $null; NetworkError = $Network } | Should -Be $Outcome
    }

    It 'reads only the code and the issue count of an error body (<Name>)' -TestCases @(
        @{ Name = 'top level'; Json = '{"statusCode":400,"code":"INVALID_SNAPSHOT","message":"m","issues":["a","b","c"]}'; Code = 'INVALID_SNAPSHOT'; Issues = 3 }
        @{ Name = 'envelope with details'; Json = '{"statusCode":400,"code":"BAD_REQUEST","message":"m","details":{"issues":[{"path":"p","message":"m"}]}}'; Code = 'BAD_REQUEST'; Issues = 1 }
        @{ Name = 'nested error'; Json = '{"error":{"code":"INVALID_IDEMPOTENCY_KEY","message":"m"}}'; Code = 'INVALID_IDEMPOTENCY_KEY'; Issues = $null }
        @{ Name = 'message only'; Json = '{"statusCode":400,"message":"SUBJECT-MARKER-7f3a"}'; Code = $null; Issues = $null }
        @{ Name = 'a code that is not a code'; Json = '{"code":"SUBJECT-MARKER-7f3a","issues":"x"}'; Code = $null; Issues = $null }
        @{ Name = 'empty issues'; Json = '{"code":"BAD_REQUEST","issues":[]}'; Code = 'BAD_REQUEST'; Issues = 0 }
    ) {
        $info = Get-SyncoraServerErrorInfo -Body (ConvertFrom-Json -InputObject $Json)
        $info.Code | Should -Be $Code
        $info.Issues | Should -Be $Issues
    }

    It 'no body: no code, no issues' {
        $info = Get-SyncoraServerErrorInfo -Body $null
        $info.Code | Should -BeNullOrEmpty
        $info.Issues | Should -BeNullOrEmpty
    }

    It 'maxSnapshotEvents from the session: <Name>' -TestCases @(
        @{ Name = 'a number'; Json = '{"server":{"maxSnapshotEvents":250}}'; Expected = 250 }
        @{ Name = 'no server block'; Json = '{"user":{}}'; Expected = 3000 }
        @{ Name = 'zero'; Json = '{"server":{"maxSnapshotEvents":0}}'; Expected = 3000 }
        @{ Name = 'negative'; Json = '{"server":{"maxSnapshotEvents":-4}}'; Expected = 3000 }
        @{ Name = 'a fraction'; Json = '{"server":{"maxSnapshotEvents":1.5}}'; Expected = 3000 }
        @{ Name = 'a string'; Json = '{"server":{"maxSnapshotEvents":"250"}}'; Expected = 3000 }
        @{ Name = 'huge'; Json = '{"server":{"maxSnapshotEvents":99999999999}}'; Expected = [int]::MaxValue }
    ) {
        Get-SyncoraSnapshotEventLimit -Session (ConvertFrom-Json -InputObject $Json) | Should -Be $Expected
    }

    It 'maxSnapshotEvents without a session is the contract''s 3000' {
        Get-SyncoraSnapshotEventLimit -Session $null | Should -Be 3000
    }

    It 'Limit-SyncoraSnapshotEvent keeps a snapshot within the limit as it is' {
        $snapshot = New-SendSnapshot -Events 3
        $limited = Limit-SyncoraSnapshotEvent -Snapshot $snapshot -MaxEvents 3
        $limited.Capped | Should -BeFalse
        [object]::ReferenceEquals($limited.Snapshot, $snapshot) | Should -BeTrue
        $limited.Events | Should -Be 3
        (Limit-SyncoraSnapshotEvent -Snapshot (New-SendSnapshot -Events 0) -MaxEvents 1).Capped | Should -BeFalse
    }

    It 'Limit-SyncoraSnapshotEvent caps a copy, keeps the key order and marks it incomplete' {
        $snapshot = New-SendSnapshot -Events 4
        $limited = Limit-SyncoraSnapshotEvent -Snapshot $snapshot -MaxEvents 1
        $limited.Capped | Should -BeTrue
        $limited.Events | Should -Be 4
        @($limited.Snapshot['events']).Count | Should -Be 1
        $limited.Snapshot['complete'] | Should -BeFalse
        @($limited.Snapshot.Keys) | Should -Be @($snapshot.Keys)
        @(Test-SyncoraSnapshot -Snapshot $limited.Snapshot) | Should -BeNullOrEmpty
        $snapshot['complete'] | Should -BeTrue
    }

    It 'the next step after exit <Exit> <Code> is <Next>' -TestCases @(
        @{ Exit = 0; Code = 'OK'; Next = $null }
        @{ Exit = 1; Code = 'UNEXPECTED'; Next = 'see_log' }
        @{ Exit = 2; Code = 'CONFIG_INVALID'; Next = 'check_config' }
        @{ Exit = 3; Code = 'TOKEN_REJECTED'; Next = 'run_set_token' }
        @{ Exit = 4; Code = 'NEW_OUTLOOK'; Next = 'use_classic_outlook' }
        @{ Exit = 4; Code = 'COM_ERROR'; Next = 'open_outlook' }
        @{ Exit = 5; Code = 'SERVER_UNREACHABLE'; Next = 'check_network' }
        @{ Exit = 6; Code = 'TOKEN_FORBIDDEN'; Next = 'contact_admin' }
        @{ Exit = 6; Code = 'SOURCE_NOT_FOUND'; Next = 'check_config' }
        @{ Exit = 6; Code = 'SNAPSHOT_TOO_LARGE'; Next = 'check_config' }
        @{ Exit = 6; Code = 'SNAPSHOT_REFUSED'; Next = 'contact_admin' }
        @{ Exit = 7; Code = 'RUN_IN_PROGRESS'; Next = 'wait' }
        @{ Exit = 8; Code = 'SNAPSHOT_PARTIAL'; Next = 'check_config' }
    ) {
        $next = Get-SyncoraNextStep -ExitCode $Exit -Code $Code
        $next | Should -Be $Next
        if ($null -ne $next) { ConvertTo-SyncoraSafeValue -Kind 'word' -Value $next | Should -Be $next }
    }
}

Describe 'Sending over real HTTP (a local test server)' {
    BeforeAll {
        $script:Created = "HTTP/1.1 201 Created`r`nContent-Type: application/json; charset=utf-8`r`n`r`n" +
        '{"data":{"id":"' + $script:SnapshotRunId + '","sourceId":"' + $script:SourceId + '","status":"applied","complete":true,"windowStart":"2026-12-03T00:00:00.000Z","windowEnd":"2027-02-09T00:00:00.000Z","received":2,"added":1,"updated":1,"deleted":0,"unchanged":0,"clientName":"SyncoraConnector","clientVersion":"0.1.0","errorCode":null,"createdAt":"2026-12-10T15:00:01.000Z","pushJobId":null}}'
        $script:Busy = "HTTP/1.1 503 Service Unavailable`r`nRetry-After: 0`r`nContent-Type: application/json`r`n`r`n{`"statusCode`":503,`"code`":`"ERROR`",`"message`":`"Maintenance`"}"
        $script:Routes = @{}
        $script:HttpServer = Start-SyncoraTestHttpServer -Routes $script:Routes
        $script:SyncoraNetworkDenied = $false
    }

    AfterAll {
        Stop-SyncoraTestHttpServer -Server $script:HttpServer
    }

    BeforeEach {
        $script:HttpServer.Received.Clear()
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        $script:LogDir = $envInfo.LogDir
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Level debug
        Initialize-SyncoraLogTarget -Directory $envInfo.LogDir -Level debug
        $script:Waits = New-Object System.Collections.ArrayList
        Mock Wait-SyncoraRetry { [void]$script:Waits.Add($Seconds) }
    }

    It 'POSTs the snapshot end to end: a 503 with Retry-After 0, then 201, with the same key' {
        $script:Routes[$script:SnapshotPath] = New-SyncoraTestResponseQueue -Responses @($script:Busy, $script:Created)
        $context = New-SendContext -Url $script:HttpServer.Base -Subject 'SUBJECT-MARKER-7f3a'
        $result = Invoke-SyncoraSnapshotSend -Context $context -Result (New-BuildResult)
        $result.ExitCode | Should -Be 0
        $result.Status['added'] | Should -Be 1
        $result.Status['updated'] | Should -Be 1
        $result.Status['pushQueued'] | Should -BeFalse
        $result.Status['attempts'] | Should -Be 2
        @($script:Waits) | Should -Be @(0)

        $received = $script:HttpServer.Received
        $received.Count | Should -Be 2
        foreach ($request in $received) {
            $request.Method | Should -Be 'POST'
            $request.Path | Should -Be $script:SnapshotPath
            $request.Headers['authorization'] | Should -Be ('Bearer ' + $script:TokenText)
            $request.Headers['content-type'] | Should -Match '^application/json'
            $request.Headers['idempotency-key'] | Should -Be $context.RunId
            $request.Headers['user-agent'] | Should -Match '^SyncoraConnector/0\.1\.0 \(PowerShell [0-9.]+'
            $request.Body | Should -Be (ConvertTo-SyncoraSnapshotJson -Snapshot $context.Snapshot)
        }
        # The subject is in the request (privacy.subject send) and nowhere in the log.
        $received[0].Body | Should -Match 'SUBJECT-MARKER-7f3a'
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $script:LogDir) -Where 'the log'
        (Get-SyncoraTestFileText -Directory $script:LogDir) -join '' | Should -Not -Match '/api/sources'
        (Get-SendLine 'snapshot.retry')[0].httpStatus | Should -Be 503
        (Get-SendLine 'snapshot.sent')[0].status | Should -Be 'applied'
    }

    It 'a 400 from the server over HTTP: exit 6 with the server code' {
        $script:Routes[$script:SnapshotPath] = "HTTP/1.1 400 Bad Request`r`nContent-Type: application/json`r`n`r`n{`"statusCode`":400,`"code`":`"BAD_REQUEST`",`"message`":`"Invalid snapshot`"}"
        $result = Invoke-SyncoraSnapshotSend -Context (New-SendContext -Url $script:HttpServer.Base) -Result (New-BuildResult)
        $result.ExitCode | Should -Be 6
        $result.Status['serverCode'] | Should -Be 'BAD_REQUEST'
        $script:HttpServer.Received.Count | Should -Be 1
    }
}
