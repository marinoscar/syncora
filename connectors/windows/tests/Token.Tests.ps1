# The personal access token (issue #24): storage, the start-up flow,
# -SetToken and -ResetToken, the session call, window.fromServer, and privacy.
#
# A fake API replaces Invoke-SyncoraHttp; DPAPI (Protect/Unprotect-
# SyncoraSecret), the ACL (Set-SyncoraFileOwnerOnly) and the prompt
# (Read-SyncoraTokenInput) are mocked, so these run on any PowerShell. The real
# DPAPI round trip and the ACL are proven by the Windows-only tests at the end.

BeforeDiscovery {
    # -Skip: is evaluated at discovery, so the flag is computed here.
    $IsWindowsLike = ($PSVersionTable.PSEdition -eq 'Desktop') -or ((Test-Path variable:IsWindows) -and $IsWindows)
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $PSScriptRoot 'FakeOutlook.ps1')
    . $EntryPoint

    $script:Good = 'pat_TOKENMARKER0000good'
    $script:Other = 'pat_TOKENMARKER0000other'
    $script:Bad = 'pat_TOKENMARKER0000bad'
    $script:ServerName = 'syncora.example.test'

    function New-SessionBody {
        # The session call's JSON, parsed as the HTTP layer parses it.
        param([AllowNull()] $ExpiresAt, [string]$Start = '2026-12-03T00:00:00.000Z', [string]$End = '2027-02-09T00:00:00.000Z')
        $exp = 'null'
        if ($null -ne $ExpiresAt) { $exp = '"' + (Format-SyncoraTimestamp -Value $ExpiresAt) + '"' }
        $json = '{"data":{"user":{"id":"9b2f0e6e-0c5a-4a54-9d1e-0d3b7c1f2a11","displayName":"Person A"},' +
        '"credential":{"kind":"personal_access_token","expiresAt":' + $exp + '},' +
        '"source":{"id":"3f2504e0-4f89-11d3-9a0c-0305e82c3301","name":"Work Outlook","status":"active","window":{"start":"' + $Start + '","end":"' + $End + '"},' +
        '"policy":{"subjectMode":"generic","genericTitle":"Busy","locationMode":"omit","privateMode":"availability_only"}},' +
        '"server":{"version":"0.2.0","maxSnapshotEvents":3000,"maxWindowDays":400,"snapshotVersion":1}}}'
        return (ConvertFrom-Json -InputObject $json)
    }

    function Reset-FakeServer {
        # Tokens the fake server accepts (token -> expiresAt, $null for never).
        $script:Server = @{
            Mode    = 'up'
            Status  = 0
            Tokens  = @{ $script:Good = [DateTime]::UtcNow.AddDays(60); $script:Other = [DateTime]::UtcNow.AddDays(90) }
            Calls   = 0
            Uris    = (New-Object System.Collections.Generic.List[string])
            Session = $null
        }
    }

    function Invoke-FakeServer {
        param([string]$Uri, $Headers)
        $script:Server.Calls++
        $script:Server.Uris.Add($Uri)
        if ($script:Server.Mode -eq 'down') { return @{ Status = 0; Headers = @{}; Body = $null; NetworkError = 'NETWORK_CONNECT' } }
        if ($script:Server.Mode -eq 'status') { return @{ Status = $script:Server.Status; Headers = @{}; Body = $null; NetworkError = $null } }
        $auth = [string]$Headers['Authorization']
        $token = ''
        if ($auth.StartsWith('Bearer ')) { $token = $auth.Substring(7) }
        if ($script:Server.Tokens.ContainsKey($token)) {
            $body = New-SessionBody -ExpiresAt $script:Server.Tokens[$token]
            if ($null -ne $script:Server.Session) { $body = $script:Server.Session }
            return @{ Status = 200; Headers = @{}; Body = $body; NetworkError = $null }
        }
        return @{ Status = 401; Headers = @{}; Body = (ConvertFrom-Json '{"statusCode":401,"message":"Unauthorized"}'); NetworkError = $null }
    }

    function Set-PromptInput {
        # What the person pastes at each prompt.
        param([string[]]$Values)
        $script:Inputs = New-Object System.Collections.Queue
        foreach ($v in $Values) { $script:Inputs.Enqueue($v) }
    }

    function Save-TestToken {
        # A stored token, through the real envelope writer (DPAPI mocked).
        param([string]$Token = $script:Good, [string]$ServerHost = $script:ServerName, $ExpiresAt = $null)
        $null = Save-SyncoraToken -Token (ConvertTo-SyncoraSecureString -Text $Token) -ServerHost $ServerHost -ExpiresAt $ExpiresAt -Confirm:$false
    }

    function Get-StoredPlain {
        $stored = Read-SyncoraStoredToken -ServerHost $script:ServerName
        if ($null -eq $stored.Token) { return $null }
        return (Get-SyncoraPlainToken -Token $stored.Token)
    }

    function Get-RunLine {
        return @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir)
    }

    function Assert-NoMarker {
        param([string[]]$Texts, [string]$Where)
        $joined = $Texts -join "`n"
        foreach ($marker in $PrivacyMarkers) {
            $joined.Contains($marker) | Should -BeFalse -Because ('{0} must not contain {1}' -f $Where, $marker)
        }
    }

    function New-FakeCmdlet {
        # A $PSCmdlet stand-in whose ShouldProcess answers -Answer (-WhatIf is $false).
        param([bool]$Answer)
        $o = New-Object psobject
        $o | Add-Member -MemberType NoteProperty -Name Answer -Value $Answer
        $o | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { param($t, $a) $null = $t; $null = $a; return $this.Answer }
        return $o
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'The start-up flow (sync mode, in process)' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Reset-FakeServer
        Set-PromptInput @()
        $script:Messages = New-Object System.Collections.Generic.List[string]
        $script:Seen = $null
        Mock Protect-SyncoraSecret { 'FAKE' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((Get-SyncoraPlainToken -Token $Secret))) }
        Mock Unprotect-SyncoraSecret {
            if (-not $Protected.StartsWith('FAKE')) { throw (New-Object System.Security.Cryptography.CryptographicException 'Key not valid for use in specified state.') }
            ConvertTo-SyncoraSecureString -Text ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Protected.Substring(4))))
        }
        Mock Set-SyncoraFileOwnerOnly { }
        Mock Invoke-SyncoraHttp { Invoke-FakeServer -Uri $Uri -Headers $Headers }
        Mock Read-SyncoraTokenInput {
            if ($script:Inputs.Count -eq 0) { throw 'No more input' }
            ConvertTo-SyncoraSecureString -Text ([string]$script:Inputs.Dequeue())
        }
        Mock Write-SyncoraTokenMessage { $script:Messages.Add($Message) }
        Mock Test-SyncoraInteractive { -not $NonInteractive }
        # Outlook is not read here: the build records what the token step left on the context.
        Mock Invoke-SyncoraSnapshotBuild {
            $script:Seen = @{ Token = $Context['Token']; Session = $Context['Session'] }
            @{ ExitCode = 0; Code = 'OK'; Status = @{ events = 0 } }
        }
    }

    It 'a valid saved token: no prompt, the session is on the context, the expiry in status' {
        Save-TestToken
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        $script:Server.Calls | Should -Be 1
        $script:Server.Uris[0] | Should -Be 'https://syncora.example.test/api/connector/session?sourceId=3f2504e0-4f89-11d3-9a0c-0305e82c3301'
        $script:Seen.Token | Should -BeOfType [System.Security.SecureString]
        Get-SyncoraPlainToken -Token $script:Seen.Token | Should -Be $script:Good
        (Get-SyncoraJsonProperty -Object $script:Seen.Session -Path 'user.displayName') | Should -Be 'Person A'
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['tokenExpiresAt'] | Should -Not -BeNullOrEmpty
        $status.lastRun['daysToExpiry'] | Should -BeIn @(59, 60)
        $status.lastRun['events'] | Should -Be 0
        @(Get-RunLine | Where-Object { $_.event -eq 'token.expiring' }) | Should -BeNullOrEmpty
        # The last known expiry is kept next to the token.
        (Read-SyncoraTokenEnvelope -Path (Get-SyncoraCredentialPath)).ExpiresAt | Should -Not -BeNullOrEmpty
    }

    It 'missing, interactive: prompts with the tokens page, validates, saves, then reads Outlook' {
        Set-PromptInput @(('  ' + $script:Good + "  "))
        Invoke-SyncoraMain -Quiet | Should -Be 0
        Should -Invoke Read-SyncoraTokenInput -Times 1 -Exactly -ParameterFilter { $Prompt -eq 'Paste a personal access token from https://syncora.example.test/settings/tokens' }
        Should -Invoke Invoke-SyncoraSnapshotBuild -Times 1 -Exactly
        Get-StoredPlain | Should -Be $script:Good
        Should -Invoke Set-SyncoraFileOwnerOnly -Times 1 -Exactly
        $envelope = Read-SyncoraTokenEnvelope -Path (Get-SyncoraCredentialPath)
        $envelope.ServerHost | Should -Be $script:ServerName
        @(Get-RunLine | Where-Object { $_.event -eq 'token.saved' }).Count | Should -Be 1
    }

    It 'rejected (401), interactive: asks again and saves the new token' {
        Save-TestToken -Token $script:Bad
        Set-PromptInput @($script:Other)
        Invoke-SyncoraMain -Quiet | Should -Be 0
        Should -Invoke Read-SyncoraTokenInput -Times 1 -Exactly
        Get-StoredPlain | Should -Be $script:Other
        @(Get-RunLine | Where-Object { $_.event -eq 'token.rejected' })[0].code | Should -Be 'TOKEN_REJECTED'
        ($script:Messages -join "`n") | Should -Match 'did not accept the saved token'
    }

    It 'three bad attempts (not pat_, rejected, empty): exit 3, nothing saved, one call only' {
        Set-PromptInput @('hello', $script:Bad, '   ')
        Invoke-SyncoraMain -Quiet | Should -Be 3
        Should -Invoke Read-SyncoraTokenInput -Times 3 -Exactly
        $script:Server.Calls | Should -Be 1
        Should -Invoke Invoke-SyncoraSnapshotBuild -Times 0 -Exactly
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeFalse
        $codes = @(Get-RunLine | Where-Object { $_.event -eq 'token.prompt' } | ForEach-Object { $_.code })
        $codes | Should -Be @('TOKEN_FORMAT_INVALID', 'TOKEN_REJECTED', 'TOKEN_EMPTY')
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['exitCode'] | Should -Be 3
        $status.lastRun['code'] | Should -Be 'TOKEN_REQUIRED'
        $status.lastRun['state'] | Should -Be 'token_required'
    }

    It 'input that does not start with pat_ is refused before any call' {
        Set-PromptInput @('ghp_x', 'Bearer pat_abc', 'pat_')
        Invoke-SyncoraMain -Quiet | Should -Be 3
        $script:Server.Calls | Should -Be 0
        Should -Invoke Invoke-SyncoraHttp -Times 0 -Exactly
    }

    It 'missing, headless: exit 3, TOKEN_REQUIRED, state token_required, never a prompt' {
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 3
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        Should -Invoke Invoke-SyncoraHttp -Times 0 -Exactly
        Should -Invoke Invoke-SyncoraSnapshotBuild -Times 0 -Exactly
        @(Get-RunLine | Where-Object { $_.event -eq 'token.required' })[0].code | Should -Be 'TOKEN_REQUIRED'
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['state'] | Should -Be 'token_required'
        $status.lastRun['code'] | Should -Be 'TOKEN_REQUIRED'
        ($script:Messages -join "`n") | Should -Match '-SetToken'
    }

    It 'rejected (401), headless: exit 3 <Code>, no prompt, the file is kept' -TestCases @(
        @{ Code = 'TOKEN_REJECTED'; Days = 30 }
        @{ Code = 'TOKEN_EXPIRED'; Days = -1 }
    ) {
        Save-TestToken -Token $script:Bad -ExpiresAt ([DateTime]::UtcNow.AddDays($Days))
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 3
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        $script:Server.Calls | Should -Be 1
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeTrue
        @(Get-RunLine | Where-Object { $_.event -eq 'token.required' })[0].code | Should -Be $Code
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['code'] | Should -Be $Code
        $status.lastRun['state'] | Should -Be 'token_required'
        $status.lastRun['tokenExpiresAt'] | Should -Not -BeNullOrEmpty
    }

    It 'server unreachable: the token is kept, exit 5, no prompt even when interactive (<Name>)' -TestCases @(
        @{ Name = 'network'; Mode = 'down'; Status = 0 }
        @{ Name = '503'; Mode = 'status'; Status = 503 }
        @{ Name = '429'; Mode = 'status'; Status = 429 }
    ) {
        Save-TestToken
        $before = [IO.File]::ReadAllText((Get-SyncoraCredentialPath))
        $script:Server.Mode = $Mode
        $script:Server.Status = $Status
        Invoke-SyncoraMain -Quiet | Should -Be 5
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        Should -Invoke Invoke-SyncoraSnapshotBuild -Times 0 -Exactly
        [IO.File]::ReadAllText((Get-SyncoraCredentialPath)) | Should -Be $before
        Get-StoredPlain | Should -Be $script:Good
        $lines = Get-RunLine
        @($lines | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be 'SERVER_UNREACHABLE'
        @($lines | Where-Object { $_.event -eq 'session.failed' })[0].serverHost | Should -Be $script:ServerName
    }

    It 'HTTP <Status> on the session: exit 6 <Code>, the token is kept' -TestCases @(
        @{ Status = 403; Code = 'TOKEN_FORBIDDEN' }
        @{ Status = 404; Code = 'SOURCE_NOT_FOUND' }
        @{ Status = 400; Code = 'SESSION_REFUSED' }
    ) {
        Save-TestToken
        $script:Server.Mode = 'status'
        $script:Server.Status = $Status
        Invoke-SyncoraMain -Quiet | Should -Be 6
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        @(Get-RunLine | Where-Object { $_.event -eq 'run.end' })[0].code | Should -Be $Code
        Get-StoredPlain | Should -Be $script:Good
    }

    It 'a network failure while validating a pasted token: exit 5, nothing saved' {
        Set-PromptInput @($script:Good)
        $script:Server.Mode = 'down'
        Invoke-SyncoraMain -Quiet | Should -Be 5
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeFalse
    }

    It 'warns when the token expires within token.warnDaysBeforeExpiry (<Name>)' -TestCases @(
        @{ Name = 'interactive'; NonInteractive = $false; Console = $true }
        @{ Name = 'headless'; NonInteractive = $true; Console = $false }
    ) {
        $script:Server.Tokens[$script:Good] = [DateTime]::UtcNow.AddDays(5).AddHours(1)
        Save-TestToken
        Invoke-SyncoraMain -Quiet -NonInteractive:$NonInteractive | Should -Be 0
        $warn = @(Get-RunLine | Where-Object { $_.event -eq 'token.expiring' })
        $warn.Count | Should -Be 1
        $warn[0].level | Should -Be 'warn'
        $warn[0].code | Should -Be 'TOKEN_EXPIRING'
        $warn[0].daysToExpiry | Should -Be 5
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun['daysToExpiry'] | Should -Be 5
        $status.lastRun['tokenExpiresAt'] | Should -Not -BeNullOrEmpty
        $shown = @($script:Messages | Where-Object { $_ -match 'expires on [0-9]{4}-[0-9]{2}-[0-9]{2}' -and $_ -match '/settings/tokens' -and $_ -match '-SetToken' })
        ($shown.Count -eq 1) | Should -Be $Console
    }

    It 'no warning outside the window, with warnDaysBeforeExpiry 0, or for a token that never expires' {
        $cfg = New-SyncoraTestConfig
        $cfg['token'] = [ordered]@{ warnDaysBeforeExpiry = 0 }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $script:Server.Tokens[$script:Good] = [DateTime]::UtcNow.AddDays(1)
        Save-TestToken
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        $script:Server.Tokens[$script:Good] = $null
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 0
        @(Get-RunLine | Where-Object { $_.event -eq 'token.expiring' }) | Should -BeNullOrEmpty
        $status = Read-SyncoraStatus -Path $envInfo.StatusPath
        $status.lastRun.Contains('daysToExpiry') | Should -BeFalse
    }

    It 'a file that cannot be decrypted counts as missing (TOKEN_UNREADABLE): <Name>' -TestCases @(
        @{ Name = 'not decryptable'; Text = '<syncoraCredential version="1"><protected>01000000d08c9ddf</protected><serverHost>syncora.example.test</serverHost></syncoraCredential>' }
        @{ Name = 'not XML'; Text = 'garbage' }
        @{ Name = 'another version'; Text = '<syncoraCredential version="2"><protected>FAKEAAAA</protected></syncoraCredential>' }
    ) {
        Write-SyncoraTestFile -Path (Get-SyncoraCredentialPath) -Text $Text
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 3
        $script:Server.Calls | Should -Be 0
        @(Get-RunLine | Where-Object { $_.event -eq 'token.unreadable' })[0].code | Should -Be 'TOKEN_UNREADABLE'
        Set-PromptInput @($script:Good)
        Invoke-SyncoraMain -Quiet | Should -Be 0
        Get-StoredPlain | Should -Be $script:Good
    }

    It 'never sends a token saved for another server' {
        Save-TestToken -ServerHost 'other.example.test'
        Invoke-SyncoraMain -Quiet -NonInteractive | Should -Be 3
        $script:Server.Calls | Should -Be 0
        @(Get-RunLine | Where-Object { $_.event -eq 'token.server_changed' })[0].code | Should -Be 'TOKEN_SERVER_CHANGED'
    }

    It 'test mode never reads the token or calls the session' {
        Save-TestToken
        Mock Invoke-SyncoraSnapshotBuild { @{ ExitCode = 0; Code = 'OK'; Status = @{} } }
        Mock Write-SyncoraTestOutput { }
        Invoke-SyncoraMain -Test -Quiet -NonInteractive -Output (New-Object System.Collections.Generic.List[string]) | Should -Be 0
        Should -Invoke Unprotect-SyncoraSecret -Times 0 -Exactly
        Should -Invoke Invoke-SyncoraHttp -Times 0 -Exactly
        $err = $null
        try { Resolve-SyncoraToken -Context @{ Mode = 'test'; Config = (Get-SyncoraConfigDefault) } } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
    }
}

Describe '-SetToken and -ResetToken (in process)' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Reset-FakeServer
        Set-PromptInput @()
        $script:Messages = New-Object System.Collections.Generic.List[string]
        Mock Protect-SyncoraSecret { 'FAKE' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((Get-SyncoraPlainToken -Token $Secret))) }
        Mock Unprotect-SyncoraSecret { ConvertTo-SyncoraSecureString -Text ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Protected.Substring(4)))) }
        Mock Set-SyncoraFileOwnerOnly { }
        Mock Invoke-SyncoraHttp { Invoke-FakeServer -Uri $Uri -Headers $Headers }
        Mock Read-SyncoraTokenInput { ConvertTo-SyncoraSecureString -Text ([string]$script:Inputs.Dequeue()) }
        Mock Write-SyncoraTokenMessage { $script:Messages.Add($Message) }
        Mock Test-SyncoraInteractive { -not $NonInteractive }
        Mock New-SyncoraOutlookApplication { throw 'Outlook must not be read' }
    }

    It '-SetToken: asks, validates, saves, prints the user and the expiry, exit 0' {
        $script:Server.Tokens[$script:Good] = [DateTime]'2027-01-09T18:00:00Z'
        Set-PromptInput @($script:Bad, $script:Good)
        Invoke-SyncoraMain -SetToken -Quiet | Should -Be 0
        Should -Invoke Read-SyncoraTokenInput -Times 2 -Exactly
        Get-StoredPlain | Should -Be $script:Good
        $done = @($script:Messages | Where-Object { $_ -match '^Token saved for Person A on syncora\.example\.test\. It expires on 2027-01-09' })
        $done.Count | Should -Be 1
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['tokenExpiresAt'] | Should -Match '^2027-01-09T18:00'
        Should -Invoke New-SyncoraOutlookApplication -Times 0 -Exactly
    }

    It '-SetToken replaces a saved token, and saves nothing after 3 failures (exit 3)' {
        Save-TestToken -Token $script:Other
        Set-PromptInput @('nope', $script:Bad, $script:Bad)
        Invoke-SyncoraMain -SetToken -Quiet | Should -Be 3
        Get-StoredPlain | Should -Be $script:Other
        Set-PromptInput @($script:Good)
        Invoke-SyncoraMain -SetToken -Quiet | Should -Be 0
        Get-StoredPlain | Should -Be $script:Good
    }

    It '-SetToken headless: exit 3, no prompt' {
        Invoke-SyncoraMain -SetToken -Quiet -NonInteractive | Should -Be 3
        Should -Invoke Read-SyncoraTokenInput -Times 0 -Exactly
        (Read-SyncoraStatus -Path $envInfo.StatusPath).lastRun['state'] | Should -Be 'token_required'
    }

    It '-SetToken with -WhatIf validates but saves nothing' {
        Set-PromptInput @($script:Good)
        Invoke-SyncoraMain -SetToken -Quiet -Cmdlet (New-FakeCmdlet -Answer $false) | Should -Be 0
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeFalse
        $script:Server.Calls | Should -Be 1
    }

    It '-ResetToken deletes the saved token (exit 0), and says so when there is none' {
        Save-TestToken
        Invoke-SyncoraMain -ResetToken -Quiet -NonInteractive | Should -Be 0
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeFalse
        @(Get-RunLine | Where-Object { $_.event -eq 'token.reset' })[0].status | Should -Be 'deleted'
        Invoke-SyncoraMain -ResetToken -Quiet -NonInteractive | Should -Be 0
        ($script:Messages -join "`n") | Should -Match 'no saved token'
        Should -Invoke Invoke-SyncoraHttp -Times 0 -Exactly
    }

    It '-ResetToken with -WhatIf keeps the token' {
        Save-TestToken
        Invoke-SyncoraMain -ResetToken -Quiet -NonInteractive -Cmdlet (New-FakeCmdlet -Answer $false) | Should -Be 0
        [IO.File]::Exists((Get-SyncoraCredentialPath)) | Should -BeTrue
        @(Get-RunLine | Where-Object { $_.event -eq 'token.reset' })[0].status | Should -Be 'skipped'
    }
}

Describe 'Privacy of the token' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        Reset-FakeServer
        Mock Protect-SyncoraSecret { 'FAKE' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((Get-SyncoraPlainToken -Token $Secret))) }
        Mock Unprotect-SyncoraSecret { ConvertTo-SyncoraSecureString -Text ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Protected.Substring(4)))) }
        Mock Set-SyncoraFileOwnerOnly { }
        Mock Invoke-SyncoraHttp { Invoke-FakeServer -Uri $Uri -Headers $Headers }
        Mock Read-SyncoraTokenInput { ConvertTo-SyncoraSecureString -Text ([string]$script:Inputs.Dequeue()) }
        Mock Test-SyncoraInteractive { $true }
        Mock Invoke-SyncoraSnapshotBuild { @{ ExitCode = 0; Code = 'OK'; Status = @{} } }
    }

    It 'no marker token in a log, status, standard output or standard error (<Name>)' -TestCases @(
        @{ Name = 'rejected then saved'; RunArgs = @{}; Inputs = @('pat_TOKENMARKER0000 x', 'pat_TOKENMARKER0000bad', 'pat_TOKENMARKER0000good'); Setup = { } }
        @{ Name = '-SetToken, expiring'; RunArgs = @{ SetToken = $true }; Inputs = @('pat_TOKENMARKER0000good'); Setup = { $script:Server.Tokens[$script:Good] = [DateTime]::UtcNow.AddDays(2) } }
        @{ Name = 'server down'; RunArgs = @{}; Inputs = @(); Setup = { Save-TestToken; $script:Server.Mode = 'down' } }
        @{ Name = 'three failures'; RunArgs = @{}; Inputs = @('pat_TOKENMARKER0000bad', 'pat_TOKENMARKER0000bad', 'xpat_TOKENMARKER0000'); Setup = { } }
    ) {
        Set-PromptInput $Inputs
        . $Setup
        $out = New-Object System.IO.StringWriter
        $err = New-Object System.IO.StringWriter
        $savedOut = [Console]::Out
        $savedErr = [Console]::Error
        $streams = $null
        try {
            [Console]::SetOut($out)
            [Console]::SetError($err)
            $streams = Invoke-SyncoraMain @RunArgs -LogLevel debug *>&1
        }
        finally {
            [Console]::SetOut($savedOut)
            [Console]::SetError($savedErr)
        }
        $err.ToString() | Should -Match 'Syncora: '
        $files = @(Get-SyncoraTestFileText -Directory $envInfo.Local)
        Assert-NoMarker -Texts $files -Where 'the log, status and credential files'
        Assert-NoMarker -Texts @($out.ToString(), $err.ToString(), (@($streams | ForEach-Object { [string]$_ }) -join "`n")) -Where 'the console output'
    }

    It 'the typed errors and the session result never carry the token' {
        Save-TestToken
        $script:Server.Mode = 'status'
        foreach ($status in @(400, 403, 404, 429, 500)) {
            $script:Server.Status = $status
            $err = $null
            try { Invoke-SyncoraMain -Quiet -NonInteractive | Out-Null } catch { $err = $_ }
            $err | Should -BeNullOrEmpty
        }
        $session = Get-SyncoraSession -Config (Get-SyncoraConfig -Path $envInfo.ConfigPath) -Token (ConvertTo-SyncoraSecureString -Text $script:Good)
        Assert-NoMarker -Texts @((ConvertTo-SyncoraJson -Value $session)) -Where 'the session result'
        Assert-NoMarker -Texts @(Get-SyncoraTestFileText -Directory $envInfo.LogDir) -Where 'the log'
    }
}

Describe 'Token helpers' {
    It 'normalises what was pasted: trims, requires pat_ and no inner space' -TestCases @(
        @{ Text = ' pat_abc '; Reason = 'ok' }
        @{ Text = 'pat_'; Reason = 'format' }
        @{ Text = 'PAT_abc'; Reason = 'format' }
        @{ Text = 'pat_a b'; Reason = 'format' }
        @{ Text = '   '; Reason = 'empty' }
        @{ Text = ''; Reason = 'empty' }
    ) {
        $r = Get-SyncoraNormalizedToken -Secret (ConvertTo-SyncoraSecureString -Text $Text)
        $r.Reason | Should -Be $Reason
        if ($Reason -eq 'ok') { Get-SyncoraPlainToken -Token $r.Token | Should -Be 'pat_abc' }
    }

    It 'refuses to store or read a token without DPAPI (TOKEN_STORE_UNSUPPORTED)' {
        Mock Test-SyncoraDpapiAvailable { $false }
        $err = $null
        try { Protect-SyncoraSecret -Secret (ConvertTo-SyncoraSecureString -Text 'pat_x') } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'TOKEN_STORE_UNSUPPORTED'
        $err = $null
        try { Unprotect-SyncoraSecret -Protected 'abc' } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'TOKEN_STORE_UNSUPPORTED'
        $file = [IO.Path]::Combine($TestDrive, 'acl.txt')
        [IO.File]::WriteAllText($file, 'x')
        { Set-SyncoraFileOwnerOnly -Path $file } | Should -Not -Throw
    }

    It 'computes days to expiry and the warning' {
        $now = [DateTime]::SpecifyKind([DateTime]'2026-12-10T12:00:00', [DateTimeKind]::Utc)
        $e = Get-SyncoraTokenExpiry -Session (New-SessionBody -ExpiresAt $now.AddDays(14)).data -WarnDays 14 -NowUtc $now
        $e.DaysToExpiry | Should -Be 14
        $e.Expiring | Should -BeTrue
        (Get-SyncoraTokenExpiry -Session (New-SessionBody -ExpiresAt $now.AddDays(15)).data -WarnDays 14 -NowUtc $now).Expiring | Should -BeFalse
        $never = Get-SyncoraTokenExpiry -Session (New-SessionBody -ExpiresAt $null).data -WarnDays 14 -NowUtc $now
        $never.ExpiresAt | Should -BeNullOrEmpty
        $never.Expiring | Should -BeFalse
    }

    It 'the credential path is %LOCALAPPDATA%\Syncora\credential.xml' {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Get-SyncoraCredentialPath | Should -Be ([IO.Path]::Combine($envInfo.Local, 'Syncora', 'credential.xml'))
    }
}

Describe 'The session call (fake HTTP layer)' {
    BeforeAll {
        $script:Config = New-FakeConfig @{ 'server.url' = 'https://syncora.example.test/'; sourceId = '3f2504e0-4f89-11d3-9a0c-0305e82c3301' }
    }

    It 'sends GET with the bearer token, the timeout and the proxy' {
        $script:Config['server']['proxy'] = 'http://proxy.example.test:8080'
        Mock Invoke-SyncoraHttp { @{ Status = 200; Headers = @{}; Body = (New-SessionBody -ExpiresAt $null); NetworkError = $null } }
        $r = Get-SyncoraSession -Config $script:Config -Token (ConvertTo-SyncoraSecureString -Text 'pat_abc')
        $r.Ok | Should -BeTrue
        $r.Reason | Should -Be 'ok'
        (Get-SyncoraJsonProperty -Object $r.Session -Path 'source.name') | Should -Be 'Work Outlook'
        Should -Invoke Invoke-SyncoraHttp -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri -eq 'https://syncora.example.test/api/connector/session?sourceId=3f2504e0-4f89-11d3-9a0c-0305e82c3301' -and
            $TimeoutSeconds -eq 60 -and $Proxy -eq 'http://proxy.example.test:8080'
        }
        $script:Config['server']['proxy'] = $null
    }

    It 'maps <Status> <Network> to <Reason>' -TestCases @(
        @{ Status = 200; Network = $null; Body = $null; Reason = 'server_error' }
        @{ Status = 401; Network = $null; Body = $null; Reason = 'unauthorized' }
        @{ Status = 403; Network = $null; Body = $null; Reason = 'forbidden' }
        @{ Status = 404; Network = $null; Body = $null; Reason = 'not_found' }
        @{ Status = 429; Network = $null; Body = $null; Reason = 'rate_limited' }
        @{ Status = 503; Network = $null; Body = $null; Reason = 'server_error' }
        @{ Status = 400; Network = $null; Body = $null; Reason = 'other' }
        @{ Status = 302; Network = $null; Body = $null; Reason = 'other' }
        @{ Status = 0; Network = 'NETWORK_TIMEOUT'; Body = $null; Reason = 'network' }
    ) {
        $script:R = @{ Status = $Status; Headers = @{}; Body = $Body; NetworkError = $Network }
        Mock Invoke-SyncoraHttp { $script:R }
        $r = Get-SyncoraSession -Config $script:Config -Token (ConvertTo-SyncoraSecureString -Text 'pat_abc')
        $r.Reason | Should -Be $Reason
        $r.Ok | Should -BeFalse
        $r.Session | Should -BeNullOrEmpty
    }

    It 'is refused in test mode before any request' {
        Mock Invoke-SyncoraHttp { throw 'NETWORK' }
        $err = $null
        try { Get-SyncoraSession -Config $script:Config -Token (ConvertTo-SyncoraSecureString -Text 'pat_abc') -Context @{ Mode = 'test' } } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
        Should -Invoke Invoke-SyncoraHttp -Times 0 -Exactly
    }
}

Describe 'window.fromServer' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString())
        Initialize-SyncoraLogTarget -Directory $envInfo.LogDir
        Mock Test-SyncoraNewOutlookDefault { $false }
        Mock Test-SyncoraNewOutlookInstalled { $false }
        Mock New-SyncoraOutlookApplication { New-FakeApplication -Namespace (New-FakeNamespace -DefaultCalendar (New-FakeFolder -Name 'Calendar' -Appointments @() -Log (New-FakeLog))) }
    }

    It 'a sync run scans the window the server asks for' {
        $context = @{ Mode = 'sync'; Config = (New-FakeConfig @{}); RunId = [guid]::NewGuid().ToString(); ConnectorVersion = '0.1.0'; Session = (New-SessionBody -ExpiresAt $null).data }
        (Invoke-SyncoraSnapshotBuild -Context $context).ExitCode | Should -Be 0
        $context.Snapshot['window']['start'] | Should -Be '2026-12-03T00:00:00Z'
        $context.Snapshot['window']['end'] | Should -Be '2027-02-09T00:00:00Z'
        $line = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'window.selected' })[0]
        $line.windowSource | Should -Be 'server'
    }

    It 'uses pastDays/futureDays with window.fromServer false, in test mode, or for an unusable server window (<Name>)' -TestCases @(
        @{ Name = 'fromServer false'; Mode = 'sync'; FromServer = $false; Start = '2026-12-03T00:00:00.000Z'; End = '2027-02-09T00:00:00.000Z'; Source = 'local' }
        @{ Name = 'test mode'; Mode = 'test'; FromServer = $true; Start = '2026-12-03T00:00:00.000Z'; End = '2027-02-09T00:00:00.000Z'; Source = $null }
        @{ Name = 'end before start'; Mode = 'sync'; FromServer = $true; Start = '2027-02-09T00:00:00.000Z'; End = '2026-12-03T00:00:00.000Z'; Source = 'local' }
        @{ Name = 'over 400 days'; Mode = 'sync'; FromServer = $true; Start = '2026-01-01T00:00:00.000Z'; End = '2027-03-01T00:00:00.000Z'; Source = 'local' }
    ) {
        $config = New-FakeConfig @{ 'window.fromServer' = $FromServer }
        $context = @{ Mode = $Mode; Config = $config; RunId = [guid]::NewGuid().ToString(); ConnectorVersion = '0.1.0'; Session = (New-SessionBody -ExpiresAt $null -Start $Start -End $End).data }
        $null = Invoke-SyncoraSnapshotBuild -Context $context
        $local = Get-SyncoraScanWindow -Config $config
        $context.Snapshot['window']['start'] | Should -Be (Format-SyncoraUtcInstant -Value $local.Start)
        $lines = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'window.selected' })
        if ($null -eq $Source) { $lines | Should -BeNullOrEmpty }
        else { $lines[0].windowSource | Should -Be $Source }
    }
}

Describe 'The HTTP layer (a local test server)' {
    BeforeAll {
        # A minimal HTTP/1.1 server on a loopback port, in a runspace: one
        # canned response per path; it records what it received.
        $script:Listener = New-Object System.Net.Sockets.TcpListener -ArgumentList ([Net.IPAddress]::Loopback), 0
        $script:Listener.Start()
        $script:Port = $script:Listener.LocalEndpoint.Port
        $script:Received = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        $script:Routes = @{
            '/ok'       = "HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`n`r`n{`"data`":{`"n`":1}}"
            '/denied'   = "HTTP/1.1 401 Unauthorized`r`nContent-Type: application/json`r`n`r`n{`"statusCode`":401,`"message`":`"Unauthorized`"}"
            '/busy'     = "HTTP/1.1 429 Too Many Requests`r`nRetry-After: 7`r`nContent-Type: application/json`r`n`r`n{`"statusCode`":429}"
            '/fail'     = "HTTP/1.1 503 Service Unavailable`r`nContent-Type: text/html`r`n`r`n<html>down</html>"
            '/redirect' = "HTTP/1.1 302 Found`r`nLocation: http://127.0.0.1:9/elsewhere`r`n`r`n"
            '/post'     = "HTTP/1.1 201 Created`r`nContent-Type: application/json`r`n`r`n{`"data`":{`"status`":`"applied`"}}"
        }
        $script:Runspace = [runspacefactory]::CreateRunspace()
        $script:Runspace.Open()
        $script:HttpServer = [powershell]::Create()
        $script:HttpServer.Runspace = $script:Runspace
        [void]$script:HttpServer.AddScript({
                param($Listener, $Routes, $Received)
                while ($true) {
                    try { $client = $Listener.AcceptTcpClient() } catch { break }
                    try {
                        $stream = $client.GetStream()
                        $reader = New-Object System.IO.StreamReader -ArgumentList $stream, ([Text.Encoding]::ASCII)
                        $requestLine = $reader.ReadLine()
                        $headers = @{}
                        while ($true) {
                            $line = $reader.ReadLine()
                            if ([string]::IsNullOrEmpty($line)) { break }
                            $i = $line.IndexOf(':')
                            if ($i -gt 0) { $headers[$line.Substring(0, $i).Trim().ToLowerInvariant()] = $line.Substring($i + 1).Trim() }
                        }
                        $body = ''
                        if ($headers.ContainsKey('content-length')) {
                            $buffer = New-Object char[] ([int]$headers['content-length'])
                            $read = 0
                            while ($read -lt $buffer.Length) { $n = $reader.Read($buffer, $read, $buffer.Length - $read); if ($n -le 0) { break }; $read += $n }
                            $body = New-Object string -ArgumentList $buffer, 0, $read
                        }
                        $parts = $requestLine.Split(' ')
                        [void]$Received.Add(@{ Method = $parts[0]; Path = $parts[1]; Headers = $headers; Body = $body })
                        $response = $Routes[$parts[1].Split('?')[0]]
                        if ($null -eq $response) { $response = "HTTP/1.1 404 Not Found`r`n`r`n" }
                        $split = $response.IndexOf("`r`n`r`n")
                        $content = $response.Substring($split + 4)
                        $head = $response.Substring(0, $split) + "`r`nContent-Length: " + [Text.Encoding]::UTF8.GetByteCount($content) + "`r`nConnection: close`r`n`r`n"
                        $bytes = [Text.Encoding]::UTF8.GetBytes($head + $content)
                        $stream.Write($bytes, 0, $bytes.Length)
                        $stream.Flush()
                    }
                    catch { $null = $_ }
                    finally { $client.Close() }
                }
            }).AddArgument($script:Listener).AddArgument($script:Routes).AddArgument($script:Received)
        $script:ServerHandle = $script:HttpServer.BeginInvoke()
        $script:Base = 'http://127.0.0.1:{0}' -f $script:Port
        $script:SavedNoProxy = $env:NO_PROXY
        $script:SavedNoProxyLower = $env:no_proxy
        $env:NO_PROXY = '127.0.0.1,localhost'
        $env:no_proxy = '127.0.0.1,localhost'
        $script:SyncoraNetworkDenied = $false
    }

    AfterAll {
        $env:NO_PROXY = $script:SavedNoProxy
        $env:no_proxy = $script:SavedNoProxyLower
        try { $script:Listener.Stop() } catch { $null = $_ }
        try { $script:HttpServer.Stop(); $script:HttpServer.Dispose(); $script:Runspace.Dispose() } catch { $null = $_ }
    }

    BeforeEach {
        $script:Received.Clear()
    }

    It 'a 200 with JSON: status, parsed body, the User-Agent and headers sent' {
        $r = Invoke-SyncoraHttp -Method GET -Uri ($script:Base + '/ok?sourceId=x') -Headers @{ Authorization = 'Bearer pat_abc' } -TimeoutSeconds 10 -Context @{ Mode = 'sync'; ConnectorVersion = '0.1.0' }
        $r.Status | Should -Be 200
        $r.NetworkError | Should -BeNullOrEmpty
        $r.Body.data.n | Should -Be 1
        $script:Received.Count | Should -Be 1
        $script:Received[0].Headers['authorization'] | Should -Be 'Bearer pat_abc'
        $script:Received[0].Headers['user-agent'] | Should -Match '^SyncoraConnector/0\.1\.0 \(PowerShell [0-9.]+'
        $script:Received[0].Headers['accept'] | Should -Be 'application/json'
    }

    It 'never throws for an HTTP error status: <Path> gives <Status>' -TestCases @(
        @{ Path = '/denied'; Status = 401 }
        @{ Path = '/busy'; Status = 429 }
        @{ Path = '/fail'; Status = 503 }
        @{ Path = '/missing'; Status = 404 }
    ) {
        $r = Invoke-SyncoraHttp -Method GET -Uri ($script:Base + $Path) -TimeoutSeconds 10
        $r.Status | Should -Be $Status
        $r.NetworkError | Should -BeNullOrEmpty
        if ($Status -eq 429) { $r.Headers['retry-after'] | Should -Be '7' }
        if ($Status -eq 401) { $r.Body.statusCode | Should -Be 401 }
        if ($Status -eq 503) { $r.Body | Should -BeNullOrEmpty }
    }

    It 'does not follow a redirect (the token never goes elsewhere)' {
        $r = Invoke-SyncoraHttp -Method GET -Uri ($script:Base + '/redirect') -Headers @{ Authorization = 'Bearer pat_abc' } -TimeoutSeconds 10
        $r.Status | Should -Be 302
        $script:Received.Count | Should -Be 1
    }

    It 'POSTs a JSON body with its length and extra headers' {
        $r = Invoke-SyncoraHttp -Method POST -Uri ($script:Base + '/post') -Headers @{ 'Idempotency-Key' = 'k-12345678' } -Body '{"a":"b"}' -TimeoutSeconds 10
        $r.Status | Should -Be 201
        $r.Body.data.status | Should -Be 'applied'
        $script:Received[0].Method | Should -Be 'POST'
        $script:Received[0].Headers['idempotency-key'] | Should -Be 'k-12345678'
        $script:Received[0].Headers['content-type'] | Should -Match '^application/json'
        $script:Received[0].Headers['content-length'] | Should -Be '9'
        $script:Received[0].Body | Should -Be '{"a":"b"}'
    }

    It 'a closed port is a NETWORK_* code, not an exception' {
        $closed = New-Object System.Net.Sockets.TcpListener -ArgumentList ([Net.IPAddress]::Loopback), 0
        $closed.Start()
        $port = $closed.LocalEndpoint.Port
        $closed.Stop()
        $r = Invoke-SyncoraHttp -Method GET -Uri ('http://127.0.0.1:{0}/x' -f $port) -TimeoutSeconds 10
        $r.Status | Should -Be 0
        $r.NetworkError | Should -Match '^NETWORK_[A-Z]+$'
    }

    It 'logs the host, the status and the duration only' {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString()) -Level debug
        Initialize-SyncoraLogTarget -Directory $envInfo.LogDir -Level debug
        $null = Invoke-SyncoraHttp -Method GET -Uri ($script:Base + '/denied?token=pat_TOKENMARKER0000') -Headers @{ Authorization = 'Bearer pat_TOKENMARKER0000' } -TimeoutSeconds 10
        $line = @(Get-SyncoraTestLogLine -Directory $envInfo.LogDir | Where-Object { $_.event -eq 'http.response' })[0]
        $line.serverHost | Should -Be ('127.0.0.1:{0}' -f $script:Port)
        $line.httpStatus | Should -Be 401
        Assert-NoMarker -Texts (Get-SyncoraTestFileText -Directory $envInfo.LogDir) -Where 'the log'
        (Get-SyncoraTestFileText -Directory $envInfo.LogDir) -join '' | Should -Not -Match '/denied'
    }

    It 'is refused in test mode' {
        $err = $null
        try { Invoke-SyncoraHttp -Method GET -Uri ($script:Base + '/ok') -Context @{ Mode = 'test' } } catch { $err = $_ }
        (Get-SyncoraErrorInfo -ErrorRecord $err).Code | Should -Be 'NETWORK_IN_TEST_MODE'
        $script:Received.Count | Should -Be 0
    }
}

Describe 'DPAPI and the file ACL (Windows only)' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'round-trips a token through DPAPI (CurrentUser)' -Skip:(-not $IsWindowsLike) {
        $protected = Protect-SyncoraSecret -Secret (ConvertTo-SyncoraSecureString -Text 'pat_TOKENMARKER0000win')
        $protected.Contains('TOKENMARKER') | Should -BeFalse
        # DPAPI blobs start with the DPAPI provider's version header (01000000d08c9ddf...).
        $protected | Should -Match '^01000000d08c9ddf'
        Get-SyncoraPlainToken -Token (Unprotect-SyncoraSecret -Protected $protected) | Should -Be 'pat_TOKENMARKER0000win'
    }

    It 'saves credential.xml as an envelope without the token text, readable back' -Skip:(-not $IsWindowsLike) {
        $null = Save-SyncoraToken -Token (ConvertTo-SyncoraSecureString -Text 'pat_TOKENMARKER0000win') -ServerHost 'syncora.example.test' -Confirm:$false
        $path = Get-SyncoraCredentialPath
        $text = [IO.File]::ReadAllText($path)
        $text | Should -Match '<syncoraCredential version="1">'
        $text.Contains('pat_') | Should -BeFalse
        $text.Contains('TOKENMARKER') | Should -BeFalse
        $stored = Read-SyncoraStoredToken -ServerHost 'syncora.example.test'
        Get-SyncoraPlainToken -Token $stored.Token | Should -Be 'pat_TOKENMARKER0000win'
    }

    It 'restricts credential.xml to the current user, without inheritance' -Skip:(-not $IsWindowsLike) {
        $null = Save-SyncoraToken -Token (ConvertTo-SyncoraSecureString -Text 'pat_x1') -ServerHost 'syncora.example.test' -Confirm:$false
        $acl = Get-Acl -LiteralPath (Get-SyncoraCredentialPath)
        $acl.AreAccessRulesProtected | Should -BeTrue
        $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
        $rules.Count | Should -Be 1
        $rules[0].IdentityReference.Value | Should -Be ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $rules[0].AccessControlType | Should -Be 'Allow'
        $rules[0].IsInherited | Should -BeFalse
        ($rules[0].FileSystemRights -band [System.Security.AccessControl.FileSystemRights]::FullControl) | Should -Be ([System.Security.AccessControl.FileSystemRights]::FullControl)
    }

    It 'a blob protected for another user or machine is unreadable (counts as missing)' -Skip:(-not $IsWindowsLike) {
        # A syntactically valid DPAPI blob that this user's keys cannot open.
        Write-SyncoraTestFile -Path (Get-SyncoraCredentialPath) -Text ('<syncoraCredential version="1"><protected>01000000d08c9ddf0115d1118c7a00c04fc297eb' + ('00' * 120) + '</protected><serverHost>syncora.example.test</serverHost></syncoraCredential>')
        Initialize-SyncoraLog -RunId ([guid]::NewGuid().ToString())
        (Read-SyncoraStoredToken -ServerHost 'syncora.example.test').Reason | Should -Be 'unreadable'
    }
}
