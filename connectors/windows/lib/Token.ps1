# The personal access token of the Syncora Windows connector (issue #24).
#
# Windows PowerShell 5.1 and PowerShell 7.
#
# Storage: %LOCALAPPDATA%\Syncora\credential.xml, a small XML envelope
#   <syncoraCredential version="1"><protected>...</protected><savedAt>...</savedAt>
#   <serverHost>...</serverHost><expiresAt>...</expiresAt></syncoraCredential>
# where "protected" is ConvertFrom-SecureString's output: DPAPI with the
# CurrentUser scope on Windows, so only this Windows user on this machine can
# decrypt it. The file's ACL is reduced to the current user (no inheritance).
# The token text is never in the envelope, config.json, an environment
# variable, a log, status.json or an error message.
#
# PowerShell 7 on Linux or macOS has no DPAPI (ConvertFrom-SecureString
# without a key is not encryption there), so the connector refuses to store
# or read a token outside Windows (TOKEN_STORE_UNSUPPORTED). Tests mock
# Protect-SyncoraSecret, Unprotect-SyncoraSecret and Set-SyncoraFileOwnerOnly.
#
# Start-up (sync mode, before Outlook is read): load the token; call the
# session; 200 uses it (warning near expiry); 401 or no token prompts in an
# interactive run (3 attempts) and ends a headless run with exit 3; a network
# failure keeps the token and ends the run with exit 5.

$script:SyncoraTokenPrefix = 'pat_'
$script:SyncoraTokenAttempts = 3
$script:SyncoraCredentialVersion = 1

function Get-SyncoraCredentialPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [IO.Path]::Combine((Get-SyncoraLocalDataDirectory), 'credential.xml')
}

function Test-SyncoraDpapiAvailable {
    # DPAPI exists on Windows only (Windows PowerShell 5.1, or PowerShell 7 on Windows).
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if ($PSVersionTable.PSEdition -eq 'Desktop') { return $true }
    return ((Test-Path -Path 'variable:IsWindows') -and [bool](Get-Variable -Name IsWindows -ValueOnly))
}

function New-SyncoraTokenStoreError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param()
    return (New-SyncoraError -Code 'TOKEN_STORE_UNSUPPORTED' -Exit $SyncoraExit.Unexpected -Message 'The token can be stored only on Windows (DPAPI). The connector runs on Windows PowerShell 5.1 or PowerShell 7 for Windows.')
}

function Protect-SyncoraSecret {
    <#
    .SYNOPSIS
    The DPAPI (CurrentUser) protected form of a SecureString, as text.
    Throws TOKEN_STORE_UNSUPPORTED outside Windows.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][System.Security.SecureString]$Secret)

    if (-not (Test-SyncoraDpapiAvailable)) { throw (New-SyncoraTokenStoreError) }
    return (ConvertFrom-SecureString -SecureString $Secret)
}

function Unprotect-SyncoraSecret {
    <#
    .SYNOPSIS
    The SecureString from Protect-SyncoraSecret's text. Throws when it cannot
    be decrypted (another user, another machine, a damaged file) and outside Windows.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.SecureString])]
    param([Parameter(Mandatory = $true)][string]$Protected)

    if (-not (Test-SyncoraDpapiAvailable)) { throw (New-SyncoraTokenStoreError) }
    return (ConvertTo-SecureString -String $Protected -ErrorAction Stop)
}

function Set-SyncoraFileOwnerOnly {
    <#
    .SYNOPSIS
    Reduces a file's ACL to one rule: the current user, FullControl, with
    inheritance removed. Windows only; nothing elsewhere.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-SyncoraDpapiAvailable)) { return }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Restrict access to the current user')) { return }
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($rule) }
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule -ArgumentList $sid, ([System.Security.AccessControl.FileSystemRights]::FullControl), ([System.Security.AccessControl.AccessControlType]::Allow)))
    Set-Acl -LiteralPath $Path -AclObject $acl -WhatIf:$false -Confirm:$false
}

function Read-SyncoraTokenInput {
    <#
    .SYNOPSIS
    Asks the person at the console for the token (masked). The prompt goes to
    the host, never to standard output.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.SecureString])]
    param([Parameter(Mandatory = $true)][string]$Prompt)

    return (Read-Host -Prompt $Prompt -AsSecureString)
}

function Write-SyncoraTokenMessage {
    <#
    .SYNOPSIS
    A message for the person at the console, on standard error (standard
    output is for data). Never logged. Nothing with -Quiet.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Message, $Context = $null)

    if ($null -ne $Context -and $Context -is [System.Collections.IDictionary] -and $Context.Contains('Quiet') -and $Context['Quiet']) { return }
    try { [Console]::Error.WriteLine('Syncora: ' + $Message) } catch { $null = $_ }
}

function ConvertTo-SyncoraSecureString {
    # A read-only SecureString from text (no ConvertTo-SecureString -AsPlainText).
    [CmdletBinding()]
    [OutputType([System.Security.SecureString])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    $secure = New-Object System.Security.SecureString
    foreach ($ch in $Text.ToCharArray()) { $secure.AppendChar($ch) }
    $secure.MakeReadOnly()
    return $secure
}

function Get-SyncoraPlainToken {
    <#
    .SYNOPSIS
    The token's text, for the Authorization header only, at the last moment.
    Never store, log or print the result.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][System.Security.SecureString]$Token)

    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($Token)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringUni($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($pointer)
    }
}

function Get-SyncoraNormalizedToken {
    <#
    .SYNOPSIS
    Trims what was pasted. Returns @{ Token = <SecureString or $null>; Reason =
    ok | empty | format }; format when it does not start with pat_ (checked
    before any call to the server).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()][System.Security.SecureString]$Secret)

    if ($null -eq $Secret -or $Secret.Length -eq 0) { return @{ Token = $null; Reason = 'empty' } }
    $plain = (Get-SyncoraPlainToken -Token $Secret).Trim()
    try {
        if (-not $plain) { return @{ Token = $null; Reason = 'empty' } }
        if (-not $plain.StartsWith($script:SyncoraTokenPrefix, [StringComparison]::Ordinal) -or $plain.Length -le $script:SyncoraTokenPrefix.Length -or $plain -match '\s') {
            return @{ Token = $null; Reason = 'format' }
        }
        return @{ Token = (ConvertTo-SyncoraSecureString -Text $plain); Reason = 'ok' }
    }
    finally {
        $plain = $null
    }
}

function Get-SyncoraServerHost {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Config)

    $url = [string]$Config['server']['url']
    if (-not $url) { return '' }
    return ([Uri]$url).Authority.ToLowerInvariant()
}

function Read-SyncoraTokenEnvelope {
    <#
    .SYNOPSIS
    Reads credential.xml. Returns $null when it does not exist, the string
    'unreadable' when it is not a version 1 envelope, else @{ Protected;
    SavedAt; ServerHost; ExpiresAt (UTC DateTime or $null) }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable], [string])]
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not [IO.File]::Exists($Path)) { return $null }
    try {
        $document = New-Object System.Xml.XmlDocument
        $document.XmlResolver = $null
        $document.LoadXml([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8))
        $root = $document.DocumentElement
        if ($null -eq $root -or $root.Name -cne 'syncoraCredential' -or $root.GetAttribute('version') -ne [string]$script:SyncoraCredentialVersion) { return 'unreadable' }
        $values = @{}
        foreach ($name in @('protected', 'savedAt', 'serverHost', 'expiresAt')) {
            $node = $root.SelectSingleNode($name)
            $values[$name] = ''
            if ($null -ne $node) { $values[$name] = [string]$node.InnerText }
        }
        if (-not $values['protected']) { return 'unreadable' }
        return @{
            Protected  = $values['protected']
            SavedAt    = $values['savedAt']
            ServerHost = $values['serverHost'].ToLowerInvariant()
            ExpiresAt  = (ConvertTo-SyncoraUtcDateTime -Value $values['expiresAt'])
        }
    }
    catch {
        return 'unreadable'
    }
}

function Save-SyncoraTokenEnvelope {
    <#
    .SYNOPSIS
    Writes credential.xml (atomically: a temporary file, restricted to the
    current user before the protected token is written, then moved into place).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Protected,
        [Parameter(Mandatory = $true)][string]$ServerHost,
        [AllowNull()] $ExpiresAt = $null
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Save the Syncora token')) { return }
    $expires = ''
    if ($null -ne $ExpiresAt) { $expires = Format-SyncoraTimestamp -Value $ExpiresAt }
    $xml = '<?xml version="1.0" encoding="utf-8"?>' + "`n" +
    '<syncoraCredential version="' + $script:SyncoraCredentialVersion + '">' + "`n" +
    '  <protected>' + [Security.SecurityElement]::Escape($Protected) + '</protected>' + "`n" +
    '  <savedAt>' + (Format-SyncoraTimestamp -Value ([DateTime]::UtcNow)) + '</savedAt>' + "`n" +
    '  <serverHost>' + [Security.SecurityElement]::Escape($ServerHost) + '</serverHost>' + "`n" +
    '  <expiresAt>' + $expires + '</expiresAt>' + "`n" +
    '</syncoraCredential>' + "`n"

    $directory = [IO.Path]::GetDirectoryName($Path)
    [void][IO.Directory]::CreateDirectory($directory)
    $temp = [IO.Path]::Combine($directory, ('credential.' + [guid]::NewGuid().ToString('N') + '.tmp'))
    $encoding = New-Object System.Text.UTF8Encoding $false
    try {
        [IO.File]::WriteAllText($temp, '', $encoding)
        Set-SyncoraFileOwnerOnly -Path $temp -WhatIf:$false -Confirm:$false
        [IO.File]::WriteAllText($temp, $xml, $encoding)
        if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
        [IO.File]::Move($temp, $Path)
    }
    finally {
        if ([IO.File]::Exists($temp)) { try { [IO.File]::Delete($temp) } catch { $null = $_ } }
    }
}

function Save-SyncoraToken {
    <#
    .SYNOPSIS
    Protects (DPAPI) and saves a validated token for the configured server.
    Returns $true when saved.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Token,
        [Parameter(Mandatory = $true)][string]$ServerHost,
        [AllowNull()] $ExpiresAt = $null,
        [string]$Path = (Get-SyncoraCredentialPath)
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Save the Syncora token')) { return $false }
    $protected = Protect-SyncoraSecret -Secret $Token
    Save-SyncoraTokenEnvelope -Path $Path -Protected $protected -ServerHost $ServerHost -ExpiresAt $ExpiresAt -WhatIf:$false -Confirm:$false
    return $true
}

function Read-SyncoraStoredToken {
    <#
    .SYNOPSIS
    The saved token. Returns @{ Token (SecureString or $null); Reason (ok,
    missing, unreadable, server_changed, format); ExpiresAt (last known, UTC,
    or $null); Envelope }. A file that cannot be decrypted counts as missing
    (logged TOKEN_UNREADABLE); so does a token saved for another server, which
    is never sent to this one.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)][string]$ServerHost, [string]$Path = (Get-SyncoraCredentialPath))

    $envelope = Read-SyncoraTokenEnvelope -Path $Path
    if ($null -eq $envelope) { return @{ Token = $null; Reason = 'missing'; ExpiresAt = $null; Envelope = $null } }
    if ($envelope -is [string]) {
        Write-SyncoraLog -Event 'token.unreadable' -Level 'warn' -Data @{ code = 'TOKEN_UNREADABLE' }
        return @{ Token = $null; Reason = 'unreadable'; ExpiresAt = $null; Envelope = $null }
    }
    if ($envelope.ServerHost -ne $ServerHost) {
        Write-SyncoraLog -Event 'token.server_changed' -Level 'warn' -Data @{ code = 'TOKEN_SERVER_CHANGED'; serverHost = $ServerHost }
        return @{ Token = $null; Reason = 'server_changed'; ExpiresAt = $null; Envelope = $envelope }
    }
    $secret = $null
    try {
        $secret = Unprotect-SyncoraSecret -Protected $envelope.Protected
    }
    catch {
        Write-SyncoraLog -Event 'token.unreadable' -Level 'warn' -Data @{ code = 'TOKEN_UNREADABLE' }
        return @{ Token = $null; Reason = 'unreadable'; ExpiresAt = $envelope.ExpiresAt; Envelope = $envelope }
    }
    $normalized = Get-SyncoraNormalizedToken -Secret $secret
    if ($normalized.Reason -ne 'ok') {
        Write-SyncoraLog -Event 'token.unreadable' -Level 'warn' -Data @{ code = 'TOKEN_FORMAT_INVALID' }
        return @{ Token = $null; Reason = 'format'; ExpiresAt = $envelope.ExpiresAt; Envelope = $envelope }
    }
    return @{ Token = $normalized.Token; Reason = 'ok'; ExpiresAt = $envelope.ExpiresAt; Envelope = $envelope }
}

function Remove-SyncoraStoredToken {
    <#
    .SYNOPSIS
    Deletes credential.xml. Returns deleted, absent or skipped (-WhatIf).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param([string]$Path = (Get-SyncoraCredentialPath))

    if (-not [IO.File]::Exists($Path)) { return 'absent' }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Delete the saved Syncora token')) { return 'skipped' }
    [IO.File]::Delete($Path)
    return 'deleted'
}

function Get-SyncoraContextUtcNow {
    # The run's clock as UTC: $Context.Now (local wall clock, tests) or now.
    [CmdletBinding()]
    [OutputType([DateTime])]
    param($Context = $null)

    if ($null -ne $Context -and $Context -is [System.Collections.IDictionary] -and $Context.Contains('Now') -and $null -ne $Context['Now']) {
        $zone = [TimeZoneInfo]::Local
        if ($Context.Contains('TimeZone') -and $null -ne $Context['TimeZone']) { $zone = $Context['TimeZone'] }
        return [TimeZoneInfo]::ConvertTimeToUtc([DateTime]::SpecifyKind([DateTime]$Context['Now'], [DateTimeKind]::Unspecified), $zone)
    }
    return [DateTime]::UtcNow
}

function Get-SyncoraTokenExpiry {
    <#
    .SYNOPSIS
    The token's expiry facts from a session: @{ ExpiresAt (UTC or $null for a
    token that never expires); DaysToExpiry; Expiring (within warnDays) }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()] $Session, [int]$WarnDays = 14, [DateTime]$NowUtc = [DateTime]::UtcNow)

    $expires = ConvertTo-SyncoraUtcDateTime -Value (Get-SyncoraJsonProperty -Object $Session -Path 'credential.expiresAt')
    if ($null -eq $expires) { return @{ ExpiresAt = $null; DaysToExpiry = $null; Expiring = $false } }
    $left = $expires - $NowUtc
    $days = [int][Math]::Floor($left.TotalDays)
    return @{ ExpiresAt = $expires; DaysToExpiry = $days; Expiring = ($WarnDays -gt 0 -and $left.TotalDays -le $WarnDays) }
}

function Get-SyncoraTokenUrl {
    # Where the person makes a token: <server>/settings/tokens (the web app's route).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Config)
    return (([string]$Config['server']['url']).TrimEnd('/') + '/settings/tokens')
}

function New-SyncoraSessionError {
    <#
    .SYNOPSIS
    The typed error for a session call that did not answer 200 or 401:
    exit 5 (network, 5xx, 429; the token is kept) or exit 6 (403, 404, other 4xx).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param([Parameter(Mandatory = $true)] $Response, [Parameter(Mandatory = $true)] $Config)

    $serverHost = Get-SyncoraServerHost -Config $Config
    $data = @{ status = [string]$Response.Reason; httpStatus = [int]$Response.Status }
    if ($Response.Contains('NetworkError') -and $Response.NetworkError) { $data['code'] = [string]$Response.NetworkError }
    $data['serverHost'] = $serverHost
    Write-SyncoraLog -Event 'session.failed' -Level 'error' -Data $data

    switch ([string]$Response.Reason) {
        'forbidden' {
            return (New-SyncoraError -Code 'TOKEN_FORBIDDEN' -Exit $SyncoraExit.SnapshotRefused -Message ('The server refused the token for this source (HTTP 403): it needs calendar:write, which the contributor and organization admin roles carry. Make a new token at {0}.' -f (Get-SyncoraTokenUrl -Config $Config)))
        }
        'not_found' {
            return (New-SyncoraError -Code 'SOURCE_NOT_FOUND' -Exit $SyncoraExit.SnapshotRefused -Message 'The server does not know the configured sourceId, or it belongs to another user (HTTP 404). Check sourceId in the configuration against Sources in the Syncora web app.')
        }
        'other' {
            return (New-SyncoraError -Code 'SESSION_REFUSED' -Exit $SyncoraExit.SnapshotRefused -Message ('The server refused the session call (HTTP {0}).' -f [int]$Response.Status))
        }
    }
    $what = 'a network error'
    if ($Response.Reason -eq 'server_error') { $what = ('HTTP {0}' -f [int]$Response.Status) }
    if ($Response.Reason -eq 'rate_limited') { $what = 'HTTP 429, too many requests' }
    if ($Response.Status -eq 200) { $what = 'an answer that is not a session' }
    return (New-SyncoraError -Code 'SERVER_UNREACHABLE' -Exit $SyncoraExit.ServerUnreachable -Message ('The Syncora server {0} could not be reached ({1}). The saved token is kept; the next run tries again.' -f $serverHost, $what))
}

function Request-SyncoraTokenInteractive {
    <#
    .SYNOPSIS
    Asks for a token (3 attempts), checks its format, validates it with the
    session call. Returns @{ Token; Session } or $null after 3 failures.
    Throws the session error (exit 5 or 6) when the server cannot answer.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context)

    $config = $Context['Config']
    $prompt = 'Paste a personal access token from ' + (Get-SyncoraTokenUrl -Config $config)
    for ($attempt = 1; $attempt -le $script:SyncoraTokenAttempts; $attempt++) {
        $secret = Read-SyncoraTokenInput -Prompt $prompt
        $normalized = Get-SyncoraNormalizedToken -Secret $secret
        if ($normalized.Reason -eq 'empty') {
            Write-SyncoraLog -Event 'token.prompt' -Level 'warn' -Data @{ code = 'TOKEN_EMPTY'; attempt = $attempt }
            Write-SyncoraTokenMessage -Context $Context -Message 'Nothing was pasted.'
            continue
        }
        if ($normalized.Reason -eq 'format') {
            Write-SyncoraLog -Event 'token.prompt' -Level 'warn' -Data @{ code = 'TOKEN_FORMAT_INVALID'; attempt = $attempt }
            Write-SyncoraTokenMessage -Context $Context -Message 'That is not a personal access token: it starts with pat_.'
            continue
        }
        $response = Get-SyncoraSession -Config $config -Token $normalized.Token -Context $Context
        if ($response.Ok) {
            Write-SyncoraLog -Event 'token.prompt' -Level 'info' -Data @{ code = 'TOKEN_ACCEPTED'; attempt = $attempt; httpStatus = $response.Status }
            return @{ Token = $normalized.Token; Session = $response.Session }
        }
        if ($response.Reason -eq 'unauthorized') {
            Write-SyncoraLog -Event 'token.prompt' -Level 'warn' -Data @{ code = 'TOKEN_REJECTED'; attempt = $attempt; httpStatus = $response.Status }
            Write-SyncoraTokenMessage -Context $Context -Message 'The server did not accept that token (invalid, expired or revoked).'
            continue
        }
        throw (New-SyncoraSessionError -Response $response -Config $config)
    }
    return $null
}

function New-SyncoraTokenRequiredResult {
    # The pipeline's result when no valid token is available: exit 3, state token_required.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)][string]$Code, [AllowNull()] $ExpiresAt = $null)

    $status = @{ state = 'token_required' }
    if ($null -ne $ExpiresAt) { $status['tokenExpiresAt'] = $ExpiresAt }
    return @{ ExitCode = $SyncoraExit.TokenInvalid; Code = $Code; Status = $status }
}

function Register-SyncoraSessionToken {
    <#
    .SYNOPSIS
    Puts a validated token and its session on the context, records its expiry
    (status fields, the envelope) and warns when it expires soon.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Context,
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Token,
        [Parameter(Mandatory = $true)] $Session
    )

    $config = $Context['Config']
    $Context['Token'] = $Token
    $Context['Session'] = $Session
    $expiry = Get-SyncoraTokenExpiry -Session $Session -WarnDays ([int]$config['token']['warnDaysBeforeExpiry']) -NowUtc (Get-SyncoraContextUtcNow -Context $Context)
    $Context['TokenExpiry'] = $expiry
    $status = @{}
    if ($null -ne $expiry.ExpiresAt) {
        $status['tokenExpiresAt'] = $expiry.ExpiresAt
        $status['daysToExpiry'] = $expiry.DaysToExpiry
    }
    $Context['TokenStatus'] = $status
    Write-SyncoraLog -Event 'token.valid' -Level 'info' -Data $status
    if ($expiry.Expiring) {
        Write-SyncoraLog -Event 'token.expiring' -Level 'warn' -Data @{ code = 'TOKEN_EXPIRING'; tokenExpiresAt = $expiry.ExpiresAt; daysToExpiry = $expiry.DaysToExpiry }
        if ((Get-SyncoraValue -Map $Context -Name 'Interactive' -Default $false) -and $Context['Mode'] -ne 'set_token') {
            Write-SyncoraTokenMessage -Context $Context -Message ('The token expires on {0} ({1} day(s)). Make a new one at {2} and run with -SetToken.' -f $expiry.ExpiresAt.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), $expiry.DaysToExpiry, (Get-SyncoraTokenUrl -Config $config))
        }
    }
}

function Resolve-SyncoraToken {
    <#
    .SYNOPSIS
    sync mode, before Outlook is read: the start-up flow of issue #24.

    .OUTPUTS
    $null when a valid token is on $Context.Token (a SecureString; use
    Get-SyncoraPlainToken at the moment of a request), its session on
    $Context.Session and its status fields on $Context.TokenStatus. Otherwise
    the pipeline result to return (exit 3, state token_required). Throws exit 5
    (network: the token is kept) or 6 (403, 404).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Context)

    Assert-SyncoraNetworkAllowed -Context $Context
    $config = $Context['Config']
    $serverHost = Get-SyncoraServerHost -Config $config
    $interactive = [bool](Get-SyncoraValue -Map $Context -Name 'Interactive' -Default $false)
    $path = Get-SyncoraCredentialPath
    $nowUtc = Get-SyncoraContextUtcNow -Context $Context

    $stored = Read-SyncoraStoredToken -ServerHost $serverHost -Path $path
    $code = 'TOKEN_REQUIRED'
    if ($null -ne $stored.Token) {
        $response = Get-SyncoraSession -Config $config -Token $stored.Token -Context $Context
        if ($response.Ok) {
            Register-SyncoraSessionToken -Context $Context -Token $stored.Token -Session $response.Session
            $known = $Context['TokenExpiry'].ExpiresAt
            if ($known -ne $stored.ExpiresAt -and (Test-SyncoraShouldProcess -Context $Context -Target $path -Action 'Record the token''s expiry')) {
                # Keep the last known expiry next to the token (TOKEN_EXPIRED later).
                try {
                    Save-SyncoraTokenEnvelope -Path $path -Protected $stored.Envelope.Protected -ServerHost $serverHost -ExpiresAt $known -WhatIf:$false -Confirm:$false
                }
                catch {
                    Write-SyncoraLog -Event 'token.envelope' -Level 'debug' -Data @{ code = 'TOKEN_ENVELOPE_NOT_UPDATED' }
                }
            }
            return $null
        }
        if ($response.Reason -ne 'unauthorized') {
            # Network, 5xx, 429: the token is kept. 403, 404: a token or configuration problem to fix.
            throw (New-SyncoraSessionError -Response $response -Config $config)
        }
        $code = 'TOKEN_REJECTED'
        if ($null -ne $stored.ExpiresAt -and $stored.ExpiresAt -le $nowUtc) { $code = 'TOKEN_EXPIRED' }
        Write-SyncoraLog -Event 'token.rejected' -Level 'warn' -Data @{ code = $code; httpStatus = $response.Status }
    }

    if (-not $interactive) {
        Write-SyncoraLog -Event 'token.required' -Level 'error' -Data @{ code = $code }
        $why = 'No saved token for this Windows user.'
        if ($code -eq 'TOKEN_REJECTED') { $why = 'The server did not accept the saved token (invalid, expired or revoked).' }
        if ($code -eq 'TOKEN_EXPIRED') { $why = 'The saved token has expired.' }
        Write-SyncoraTokenMessage -Context $Context -Message ($why + ' Run Invoke-SyncoraSync.ps1 -SetToken in a console as this user, with a token from ' + (Get-SyncoraTokenUrl -Config $config) + '.')
        return (New-SyncoraTokenRequiredResult -Code $code -ExpiresAt $stored.ExpiresAt)
    }

    if ($code -eq 'TOKEN_REJECTED') { Write-SyncoraTokenMessage -Context $Context -Message 'The server did not accept the saved token (invalid, expired or revoked).' }
    elseif ($code -eq 'TOKEN_EXPIRED') { Write-SyncoraTokenMessage -Context $Context -Message 'The saved token has expired.' }
    else { Write-SyncoraTokenMessage -Context $Context -Message 'No saved token for this Windows user.' }

    $entered = Request-SyncoraTokenInteractive -Context $Context
    if ($null -eq $entered) {
        Write-SyncoraLog -Event 'token.required' -Level 'error' -Data @{ code = 'TOKEN_REQUIRED' }
        Write-SyncoraTokenMessage -Context $Context -Message ('No valid token after {0} attempts.' -f $script:SyncoraTokenAttempts)
        return (New-SyncoraTokenRequiredResult -Code 'TOKEN_REQUIRED')
    }
    Register-SyncoraSessionToken -Context $Context -Token $entered.Token -Session $entered.Session
    if ((Test-SyncoraShouldProcess -Context $Context -Target $path -Action 'Save the Syncora token') -and (Save-SyncoraToken -Token $entered.Token -ServerHost $serverHost -ExpiresAt $Context['TokenExpiry'].ExpiresAt -Path $path -Confirm:$false)) {
        Write-SyncoraLog -Event 'token.saved' -Level 'info' -Data @{ serverHost = $serverHost }
        Write-SyncoraTokenMessage -Context $Context -Message ('The token is saved for this Windows user ({0}).' -f $path)
    }
    return $null
}

function Test-SyncoraShouldProcess {
    # $Context.Cmdlet.ShouldProcess(...) when there is a cmdlet (the entry point), else $true.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Asks the entry point''s cmdlet, which supports ShouldProcess (-WhatIf).')]
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)] $Context, [string]$Target, [string]$Action)

    $cmdlet = Get-SyncoraValue -Map $Context -Name 'Cmdlet'
    if ($null -eq $cmdlet) { return $true }
    return [bool]$cmdlet.ShouldProcess($Target, $Action)
}

function Invoke-SyncoraSetToken {
    <#
    .SYNOPSIS
    -SetToken: asks for a token, validates it, saves it, exits 0. Interactive
    runs only (exit 3 otherwise).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context)

    Assert-SyncoraNetworkAllowed -Context $Context
    $config = $Context['Config']
    if (-not (Get-SyncoraValue -Map $Context -Name 'Interactive' -Default $false)) {
        Write-SyncoraLog -Event 'token.required' -Level 'error' -Data @{ code = 'TOKEN_REQUIRED' }
        Write-SyncoraTokenMessage -Context $Context -Message '-SetToken asks for the token: run it in a console, as the Windows user that runs the connector, without -NonInteractive.'
        return (New-SyncoraTokenRequiredResult -Code 'TOKEN_REQUIRED')
    }
    $entered = Request-SyncoraTokenInteractive -Context $Context
    if ($null -eq $entered) {
        Write-SyncoraLog -Event 'token.required' -Level 'error' -Data @{ code = 'TOKEN_REQUIRED' }
        Write-SyncoraTokenMessage -Context $Context -Message ('No valid token after {0} attempts; nothing was saved.' -f $script:SyncoraTokenAttempts)
        return (New-SyncoraTokenRequiredResult -Code 'TOKEN_REQUIRED')
    }
    Register-SyncoraSessionToken -Context $Context -Token $entered.Token -Session $entered.Session
    $serverHost = Get-SyncoraServerHost -Config $config
    $path = Get-SyncoraCredentialPath
    $saved = $false
    if (Test-SyncoraShouldProcess -Context $Context -Target $path -Action 'Save the Syncora token') {
        $saved = Save-SyncoraToken -Token $entered.Token -ServerHost $serverHost -ExpiresAt $Context['TokenExpiry'].ExpiresAt -Path $path -Confirm:$false
    }
    if ($saved) {
        Write-SyncoraLog -Event 'token.saved' -Level 'info' -Data @{ serverHost = $serverHost }
        $name = [string](Get-SyncoraJsonProperty -Object $entered.Session -Path 'user.displayName')
        $expiry = $Context['TokenExpiry']
        $when = 'It does not expire.'
        if ($null -ne $expiry.ExpiresAt) { $when = ('It expires on {0} ({1} day(s)).' -f $expiry.ExpiresAt.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), $expiry.DaysToExpiry) }
        Write-SyncoraTokenMessage -Context $Context -Message ('Token saved for {0} on {1}. {2}' -f $name, $serverHost, $when)
    }
    return @{ ExitCode = $SyncoraExit.Success; Code = 'OK'; Status = $Context['TokenStatus'] }
}

function Invoke-SyncoraResetToken {
    <#
    .SYNOPSIS
    -ResetToken: deletes the saved token (ShouldProcess), exits 0.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Context)

    $path = Get-SyncoraCredentialPath
    $outcome = 'absent'
    if ([IO.File]::Exists($path)) {
        $outcome = 'skipped'
        if (Test-SyncoraShouldProcess -Context $Context -Target $path -Action 'Delete the saved Syncora token') {
            $outcome = Remove-SyncoraStoredToken -Path $path -Confirm:$false
        }
    }
    Write-SyncoraLog -Event 'token.reset' -Level 'info' -Data @{ status = $outcome }
    switch ($outcome) {
        'deleted' { Write-SyncoraTokenMessage -Context $Context -Message 'The saved token was deleted. The next run asks for one (a scheduled run exits 3 until -SetToken).' }
        'absent' { Write-SyncoraTokenMessage -Context $Context -Message 'There was no saved token.' }
    }
    return @{ ExitCode = $SyncoraExit.Success; Code = 'OK'; Status = @{} }
}
