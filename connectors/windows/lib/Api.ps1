# The Syncora server API, as the Windows connector calls it (issues #24, #25).
#
# Windows PowerShell 5.1 and PowerShell 7. This is the ONE file of the
# connector that names a web cmdlet or an HTTP type (tests/TestMode.Tests.ps1
# checks it). Every request goes through Invoke-SyncoraHttp, which calls
# Assert-SyncoraNetworkAllowed first, so a -Test run can never reach a server.
#
# Privacy: a request or response body, a header value (the token) and a URL
# path or query never reach a log, status.json or an error message. Only the
# server's host name, the HTTP status, a network error code and a duration are
# logged.
#
# System.Net.HttpWebRequest behaves the same on 5.1 and 7: an HTTP error
# status is a WebException that still carries the response, read like a
# success. (Invoke-WebRequest throws on 4xx/5xx on 5.1 and differs between the
# two.) Redirects are never followed, so the token is never sent to another
# address.

$script:SyncoraHttpMaxBodyBytes = 4 * 1024 * 1024
$script:SyncoraTlsInitialized = $false

function Initialize-SyncoraTlsProtocol {
    <#
    .SYNOPSIS
    Adds TLS 1.2 (and 1.3 when the runtime knows it) to the protocols
    Windows PowerShell 5.1 offers; .NET Framework 4.x may default to TLS 1.0.
    #>
    [CmdletBinding()]
    param()

    if ($script:SyncoraTlsInitialized) { return }
    try {
        $protocols = [Net.ServicePointManager]::SecurityProtocol
        # SystemDefault (0) lets the operating system choose; keep it then.
        if ([int]$protocols -ne 0) {
            $protocols = $protocols -bor [Net.SecurityProtocolType]::Tls12
            $names = [Enum]::GetNames([Net.SecurityProtocolType])
            if ($names -contains 'Tls13') { $protocols = $protocols -bor [Net.SecurityProtocolType]'Tls13' }
            [Net.ServicePointManager]::SecurityProtocol = $protocols
        }
    }
    catch {
        $null = $_
    }
    $script:SyncoraTlsInitialized = $true
}

function Get-SyncoraUserAgent {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$ConnectorVersion = '0.0.0')

    $ps = '0.0'
    try { $ps = $PSVersionTable.PSVersion.ToString() } catch { $ps = '0.0' }
    return ('SyncoraConnector/{0} (PowerShell {1})' -f $ConnectorVersion, $ps)
}

function Get-SyncoraNetworkErrorCode {
    <#
    .SYNOPSIS
    A content-free code for a WebException without a response.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $Exception)

    if ($null -eq $Exception) { return 'NETWORK_ERROR' }
    $status = ''
    try { $status = [string]$Exception.Status } catch { $status = '' }
    switch ($status) {
        'Timeout' { return 'NETWORK_TIMEOUT' }
        'NameResolutionFailure' { return 'NETWORK_DNS' }
        'ProxyNameResolutionFailure' { return 'NETWORK_PROXY' }
        'ConnectFailure' { return 'NETWORK_CONNECT' }
        'TrustFailure' { return 'NETWORK_TLS' }
        'SecureChannelFailure' { return 'NETWORK_TLS' }
        'ConnectionClosed' { return 'NETWORK_CLOSED' }
        'ReceiveFailure' { return 'NETWORK_CLOSED' }
        'SendFailure' { return 'NETWORK_CLOSED' }
        'RequestCanceled' { return 'NETWORK_TIMEOUT' }
    }
    return 'NETWORK_ERROR'
}

function Read-SyncoraHttpBody {
    # The response body as text (UTF-8), at most $script:SyncoraHttpMaxBodyBytes.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Response)

    $stream = $null
    try {
        $stream = $Response.GetResponseStream()
        if ($null -eq $stream) { return '' }
        $buffer = New-Object byte[] 65536
        $memory = New-Object System.IO.MemoryStream
        try {
            while ($true) {
                $read = $stream.Read($buffer, 0, $buffer.Length)
                if ($read -le 0) { break }
                if ($memory.Length + $read -gt $script:SyncoraHttpMaxBodyBytes) { return '' }
                $memory.Write($buffer, 0, $read)
            }
            return [Text.Encoding]::UTF8.GetString($memory.ToArray())
        }
        finally {
            $memory.Dispose()
        }
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function ConvertFrom-SyncoraHttpResponse {
    # { Status, Headers (lower-case names), Body (parsed JSON or $null), NetworkError = $null }
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)] $Response)

    $headers = @{}
    foreach ($name in $Response.Headers.AllKeys) {
        if ($name) { $headers[$name.ToLowerInvariant()] = [string]$Response.Headers[$name] }
    }
    $body = $null
    $text = Read-SyncoraHttpBody -Response $Response
    $contentType = [string]$Response.ContentType
    if ($text -and $text.Trim() -and $contentType -match 'json') {
        try { $body = ConvertFrom-Json -InputObject $text -ErrorAction Stop } catch { $body = $null }
    }
    return @{
        Status       = [int]$Response.StatusCode
        Headers      = $headers
        Body         = $body
        NetworkError = $null
    }
}

function Invoke-SyncoraHttp {
    <#
    .SYNOPSIS
    One HTTP request. Never throws for an HTTP status or a network failure.

    .OUTPUTS
    @{ Status = <int, 0 without a response>; Headers = @{ lower-case name = value };
    Body = <the parsed JSON response, or $null>; NetworkError = <NETWORK_* code, or $null> }.

    .PARAMETER Headers
    Request headers (Authorization, Idempotency-Key, Content-Type ...). Their
    values are never logged.

    .PARAMETER Body
    A JSON string, sent as UTF-8.

    .PARAMETER Proxy
    An http(s):// proxy (server.proxy); otherwise the system proxy with the
    user's default credentials.

    .PARAMETER Context
    The run's context, for Assert-SyncoraNetworkAllowed and the version.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory = $true)][string]$Uri,
        [System.Collections.IDictionary]$Headers = @{},
        [AllowNull()][string]$Body = $null,
        [ValidateRange(1, 3600)][int]$TimeoutSeconds = 60,
        [AllowNull()][string]$Proxy = $null,
        $Context = $null
    )

    Assert-SyncoraNetworkAllowed -Context $Context
    Initialize-SyncoraTlsProtocol

    $target = [Uri]$Uri
    $serverHost = $target.Authority
    $version = '0.0.0'
    if ($null -ne $Context -and $Context -is [System.Collections.IDictionary] -and $Context.Contains('ConnectorVersion') -and $Context['ConnectorVersion']) {
        $version = [string]$Context['ConnectorVersion']
    }
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $result = $null
    $response = $null
    try {
        $request = [System.Net.HttpWebRequest]([System.Net.WebRequest]::Create($target))
        $request.Method = $Method
        $request.Timeout = $TimeoutSeconds * 1000
        $request.ReadWriteTimeout = $TimeoutSeconds * 1000
        $request.AllowAutoRedirect = $false
        $request.KeepAlive = $false
        $request.UserAgent = Get-SyncoraUserAgent -ConnectorVersion $version
        $request.Accept = 'application/json'
        if ($Proxy) {
            $webProxy = New-Object System.Net.WebProxy -ArgumentList $Proxy, $true
            $webProxy.UseDefaultCredentials = $true
            $request.Proxy = $webProxy
        }
        else {
            $systemProxy = [System.Net.WebRequest]::GetSystemWebProxy()
            if ($null -ne $systemProxy) { $systemProxy.Credentials = [System.Net.CredentialCache]::DefaultCredentials }
            $request.Proxy = $systemProxy
        }
        $contentType = 'application/json; charset=utf-8'
        foreach ($name in $Headers.Keys) {
            $value = [string]$Headers[$name]
            switch ([string]$name) {
                'Content-Type' { $contentType = $value }
                'Accept' { $request.Accept = $value }
                'User-Agent' { $request.UserAgent = $value }
                default { $request.Headers[[string]$name] = $value }
            }
        }
        if ($null -ne $Body -and $Method -ne 'GET') {
            $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($Body)
            $request.ContentType = $contentType
            $request.ContentLength = $bytes.Length
            $stream = $request.GetRequestStream()
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        }
        $response = $request.GetResponse()
        $result = ConvertFrom-SyncoraHttpResponse -Response $response
    }
    catch {
        $exception = $_.Exception
        while ($null -ne $exception -and $exception -isnot [System.Net.WebException] -and $null -ne $exception.InnerException) {
            $exception = $exception.InnerException
        }
        if ($exception -is [System.Net.WebException] -and $null -ne $exception.Response) {
            $response = $exception.Response
            try {
                $result = ConvertFrom-SyncoraHttpResponse -Response $response
            }
            catch {
                $result = @{ Status = 0; Headers = @{}; Body = $null; NetworkError = 'NETWORK_CLOSED' }
            }
        }
        elseif ($exception -is [System.Net.WebException]) {
            $result = @{ Status = 0; Headers = @{}; Body = $null; NetworkError = (Get-SyncoraNetworkErrorCode -Exception $exception) }
        }
        else {
            # Anything else (a bad proxy address, a socket error): a network failure, by type only.
            $result = @{ Status = 0; Headers = @{}; Body = $null; NetworkError = 'NETWORK_ERROR' }
        }
    }
    finally {
        if ($null -ne $response) { try { $response.Close() } catch { $null = $_ } }
    }

    $data = @{ serverHost = $serverHost; durationMs = [long]$stopwatch.ElapsedMilliseconds }
    if ($result.NetworkError) { $data['code'] = $result.NetworkError } else { $data['httpStatus'] = $result.Status }
    Write-SyncoraLog -Event 'http.response' -Level 'debug' -Data $data
    return $result
}

function Get-SyncoraApiUri {
    # server.url + a path (and an already escaped query).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Config, [Parameter(Mandatory = $true)][string]$PathAndQuery)

    return ([string]$Config['server']['url']).TrimEnd('/') + $PathAndQuery
}

function Get-SyncoraJsonProperty {
    <#
    .SYNOPSIS
    A nested property of a parsed JSON object by dotted path
    ('source.window.start'), or $null when any part is missing (strict mode
    refuses a missing property read directly).
    #>
    [CmdletBinding()]
    param([AllowNull()] $Object, [Parameter(Mandatory = $true)][string]$Path)

    $node = $Object
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $node) { return $null }
        if ($node -is [System.Collections.IDictionary]) {
            if (-not $node.Contains($part)) { return $null }
            $node = $node[$part]
            continue
        }
        $property = $node.PSObject.Properties[$part]
        if ($null -eq $property) { return $null }
        $node = $property.Value
    }
    return $node
}

function ConvertTo-SyncoraUtcDateTime {
    <#
    .SYNOPSIS
    A server timestamp as a UTC DateTime, or $null. PowerShell 7's
    ConvertFrom-Json already turns ISO strings into DateTime; 5.1 leaves strings.
    #>
    [CmdletBinding()]
    [OutputType([DateTime])]
    param([AllowNull()] $Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc)
    }
    if ($Value -is [string] -and $Value) {
        $parsed = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
            return $parsed.UtcDateTime
        }
    }
    return $null
}

function Get-SyncoraSessionReason {
    # The HTTP result of the session call as a reason word.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Response)

    if ($Response.NetworkError) { return 'network' }
    $status = [int]$Response.Status
    if ($status -eq 200) { return 'ok' }
    if ($status -eq 401) { return 'unauthorized' }
    if ($status -eq 403) { return 'forbidden' }
    if ($status -eq 404) { return 'not_found' }
    if ($status -eq 429) { return 'rate_limited' }
    if ($status -ge 500) { return 'server_error' }
    return 'other'
}

function Get-SyncoraSession {
    <#
    .SYNOPSIS
    GET /api/connector/session?sourceId=<id> with the token (docs/connector-api.md, section 1).

    .OUTPUTS
    @{ Ok; Status (HTTP, 0 without a response); Session (the response's data
    object, or $null); Reason (ok, unauthorized, network, not_found, forbidden,
    server_error, rate_limited, other); NetworkError }. A 200 whose body is
    not a session is server_error.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Config,
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Token,
        $Context = $null
    )

    Assert-SyncoraNetworkAllowed -Context $Context
    $uri = Get-SyncoraApiUri -Config $Config -PathAndQuery ('/api/connector/session?sourceId=' + [Uri]::EscapeDataString([string]$Config['sourceId']))
    $headers = @{ Authorization = ('Bearer ' + (Get-SyncoraPlainToken -Token $Token)) }
    try {
        $response = Invoke-SyncoraHttp -Method 'GET' -Uri $uri -Headers $headers -TimeoutSeconds ([int]$Config['server']['timeoutSeconds']) -Proxy $Config['server']['proxy'] -Context $Context
    }
    finally {
        $headers.Clear()
    }

    $reason = Get-SyncoraSessionReason -Response $response
    $session = $null
    if ($reason -eq 'ok') {
        $session = Get-SyncoraJsonProperty -Object $response.Body -Path 'data'
        if ($null -eq $session -or $null -eq (Get-SyncoraJsonProperty -Object $session -Path 'source') -or $null -eq (Get-SyncoraJsonProperty -Object $session -Path 'credential')) {
            $session = $null
            $reason = 'server_error'
        }
    }
    $networkError = $null
    if ($response.NetworkError) { $networkError = $response.NetworkError }
    return @{
        Ok           = ($reason -eq 'ok')
        Status       = [int]$response.Status
        Session      = $session
        Reason       = $reason
        NetworkError = $networkError
    }
}

# --- Sending the snapshot (issue #25) -------------------------------------

$script:SyncoraRetryBaseSeconds = 2
$script:SyncoraRetryCapSeconds = 60
$script:SyncoraRetryAfterCapSeconds = 300
$script:SyncoraRandom = New-Object System.Random
$script:SyncoraGuidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

function Wait-SyncoraRetry {
    <#
    .SYNOPSIS
    Sleeps between two attempts. Its own function so the tests can mock it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][double]$Seconds)

    if ($Seconds -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($Seconds * 1000)) }
}

function Get-SyncoraJitter {
    # A random factor in [0, 1). Its own function so the tests can mock it.
    [CmdletBinding()]
    [OutputType([double])]
    param()
    return $script:SyncoraRandom.NextDouble()
}

function ConvertFrom-SyncoraRetryAfter {
    <#
    .SYNOPSIS
    A Retry-After header (delta seconds, or an HTTP date) as whole seconds
    from -NowUtc (never negative), or $null when it is absent or unreadable.
    #>
    [CmdletBinding()]
    [OutputType([double])]
    param([AllowNull()][AllowEmptyString()][string]$Value, [DateTime]$NowUtc = [DateTime]::UtcNow)

    if (-not $Value) { return $null }
    $text = $Value.Trim()
    if ($text -match '^[0-9]{1,9}$') { return [double][long]$text }
    $parsed = [DateTimeOffset]::MinValue
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParseExact($text, 'r', $culture, $styles, [ref]$parsed) -or [DateTimeOffset]::TryParse($text, $culture, $styles, [ref]$parsed)) {
        $seconds = [Math]::Ceiling(($parsed.UtcDateTime - $NowUtc).TotalSeconds)
        if ($seconds -lt 0) { $seconds = 0 }
        return [double]$seconds
    }
    return $null
}

function Get-SyncoraRetryDelay {
    <#
    .SYNOPSIS
    How long to wait before the next attempt: the server's Retry-After when it
    gives one (capped at 300 s), else exponential backoff with jitter (2 s
    doubled per attempt, capped at 60 s, then 50-100 % of it).

    .OUTPUTS
    @{ Seconds = <double>; FromServer = <bool> }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][ValidateRange(1, 1000)][int]$Attempt,
        [AllowNull()][AllowEmptyString()][string]$RetryAfter = $null,
        [DateTime]$NowUtc = [DateTime]::UtcNow
    )

    $after = ConvertFrom-SyncoraRetryAfter -Value $RetryAfter -NowUtc $NowUtc
    if ($null -ne $after) {
        return @{ Seconds = [double][Math]::Min($after, $script:SyncoraRetryAfterCapSeconds); FromServer = $true }
    }
    $base = [Math]::Min([double]$script:SyncoraRetryCapSeconds, $script:SyncoraRetryBaseSeconds * [Math]::Pow(2, [Math]::Min($Attempt - 1, 30)))
    $jitter = [double](Get-SyncoraJitter)
    if ($jitter -lt 0) { $jitter = 0 }
    if ($jitter -gt 1) { $jitter = 1 }
    return @{ Seconds = $base * (0.5 + 0.5 * $jitter); FromServer = $false }
}

function Get-SyncoraSendOutcome {
    <#
    .SYNOPSIS
    One HTTP result of the snapshot request as an outcome word: accepted
    (2xx), retry (network, 5xx, 429), unauthorized (401), forbidden (403),
    not_found (404), too_large (413) or refused (any other status).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Response)

    if ($Response.NetworkError) { return 'retry' }
    $status = [int]$Response.Status
    if ($status -ge 200 -and $status -lt 300) { return 'accepted' }
    if ($status -eq 429 -or $status -ge 500) { return 'retry' }
    if ($status -eq 401) { return 'unauthorized' }
    if ($status -eq 403) { return 'forbidden' }
    if ($status -eq 404) { return 'not_found' }
    if ($status -eq 413) { return 'too_large' }
    return 'refused'
}

function Get-SyncoraServerErrorInfo {
    <#
    .SYNOPSIS
    The machine-readable part of an error body only: @{ Code (the server's
    UPPER_SNAKE code, or $null); Issues (how many issues it lists, or $null) }.
    Never the message or the issue text, which could echo content. Reads
    code and issues at the top level ({ statusCode, code, message, issues })
    or under details / error ({ details: { issues } }, { error: { code } }).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()] $Body)

    $code = $null
    foreach ($path in @('code', 'error.code')) {
        $value = Get-SyncoraJsonProperty -Object $Body -Path $path
        if ($value -is [string] -and $value -cmatch '^[A-Z][A-Z0-9_]{0,63}$') { $code = $value; break }
    }
    $issues = $null
    foreach ($parentPath in @('', 'details', 'error')) {
        # Read off the parent: a function returning an array unrolls it.
        $parent = $Body
        if ($parentPath) { $parent = Get-SyncoraJsonProperty -Object $Body -Path $parentPath }
        if ($null -eq $parent -or $parent -is [string]) { continue }
        $value = $null
        if ($parent -is [System.Collections.IDictionary]) {
            if ($parent.Contains('issues')) { $value = $parent['issues'] }
        }
        else {
            $property = $parent.PSObject.Properties['issues']
            if ($null -ne $property) { $value = $property.Value }
        }
        if ($null -ne $value -and $value -isnot [string] -and $value -is [System.Collections.IEnumerable]) { $issues = @($value).Count; break }
    }
    return @{ Code = $code; Issues = $issues }
}

function Get-SyncoraIdempotencyKey {
    <#
    .SYNOPSIS
    The run's Idempotency-Key: its RunId (a GUID, which the server's
    [A-Za-z0-9._:-]{8,128} accepts), else a new GUID; kept on the context so
    every attempt of the run sends the same key.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Context)

    $key = [string](Get-SyncoraValue -Map $Context -Name 'IdempotencyKey' -Default '')
    if ($key) { return $key }
    $runId = [string](Get-SyncoraValue -Map $Context -Name 'RunId' -Default '')
    if ($runId -match $script:SyncoraGuidPattern) { $key = $runId.ToLowerInvariant() }
    else { $key = [guid]::NewGuid().ToString() }
    $Context['IdempotencyKey'] = $key
    return $key
}

function Send-SyncoraSnapshot {
    <#
    .SYNOPSIS
    POST /api/sources/<sourceId>/snapshots (docs/connector-api.md, section 3)
    with the token, Content-Type application/json and the run's
    Idempotency-Key, retrying network errors, 5xx and 429.

    .DESCRIPTION
    Up to server.retries retries after the first attempt. The wait is the
    server's Retry-After (seconds or an HTTP date, capped at 300 s) or
    exponential backoff with jitter (Get-SyncoraRetryDelay), through
    Wait-SyncoraRetry. Every attempt sends the same Idempotency-Key, so a
    retry of a snapshot the server already applied is answered "replayed"
    and applies nothing twice. Any other status is final (not retried). The
    token is turned into text for the Authorization header of each attempt
    only. Never throws for an HTTP status or a network failure.

    .PARAMETER Body
    The snapshot JSON (ConvertTo-SyncoraSnapshotJson). Never logged.

    .OUTPUTS
    @{ Outcome (accepted, unauthorized, forbidden, not_found, too_large,
    refused, unreachable); Status (the last HTTP status, 0 without a
    response); NetworkError; Body (the last parsed response body);
    Attempts; DurationMs; IdempotencyKey }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Config,
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Token,
        [Parameter(Mandatory = $true)][string]$Body,
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9._:-]{8,128}$')][string]$IdempotencyKey,
        $Context = $null
    )

    Assert-SyncoraNetworkAllowed -Context $Context
    $uri = Get-SyncoraApiUri -Config $Config -PathAndQuery ('/api/sources/' + [Uri]::EscapeDataString([string]$Config['sourceId']) + '/snapshots')
    $maxAttempts = [int]$Config['server']['retries'] + 1
    $timeout = [int]$Config['server']['timeoutSeconds']
    $proxy = $Config['server']['proxy']
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $attempt = 0
    $outcome = 'unreachable'
    $response = $null
    while ($true) {
        $attempt++
        $headers = @{
            'Authorization'   = ('Bearer ' + (Get-SyncoraPlainToken -Token $Token))
            'Content-Type'    = 'application/json'
            'Idempotency-Key' = $IdempotencyKey
        }
        try {
            $response = Invoke-SyncoraHttp -Method 'POST' -Uri $uri -Headers $headers -Body $Body -TimeoutSeconds $timeout -Proxy $proxy -Context $Context
        }
        finally {
            $headers.Clear()
        }
        $outcome = Get-SyncoraSendOutcome -Response $response
        if ($outcome -ne 'retry') { break }
        if ($attempt -ge $maxAttempts) { $outcome = 'unreachable'; break }

        $retryAfter = $null
        if ($null -ne $response.Headers -and $response.Headers.Contains('retry-after')) { $retryAfter = [string]$response.Headers['retry-after'] }
        $delay = Get-SyncoraRetryDelay -Attempt $attempt -RetryAfter $retryAfter
        $data = @{ attempt = $attempt; waitMs = [long][Math]::Ceiling($delay.Seconds * 1000) }
        if ($response.NetworkError) { $data['code'] = [string]$response.NetworkError } else { $data['httpStatus'] = [int]$response.Status }
        if ($delay.FromServer) { $data['retryAfterSeconds'] = [long]$delay.Seconds }
        Write-SyncoraLog -Event 'snapshot.retry' -Level 'warn' -Data $data
        Wait-SyncoraRetry -Seconds $delay.Seconds
    }

    $networkError = $null
    if ($response.NetworkError) { $networkError = [string]$response.NetworkError }
    return @{
        Outcome        = $outcome
        Status         = [int]$response.Status
        NetworkError   = $networkError
        Body           = $response.Body
        Attempts       = $attempt
        DurationMs     = [long]$stopwatch.ElapsedMilliseconds
        IdempotencyKey = $IdempotencyKey
    }
}
