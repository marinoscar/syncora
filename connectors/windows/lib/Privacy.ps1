# The connector-side privacy policy and filters (VISION sections 4 and 7,
# issue #22). Pure functions: no Outlook, no file, no log.
#
# sanitizeLocation and sanitizeSubject are ports of the server's functions in
# packages/contract/src/policy.ts, with the same patterns and the same
# results. JavaScript's \d and \b are ASCII-only and its \s is a fixed set of
# Unicode spaces, while .NET's are Unicode-wide and slightly different, so the
# ports spell those classes out instead of using \d, \b and \s.
#
# The server applies its own policy again before storing (defence in depth);
# the connector's job is that excluded content never leaves this machine.

# JavaScript's \s (ECMAScript WhiteSpace and LineTerminator), as a class body.
$script:SyncoraJsSpace = '\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff'
# JavaScript's \w, for \b.
$script:SyncoraJsWord = 'A-Za-z0-9_'

$script:SyncoraPolicyTimeout = [TimeSpan]::FromSeconds(1)
$script:SyncoraIgnoreCase = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
$script:SyncoraCaseSensitive = [Text.RegularExpressions.RegexOptions]::CultureInvariant

function New-SyncoraPolicyRegex {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([regex])]
    param([string]$Pattern, [Text.RegularExpressions.RegexOptions]$Options)
    return (New-Object System.Text.RegularExpressions.Regex -ArgumentList $Pattern, $Options, $script:SyncoraPolicyTimeout)
}

# /\b(?:https?|ftp|teams|zoommtg|msteams|sip|tel|mailto):\/?\/?[^\s;,]*/gi
$script:SyncoraUrlRegex = New-SyncoraPolicyRegex -Options $script:SyncoraIgnoreCase -Pattern ('(?<![{0}])(?:https?|ftp|teams|zoommtg|msteams|sip|tel|mailto):/?/?[^{1};,]*' -f $script:SyncoraJsWord, $script:SyncoraJsSpace)
# /\bwww\.[^\s;,]+/gi
$script:SyncoraWwwRegex = New-SyncoraPolicyRegex -Options $script:SyncoraIgnoreCase -Pattern ('(?<![{0}])www\.[^{1};,]+' -f $script:SyncoraJsWord, $script:SyncoraJsSpace)
# /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g
$script:SyncoraEmailRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
# /\+?\(?\d[\d\s().-]{5,}\d/g
$script:SyncoraPhoneRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern ('\+?\(?[0-9][0-9{0}().-]{{5,}}[0-9]' -f $script:SyncoraJsSpace)
# /\b(microsoft teams meeting|teams meeting|zoom meeting|google meet|webex|meeting id|passcode|pin)\b:?/gi
$script:SyncoraMeetingRegex = New-SyncoraPolicyRegex -Options $script:SyncoraIgnoreCase -Pattern ('(?<![{0}])(microsoft teams meeting|teams meeting|zoom meeting|google meet|webex|meeting id|passcode|pin)(?![{0}]):?' -f $script:SyncoraJsWord)
# /[\s;,]+/g
$script:SyncoraSeparatorRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern ('[{0};,]+' -f $script:SyncoraJsSpace)
# /^[\s\-:;,.]+|[\s\-:;,.]+$/g
$script:SyncoraEdgeRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern ('^[{0}\-:;,.]+|[{0}\-:;,.]+\z' -f $script:SyncoraJsSpace)
# /\s+/g
$script:SyncoraSpaceRunRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern ('[{0}]+' -f $script:SyncoraJsSpace)
# String.prototype.trim()
$script:SyncoraTrimRegex = New-SyncoraPolicyRegex -Options $script:SyncoraCaseSensitive -Pattern ('^[{0}]+|[{0}]+\z' -f $script:SyncoraJsSpace)

function Limit-SyncoraText {
    # JavaScript's slice(0, n): the first n UTF-16 code units.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Text, [int]$Length)
    if ($Text.Length -le $Length) { return $Text }
    return $Text.Substring(0, $Length)
}

function Get-SyncoraSanitizedLocation {
    <#
    .SYNOPSIS
    sanitizeLocation (packages/contract/src/policy.ts): meeting links, e-mail
    addresses, phone numbers and meeting words removed; $null when fewer than
    two characters are left. At most 200 characters.

    .DESCRIPTION
    A pattern that runs out of time (1 s) gives $null: the location is
    withheld rather than sent unsanitised.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Location)

    if (-not $Location) { return $null }
    try {
        $cleaned = $script:SyncoraUrlRegex.Replace($Location, ' ')
        $cleaned = $script:SyncoraWwwRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraEmailRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraPhoneRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraMeetingRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraSeparatorRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraEdgeRegex.Replace($cleaned, '')
        $cleaned = $script:SyncoraTrimRegex.Replace($cleaned, '')
    }
    catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
        return $null
    }
    if ($cleaned.Length -lt 2) { return $null }
    return (Limit-SyncoraText -Text $cleaned -Length 200)
}

function Get-SyncoraSanitizedSubject {
    <#
    .SYNOPSIS
    sanitizeSubject (packages/contract/src/policy.ts): e-mail addresses
    removed, spaces collapsed, trimmed; $null when empty. At most 250 characters.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Subject)

    if (-not $Subject) { return $null }
    try {
        $cleaned = $script:SyncoraEmailRegex.Replace($Subject, ' ')
        $cleaned = $script:SyncoraSpaceRunRegex.Replace($cleaned, ' ')
        $cleaned = $script:SyncoraTrimRegex.Replace($cleaned, '')
    }
    catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
        return $null
    }
    if ($cleaned.Length -eq 0) { return $null }
    return (Limit-SyncoraText -Text $cleaned -Length 250)
}

function Get-SyncoraPlainLocation {
    <#
    .SYNOPSIS
    A location sent without link stripping (stripLinksFromLocation false):
    trimmed, at most 500 characters (the contract's limit); $null when empty.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Location)

    if (-not $Location) { return $null }
    $cleaned = $script:SyncoraTrimRegex.Replace($Location, '')
    if ($cleaned.Length -eq 0) { return $null }
    return (Limit-SyncoraText -Text $cleaned -Length 500)
}

function New-SyncoraSubjectFilter {
    <#
    .SYNOPSIS
    Compiles filters.excludeSubjectPatterns: .NET regular expressions,
    case-insensitive, each with a 100 ms match timeout. The configuration
    validator has already refused a pattern that does not compile.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no state.')]
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][AllowEmptyCollection()][object[]]$Patterns)

    $list = New-Object System.Collections.ArrayList
    foreach ($p in @($Patterns)) {
        if ($null -eq $p -or [string]$p -eq '') { continue }
        [void]$list.Add((New-Object System.Text.RegularExpressions.Regex -ArgumentList ([string]$p), ([Text.RegularExpressions.RegexOptions]::IgnoreCase), ([TimeSpan]::FromMilliseconds(100))))
    }
    return , $list.ToArray()
}

function Split-SyncoraCategory {
    <#
    .SYNOPSIS
    Outlook's Categories string ("Red, Personal") as trimmed names. Commas and
    semicolons both separate (Outlook joins with the list separator of some
    locales); splitting more can only exclude more.
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]])]
    param([AllowNull()][AllowEmptyString()][string]$Categories)

    if (-not $Categories) { return , [string[]]@() }
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($part in $Categories.Split([char[]]@(',', ';'))) {
        $name = $part.Trim()
        if ($name) { $names.Add($name) }
    }
    return , $names.ToArray()
}

function Test-SyncoraEventExcluded {
    <#
    .SYNOPSIS
    True when filters.excludeCategories or filters.excludeSubjectPatterns drop
    the event. Categories match exactly, ignoring case; patterns match the
    subject as Outlook holds it. A pattern that runs out of time excludes the
    event (the safe side).

    .PARAMETER SubjectFilters
    The compiled patterns (New-SyncoraSubjectFilter).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Subject,
        [AllowNull()][AllowEmptyString()][string]$Categories,
        [AllowNull()][AllowEmptyCollection()][object[]]$ExcludeCategories = @(),
        [AllowNull()][AllowEmptyCollection()][object[]]$SubjectFilters = @()
    )

    $excluded = @($ExcludeCategories | Where-Object { $null -ne $_ } | ForEach-Object { ([string]$_).Trim() })
    if ($excluded.Count -gt 0) {
        foreach ($name in (Split-SyncoraCategory -Categories $Categories)) {
            foreach ($x in $excluded) {
                if ([string]::Equals($name, $x, [StringComparison]::OrdinalIgnoreCase)) { return $true }
            }
        }
    }

    $text = ''
    if ($Subject) { $text = $Subject }
    foreach ($regex in @($SubjectFilters)) {
        if ($null -eq $regex) { continue }
        try {
            if ($regex.IsMatch($text)) { return $true }
        }
        catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
            return $true
        }
    }
    return $false
}

function Get-SyncoraPolicyContent {
    <#
    .SYNOPSIS
    Applies privacy.* to one event's subject and location. Returns
    @{ Subject; Location }, each $null when withheld.

    .DESCRIPTION
    privacy.subject send: sanitizeSubject; omit: $null (the default; subjects
    are opt-in, VISION section 4). privacy.location send: sanitizeLocation when
    stripLinksFromLocation is true, else trimmed and clipped to 500; omit:
    $null. A private event under privateEvents availabilityOnly gets neither.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] $Privacy,
        [AllowNull()][AllowEmptyString()][string]$Subject,
        [AllowNull()][AllowEmptyString()][string]$Location,
        [bool]$Private = $false
    )

    $result = @{ Subject = $null; Location = $null }
    if ($Private -and $Privacy['privateEvents'] -ne 'applyPolicy') { return $result }
    if ($Privacy['subject'] -eq 'send') {
        $result.Subject = Get-SyncoraSanitizedSubject -Subject $Subject
    }
    if ($Privacy['location'] -eq 'send') {
        if ($Privacy['stripLinksFromLocation'] -eq $false) {
            $result.Location = Get-SyncoraPlainLocation -Location $Location
        }
        else {
            $result.Location = Get-SyncoraSanitizedLocation -Location $Location
        }
    }
    return $result
}

function Test-SyncoraAvailabilityIncluded {
    <#
    .SYNOPSIS
    True when outlook.includeAvailability keeps an event of this availability.
    "unknown" (a BusyStatus Outlook added later) is treated as busy: it is kept
    only when "busy" is included, as the contract's default is busy.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Availability, [AllowNull()][AllowEmptyCollection()][object[]]$Include)

    $values = @($Include | ForEach-Object { [string]$_ })
    $probe = $Availability
    if ($probe -eq 'unknown') { $probe = 'busy' }
    return ($values -contains $probe)
}
