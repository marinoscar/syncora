# Configuration of the Syncora Windows connector: defaults, the JSON file,
# environment and parameter overrides, and a strict hand-written validator.
#
# Windows PowerShell 5.1 has no Test-Json, so the rules are code here
# ($script:SyncoraConfigSpec); config.schema.json mirrors them for editors and
# a test keeps the two equal.
#
# Precedence: parameters > environment > file > defaults.
# Error messages name the source (the file, the environment variable or the
# parameter), the JSON path and the expected value. They never repeat a string
# value from the file: filters and calendar names may hold calendar content.

$script:SyncoraPlaceholderSourceId = '00000000-0000-0000-0000-000000000000'
$script:SyncoraAvailabilityValues = @('free', 'tentative', 'busy', 'out_of_office', 'working_elsewhere')
$script:SyncoraConfigModes = @('sync', 'test', 'set_token', 'reset_token')

# Environment variable -> configuration path.
$script:SyncoraConfigEnvironment = [ordered]@{
    SYNCORA_SERVER_URL = 'server.url'
    SYNCORA_SOURCE_ID  = 'sourceId'
    SYNCORA_LOG_LEVEL  = 'logging.level'
}

$script:SyncoraConfigSpec = @{
    Type       = 'object'
    Properties = [ordered]@{
        '$schema' = @{ Type = 'string'; Format = 'any'; MinLength = 1; MaxLength = 2048; Default = $null; NoDefault = $true }
        version   = @{ Type = 'const'; Value = 1; Default = 1 }
        server    = @{
            Type       = 'object'
            Properties = [ordered]@{
                url            = @{ Type = 'string'; Format = 'serverUrl'; MinLength = 1; MaxLength = 2048; Nullable = $true; Default = $null }
                timeoutSeconds = @{ Type = 'integer'; Minimum = 5; Maximum = 600; Default = 60 }
                retries        = @{ Type = 'integer'; Minimum = 0; Maximum = 10; Default = 3 }
                proxy          = @{ Type = 'string'; Format = 'proxyUrl'; MinLength = 1; MaxLength = 2048; Nullable = $true; Default = $null }
            }
        }
        sourceId  = @{ Type = 'string'; Format = 'guid'; MinLength = 36; MaxLength = 36; Nullable = $true; Default = $null }
        window    = @{
            Type       = 'object'
            Properties = [ordered]@{
                fromServer = @{ Type = 'boolean'; Default = $true }
                pastDays   = @{ Type = 'integer'; Minimum = 0; Maximum = 365; Default = 7 }
                futureDays = @{ Type = 'integer'; Minimum = 1; Maximum = 365; Default = 60 }
            }
        }
        outlook   = @{
            Type       = 'object'
            Properties = [ordered]@{
                calendars           = @{ Type = 'array'; MinItems = 1; MaxItems = 50; Unique = $true; Default = @('default')
                    Items = @{ Type = 'string'; Format = 'any'; MinLength = 1; MaxLength = 256 } }
                includeAllDay       = @{ Type = 'boolean'; Default = $true }
                includeAvailability = @{ Type = 'array'; MinItems = 1; MaxItems = 5; Unique = $true; Default = @('busy', 'tentative', 'out_of_office', 'working_elsewhere', 'free')
                    Items = @{ Type = 'enum'; Values = $script:SyncoraAvailabilityValues } }
            }
        }
        privacy   = @{
            Type       = 'object'
            Properties = [ordered]@{
                subject                = @{ Type = 'enum'; Values = @('send', 'omit'); Default = 'omit' }
                location               = @{ Type = 'enum'; Values = @('send', 'omit'); Default = 'omit' }
                privateEvents          = @{ Type = 'enum'; Values = @('availabilityOnly', 'applyPolicy'); Default = 'availabilityOnly' }
                stripLinksFromLocation = @{ Type = 'boolean'; Default = $true }
            }
        }
        filters   = @{
            Type       = 'object'
            Properties = [ordered]@{
                excludeCategories      = @{ Type = 'array'; MinItems = 0; MaxItems = 100; Unique = $false; Default = @()
                    Items = @{ Type = 'string'; Format = 'any'; MinLength = 1; MaxLength = 255 } }
                excludeSubjectPatterns = @{ Type = 'array'; MinItems = 0; MaxItems = 100; Unique = $false; Default = @()
                    Items = @{ Type = 'string'; Format = 'regex'; MinLength = 1; MaxLength = 500 } }
            }
        }
        limits    = @{
            Type       = 'object'
            Properties = [ordered]@{
                maxEvents = @{ Type = 'integer'; Minimum = 1; Maximum = 3000; Default = 3000 }
            }
        }
        logging   = @{
            Type       = 'object'
            Properties = [ordered]@{
                level         = @{ Type = 'enum'; Values = @('debug', 'info', 'warn', 'error'); Default = 'info' }
                directory     = @{ Type = 'string'; Format = 'path'; MinLength = 1; MaxLength = 1024; Nullable = $true; Default = $null }
                retentionDays = @{ Type = 'integer'; Minimum = 1; Maximum = 365; Default = 14 }
                maxFileMB     = @{ Type = 'integer'; Minimum = 1; Maximum = 100; Default = 10 }
                console       = @{ Type = 'enum'; Values = @('auto', 'always', 'never'); Default = 'auto' }
            }
        }
        token     = @{
            Type       = 'object'
            Properties = [ordered]@{
                warnDaysBeforeExpiry = @{ Type = 'integer'; Minimum = 0; Maximum = 90; Default = 14 }
            }
        }
    }
}

function Get-SyncoraConnectorVersion {
    <#
    .SYNOPSIS
    Reads the connector version from the VERSION file next to the entry point.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Root)

    try {
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($Root, 'VERSION')).Trim()
        if ($text -match '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$') { return $text }
    }
    catch {
        $null = $_
    }
    return '0.0.0-unknown'
}

function Get-SyncoraLocalDataDirectory {
    <#
    .SYNOPSIS
    %LOCALAPPDATA%\Syncora: logs, status.json and the credential.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = [Environment]::GetFolderPath('LocalApplicationData') }
    if (-not $base) { $base = [IO.Path]::GetTempPath() }
    return [IO.Path]::Combine($base, 'Syncora')
}

function Get-SyncoraRoamingDataDirectory {
    <#
    .SYNOPSIS
    %APPDATA%\Syncora: config.json.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $base = $env:APPDATA
    if (-not $base) { $base = [Environment]::GetFolderPath('ApplicationData') }
    if (-not $base) { $base = [IO.Path]::GetTempPath() }
    return [IO.Path]::Combine($base, 'Syncora')
}

function Get-SyncoraDefaultLogDirectory {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [IO.Path]::Combine((Get-SyncoraLocalDataDirectory), 'logs')
}

function Get-SyncoraStatusPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [IO.Path]::Combine((Get-SyncoraLocalDataDirectory), 'status.json')
}

function Get-SyncoraLogDirectory {
    <#
    .SYNOPSIS
    logging.directory when set, otherwise %LOCALAPPDATA%\Syncora\logs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Config)

    $dir = $Config['logging']['directory']
    if ($dir) { return $dir }
    return (Get-SyncoraDefaultLogDirectory)
}

function Resolve-SyncoraConfigPath {
    <#
    .SYNOPSIS
    The configuration file: -ConfigPath, else SYNCORA_CONFIG, else %APPDATA%\Syncora\config.json.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Path)

    $candidate = $Path
    if (-not $candidate) { $candidate = $env:SYNCORA_CONFIG }
    if (-not $candidate) { return [IO.Path]::Combine((Get-SyncoraRoamingDataDirectory), 'config.json') }
    $candidate = [Environment]::ExpandEnvironmentVariables($candidate)
    if (-not [IO.Path]::IsPathRooted($candidate)) {
        $candidate = [IO.Path]::Combine((Get-Location -PSProvider FileSystem).ProviderPath, $candidate)
    }
    return [IO.Path]::GetFullPath($candidate)
}

function ConvertTo-SyncoraHashtable {
    <#
    .SYNOPSIS
    Converts a ConvertFrom-Json result (PSCustomObject trees) to ordered
    hashtables and arrays. Windows PowerShell 5.1 has no -AsHashtable.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary], [object[]])]
    param([AllowNull()] $InputObject)

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $result = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) {
            $result[$p.Name] = ConvertTo-SyncoraHashtable -InputObject $p.Value
        }
        return $result
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in $InputObject.Keys) {
            $result[$key] = ConvertTo-SyncoraHashtable -InputObject $InputObject[$key]
        }
        return $result
    }
    if ($InputObject -is [string]) { return $InputObject }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $InputObject) { [void]$list.Add((ConvertTo-SyncoraHashtable -InputObject $item)) }
        return , $list.ToArray()
    }
    return $InputObject
}

function Copy-SyncoraValue {
    # Deep copy of defaults (ordered hashtables and arrays).
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary], [object[]])]
    param([AllowNull()] $Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($key in $Value.Keys) { $copy[$key] = Copy-SyncoraValue -Value $Value[$key] }
        return $copy
    }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Value) { [void]$list.Add((Copy-SyncoraValue -Value $item)) }
        return , $list.ToArray()
    }
    return $Value
}

function Get-SyncoraConfigDefault {
    <#
    .SYNOPSIS
    The built-in defaults, as an ordered hashtable in the schema's key order.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary], [object[]])]
    param($Spec = $script:SyncoraConfigSpec)

    if ($Spec.Type -eq 'object') {
        $result = [ordered]@{}
        foreach ($key in $Spec.Properties.Keys) {
            $child = $Spec.Properties[$key]
            if ($child.ContainsKey('NoDefault') -and $child.NoDefault) { continue }
            $result[$key] = Get-SyncoraConfigDefault -Spec $child
        }
        return $result
    }
    if ($Spec.Type -eq 'array') { return , (Copy-SyncoraValue -Value $Spec.Default) }
    return $Spec.Default
}

function Get-SyncoraSpecNode {
    # The spec node of a dotted path (server.url), or $null.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $node = $script:SyncoraConfigSpec
    foreach ($segment in $Path.Split('.')) {
        if ($node.Type -ne 'object') { return $null }
        $found = $null
        foreach ($key in $node.Properties.Keys) { if ($key -ceq $segment) { $found = $node.Properties[$key] } }
        if ($null -eq $found) { return $null }
        $node = $found
    }
    return $node
}

function Format-SyncoraExpectedValue {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $Spec)

    switch ($Spec.Type) {
        'const' { return ('the number {0}' -f $Spec.Value) }
        'boolean' { return 'true or false' }
        'integer' { return ('a whole number from {0} to {1}' -f $Spec.Minimum, $Spec.Maximum) }
        'enum' { return ('one of ' + ((@($Spec.Values) | ForEach-Object { '"' + $_ + '"' }) -join ', ')) }
        'object' { return 'an object' }
        'array' { return ('a list of {0} to {1} items' -f $Spec.MinItems, $Spec.MaxItems) }
        'string' {
            $what = 'a string'
            switch ($Spec.Format) {
                'serverUrl' { $what = 'an https:// URL (http:// only for localhost or 127.0.0.1), without user name, query or fragment' }
                'proxyUrl' { $what = 'an http:// or https:// proxy URL without user name, query or fragment' }
                'guid' { $what = 'a GUID such as 3f2504e0-4f89-11d3-9a0c-0305e82c3301' }
                'regex' { $what = 'a valid .NET regular expression' }
                'path' { $what = 'an absolute directory path' }
                default { $what = ('a string of {0} to {1} characters' -f $Spec.MinLength, $Spec.MaxLength) }
            }
            if ($Spec.ContainsKey('Nullable') -and $Spec.Nullable) { $what += ', or null' }
            return $what
        }
    }
    return 'a valid value'
}

function Format-SyncoraActualValue {
    # Describes what was found without repeating a string's content.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $Value)

    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    if (Test-SyncoraNumber -Value $Value) { return [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $Value) }
    if ($Value -is [string]) { return ('a string of {0} characters' -f $Value.Length) }
    if ($Value -is [System.Collections.IDictionary]) { return 'an object' }
    if ($Value -is [System.Collections.IEnumerable]) { return 'a list' }
    return 'a value of another type'
}

function Format-SyncoraKeyForMessage {
    # A key name is repeated only when it looks like a key, not like content.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Key, [int]$Position)

    if ($Key -cmatch '^[A-Za-z$][A-Za-z0-9]{0,31}$') { return $Key }
    return ('<key {0}>' -f $Position)
}

function Join-SyncoraPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Parent, [string]$Child)
    if (-not $Parent) { return $Child }
    return ($Parent + '.' + $Child)
}

function Test-SyncoraUrl {
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Value, [switch]$Proxy)

    $uri = $null
    if (-not [Uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.Scheme -ne 'https' -and $uri.Scheme -ne 'http') { return $false }
    if ($uri.UserInfo) { return $false }
    if ($uri.Query -or $uri.Fragment) { return $false }
    if (-not $uri.Host) { return $false }
    if ($uri.Scheme -eq 'http' -and -not $Proxy) {
        $hostName = $uri.Host.ToLowerInvariant()
        if ($hostName -ne 'localhost' -and $hostName -ne '127.0.0.1' -and $hostName -ne '[::1]') { return $false }
    }
    return $true
}

function Test-SyncoraInteger {
    [CmdletBinding()]
    [OutputType([bool])]
    param($Value)
    if (-not (Test-SyncoraNumber -Value $Value)) { return $false }
    $d = [double]$Value
    return ([Math]::Floor($d) -eq $d -and [Math]::Abs($d) -lt 1e15)
}

function Test-SyncoraConfigValue {
    <#
    .SYNOPSIS
    Validates one value against its spec node; adds messages to -Errors.
    Returns the normalised value (integers as [int], paths expanded).
    #>
    [CmdletBinding()]
    [OutputType([int], [bool], [string], [object[]], [System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)] $Spec,
        [AllowNull()] $Value,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory = $true)][string]$Origin,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors
    )

    $shownPath = $Path
    if (-not $shownPath) { $shownPath = '(root)' }
    $fail = {
        param([string]$Expected)
        $Errors.Add(('{0}: {1}: expected {2} (found {3}).' -f $Origin, $shownPath, $Expected, (Format-SyncoraActualValue -Value $Value)))
    }

    if ($null -eq $Value) {
        if ($Spec.Type -eq 'string' -and $Spec.ContainsKey('Nullable') -and $Spec.Nullable) { return $null }
        & $fail (Format-SyncoraExpectedValue -Spec $Spec)
        return $null
    }

    switch ($Spec.Type) {
        'const' {
            if ((Test-SyncoraInteger -Value $Value) -and [int]$Value -eq $Spec.Value) { return [int]$Value }
            & $fail (Format-SyncoraExpectedValue -Spec $Spec)
            return $null
        }
        'boolean' {
            if ($Value -is [bool]) { return $Value }
            & $fail (Format-SyncoraExpectedValue -Spec $Spec)
            return $null
        }
        'integer' {
            if ((Test-SyncoraInteger -Value $Value) -and [double]$Value -ge $Spec.Minimum -and [double]$Value -le $Spec.Maximum) { return [int]$Value }
            & $fail (Format-SyncoraExpectedValue -Spec $Spec)
            return $null
        }
        'enum' {
            if ($Value -is [string] -and (@($Spec.Values) -ccontains $Value)) { return $Value }
            & $fail (Format-SyncoraExpectedValue -Spec $Spec)
            return $null
        }
        'string' {
            if ($Value -isnot [string] -or $Value.Length -lt $Spec.MinLength -or $Value.Length -gt $Spec.MaxLength) {
                & $fail (Format-SyncoraExpectedValue -Spec $Spec)
                return $null
            }
            $ok = $true
            $normalised = $Value
            switch ($Spec.Format) {
                'serverUrl' { $ok = Test-SyncoraUrl -Value $Value }
                'proxyUrl' { $ok = Test-SyncoraUrl -Value $Value -Proxy }
                'guid' { $ok = $Value -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' }
                'regex' {
                    # As the filter compiles it (lib/Privacy.ps1): case-insensitive, 100 ms timeout.
                    try { $null = New-Object System.Text.RegularExpressions.Regex -ArgumentList $Value, ([Text.RegularExpressions.RegexOptions]::IgnoreCase), ([TimeSpan]::FromMilliseconds(100)) } catch { $ok = $false }
                }
                'path' {
                    $normalised = [Environment]::ExpandEnvironmentVariables($Value)
                    $ok = [IO.Path]::IsPathRooted($normalised) -and $normalised.IndexOfAny([IO.Path]::GetInvalidPathChars()) -lt 0
                }
            }
            if (-not $ok) {
                & $fail (Format-SyncoraExpectedValue -Spec $Spec)
                return $null
            }
            return $normalised
        }
        'array' {
            if ($Value -is [string] -or $Value -is [System.Collections.IDictionary] -or $Value -isnot [System.Collections.IEnumerable]) {
                & $fail (Format-SyncoraExpectedValue -Spec $Spec)
                return $null
            }
            $items = @($Value)
            if ($items.Count -lt $Spec.MinItems -or $items.Count -gt $Spec.MaxItems) {
                $Errors.Add(('{0}: {1}: expected {2} (found {3}).' -f $Origin, $shownPath, (Format-SyncoraExpectedValue -Spec $Spec), ('{0} items' -f $items.Count)))
                return $null
            }
            $result = New-Object System.Collections.ArrayList
            for ($i = 0; $i -lt $items.Count; $i++) {
                [void]$result.Add((Test-SyncoraConfigValue -Spec $Spec.Items -Value $items[$i] -Path ('{0}[{1}]' -f $Path, $i) -Origin $Origin -Errors $Errors))
            }
            if ($Spec.Unique) {
                $seen = @{}
                for ($i = 0; $i -lt $items.Count; $i++) {
                    $key = [string]$items[$i]
                    if ($seen.ContainsKey($key)) {
                        $Errors.Add(('{0}: {1}[{2}]: expected no duplicate items (it repeats item {3}).' -f $Origin, $Path, $i, $seen[$key]))
                    }
                    else { $seen[$key] = $i }
                }
            }
            return , $result.ToArray()
        }
        'object' {
            if ($Value -isnot [System.Collections.IDictionary]) {
                & $fail (Format-SyncoraExpectedValue -Spec $Spec)
                return $null
            }
            $result = [ordered]@{}
            $position = 0
            foreach ($key in @($Value.Keys)) {
                $position++
                $name = [string]$key
                $childSpec = $null
                foreach ($known in $Spec.Properties.Keys) { if ($known -ceq $name) { $childSpec = $Spec.Properties[$known] } }
                if ($null -eq $childSpec) {
                    $allowed = (@($Spec.Properties.Keys) | Where-Object { $_ -ne '$schema' }) -join ', '
                    $hint = ''
                    foreach ($known in $Spec.Properties.Keys) { if ($known -ieq $name) { $hint = (' Did you mean "{0}"? Keys are case-sensitive.' -f $known) } }
                    $Errors.Add(('{0}: {1}: unknown key (allowed: {2}).{3}' -f $Origin, (Join-SyncoraPath -Parent $Path -Child (Format-SyncoraKeyForMessage -Key $name -Position $position)), $allowed, $hint))
                    continue
                }
                $result[$name] = Test-SyncoraConfigValue -Spec $childSpec -Value $Value[$key] -Path (Join-SyncoraPath -Parent $Path -Child $name) -Origin $Origin -Errors $Errors
            }
            return $result
        }
    }
    & $fail 'a valid value'
    return $null
}

function Merge-SyncoraConfig {
    # Overlays validated values on the defaults, recursively for objects.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Target, [Parameter(Mandatory = $true)] $Source)

    foreach ($key in @($Source.Keys)) {
        $value = $Source[$key]
        $targetIsObject = $Target.Contains($key) -and $Target[$key] -is [System.Collections.IDictionary]
        if ($targetIsObject -and $value -is [System.Collections.IDictionary]) {
            Merge-SyncoraConfig -Target $Target[$key] -Source $value
        }
        elseif ($targetIsObject) {
            # Not an object: already reported; keep the defaults.
            continue
        }
        else {
            $Target[$key] = $value
        }
    }
}

function Set-SyncoraConfigPathValue {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Sets a key in an in-memory hashtable.')]
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Config, [Parameter(Mandatory = $true)][string]$Path, [AllowNull()] $Value)

    $segments = $Path.Split('.')
    $node = $Config
    for ($i = 0; $i -lt $segments.Count - 1; $i++) {
        if (-not $node.Contains($segments[$i]) -or $node[$segments[$i]] -isnot [System.Collections.IDictionary]) {
            $node[$segments[$i]] = [ordered]@{}
        }
        $node = $node[$segments[$i]]
    }
    $node[$segments[$segments.Count - 1]] = $Value
}

function Test-SyncoraConfig {
    <#
    .SYNOPSIS
    Validates a configuration tree (ordered hashtables, as ConvertTo-SyncoraHashtable
    returns) against the spec. Returns the list of error messages (empty when valid).
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]])]
    param(
        [AllowNull()] $Config,
        [string]$Origin = 'config.json'
    )

    $errors = New-Object System.Collections.Generic.List[string]
    $null = Test-SyncoraConfigValue -Spec $script:SyncoraConfigSpec -Value $Config -Path '' -Origin $Origin -Errors $errors
    return , [string[]]$errors.ToArray()
}

function Get-SyncoraConfig {
    <#
    .SYNOPSIS
    Loads, merges and validates the configuration. Returns an ordered hashtable.

    .DESCRIPTION
    Defaults, then the file, then the environment (SYNCORA_SERVER_URL,
    SYNCORA_SOURCE_ID, SYNCORA_LOG_LEVEL), then -Overrides (dotted paths, from
    the entry point's parameters). Throws a typed error (exit 2):
    CONFIG_MISSING, CONFIG_INVALID or SOURCE_NOT_CONFIGURED.

    .PARAMETER Mode
    sync, test, set_token or reset_token. sourceId and server.url are required
    for sync and set_token only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [System.Collections.IDictionary]$Overrides = @{},
        [ValidateSet('sync', 'test', 'set_token', 'reset_token')]
        [string]$Mode = 'sync'
    )

    if (-not [IO.File]::Exists($Path)) {
        throw (New-SyncoraError -Code 'CONFIG_MISSING' -Exit 2 -Message ("Configuration file not found: {0}`nCopy config.example.json from the connector folder to that path and edit it, or pass -ConfigPath." -f $Path))
    }

    $text = $null
    try {
        $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    }
    catch {
        throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message ('Configuration file cannot be read: {0}' -f $Path))
    }
    if (-not $text.Trim()) {
        throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message ('Configuration file is empty: {0}' -f $Path))
    }

    $parsed = $null
    try {
        $parsed = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    }
    catch {
        # The parser's message can quote the file; it is not repeated.
        throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message ('Configuration file is not valid JSON: {0}. Check for a missing comma or quote, a trailing comma or a comment.' -f $Path))
    }
    if ($parsed -isnot [System.Management.Automation.PSCustomObject]) {
        throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message ('Configuration file must hold a JSON object ({{ ... }}): {0}' -f $Path))
    }

    $errors = New-Object System.Collections.Generic.List[string]
    $fileValues = Test-SyncoraConfigValue -Spec $script:SyncoraConfigSpec -Value (ConvertTo-SyncoraHashtable -InputObject $parsed) -Path '' -Origin $Path -Errors $errors

    $config = Get-SyncoraConfigDefault
    if ($fileValues -is [System.Collections.IDictionary]) {
        if ($fileValues.Contains('$schema')) { $fileValues.Remove('$schema') }
        Merge-SyncoraConfig -Target $config -Source $fileValues
    }

    $layers = New-Object System.Collections.ArrayList
    foreach ($name in $script:SyncoraConfigEnvironment.Keys) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { [void]$layers.Add(@{ Path = $script:SyncoraConfigEnvironment[$name]; Value = $value; Origin = ('environment variable {0}' -f $name) }) }
    }
    if ($null -ne $Overrides) {
        foreach ($key in $Overrides.Keys) {
            [void]$layers.Add(@{ Path = [string]$key; Value = $Overrides[$key]; Origin = 'parameter' })
        }
    }
    foreach ($layer in $layers) {
        $spec = Get-SyncoraSpecNode -Path $layer.Path
        if ($null -eq $spec -or $spec.Type -eq 'object') {
            $errors.Add(('{0}: {1}: not a configuration setting.' -f $layer.Origin, $layer.Path))
            continue
        }
        $value = Test-SyncoraConfigValue -Spec $spec -Value $layer.Value -Path $layer.Path -Origin $layer.Origin -Errors $errors
        Set-SyncoraConfigPathValue -Config $config -Path $layer.Path -Value $value
    }

    # Rules across fields.
    $window = $config['window']
    if ((Test-SyncoraInteger -Value $window['pastDays']) -and (Test-SyncoraInteger -Value $window['futureDays']) -and ($window['pastDays'] + $window['futureDays']) -gt 400) {
        $errors.Add(('{0}: window: expected pastDays + futureDays to be at most 400 (found {1}).' -f $Path, ($window['pastDays'] + $window['futureDays'])))
    }

    $needsServer = ($Mode -eq 'sync' -or $Mode -eq 'set_token')
    if ($needsServer -and -not $config['server']['url'] -and -not ($errors | Where-Object { $_ -match ': server\.url: ' })) {
        $errors.Add(('{0}: server.url: expected the address of your Syncora server, such as https://syncora.example.com (or set SYNCORA_SERVER_URL).' -f $Path))
    }

    if ($errors.Count -gt 0) {
        $message = "The configuration is invalid ({0} problem(s)):`n  - {1}" -f $errors.Count, ($errors -join "`n  - ")
        throw (New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message $message)
    }

    $sourceId = $config['sourceId']
    if ($needsServer -and (-not $sourceId -or $sourceId -eq $script:SyncoraPlaceholderSourceId)) {
        throw (New-SyncoraError -Code 'SOURCE_NOT_CONFIGURED' -Exit 2 -Message ("{0}: sourceId: not configured. Set it to the id of your Outlook source in the Syncora web app (Sources), or set SYNCORA_SOURCE_ID." -f $Path))
    }
    if ($sourceId) { $config['sourceId'] = $sourceId.ToLowerInvariant() }

    return $config
}
