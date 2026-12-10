# Windows time zone ids (what Outlook's StartTimeZone.ID returns) to IANA
# names (what the snapshot contract carries in timeZone).
#
# Windows PowerShell 5.1 runs on .NET Framework, which has no
# TimeZoneInfo.TryConvertWindowsIdToIanaId, so the map is data here. It is the
# CLDR windowsZones table, territory "001" (the zone's main IANA name), using
# current canonical IANA names (Asia/Kolkata, Europe/Kyiv, America/Nuuk ...),
# plus a few legacy Windows ids that older Outlook items still carry.
#
# An id that is not in the map (a custom zone, "tzone://Microsoft/Custom", a
# zone Windows added later) gives $null: the event is sent without timeZone,
# never with a guess. Timed events carry UTC instants anyway; timeZone is
# informational for the destination.

$script:SyncoraWindowsToIana = @{
    # UTC and fixed offsets
    'Dateline Standard Time'          = 'Etc/GMT+12'
    'UTC-11'                          = 'Etc/GMT+11'
    'UTC-09'                          = 'Etc/GMT+9'
    'UTC-08'                          = 'Etc/GMT+8'
    'UTC-02'                          = 'Etc/GMT+2'
    'Mid-Atlantic Standard Time'      = 'Etc/GMT+2'
    'UTC'                             = 'UTC'
    'Coordinated Universal Time'      = 'UTC'
    'UTC+12'                          = 'Etc/GMT-12'
    'UTC+13'                          = 'Etc/GMT-13'

    # North America, Central America and the Caribbean
    'Aleutian Standard Time'          = 'America/Adak'
    'Hawaiian Standard Time'          = 'Pacific/Honolulu'
    'Alaskan Standard Time'           = 'America/Anchorage'
    'Pacific Standard Time (Mexico)'  = 'America/Tijuana'
    'Pacific Standard Time'           = 'America/Los_Angeles'
    'US Mountain Standard Time'       = 'America/Phoenix'
    'Mountain Standard Time (Mexico)' = 'America/Mazatlan'
    'Mexico Standard Time 2'          = 'America/Chihuahua'
    'Mountain Standard Time'          = 'America/Denver'
    'Yukon Standard Time'             = 'America/Whitehorse'
    'Central America Standard Time'   = 'America/Guatemala'
    'Central Standard Time'           = 'America/Chicago'
    'Central Standard Time (Mexico)'  = 'America/Mexico_City'
    'Mexico Standard Time'            = 'America/Mexico_City'
    'Canada Central Standard Time'    = 'America/Regina'
    'Eastern Standard Time (Mexico)'  = 'America/Cancun'
    'Eastern Standard Time'           = 'America/New_York'
    'US Eastern Standard Time'        = 'America/Indiana/Indianapolis'
    'Haiti Standard Time'             = 'America/Port-au-Prince'
    'Cuba Standard Time'              = 'America/Havana'
    'Turks And Caicos Standard Time'  = 'America/Grand_Turk'
    'Atlantic Standard Time'          = 'America/Halifax'
    'Newfoundland Standard Time'      = 'America/St_Johns'
    'Greenland Standard Time'         = 'America/Nuuk'
    'Saint Pierre Standard Time'      = 'America/Miquelon'

    # South America and the South Pacific coast
    'Easter Island Standard Time'     = 'Pacific/Easter'
    'SA Pacific Standard Time'        = 'America/Bogota'
    'Paraguay Standard Time'          = 'America/Asuncion'
    'Venezuela Standard Time'         = 'America/Caracas'
    'Central Brazilian Standard Time' = 'America/Cuiaba'
    'SA Western Standard Time'        = 'America/La_Paz'
    'Pacific SA Standard Time'        = 'America/Santiago'
    'Tocantins Standard Time'         = 'America/Araguaina'
    'E. South America Standard Time'  = 'America/Sao_Paulo'
    'SA Eastern Standard Time'        = 'America/Cayenne'
    'Argentina Standard Time'         = 'America/Argentina/Buenos_Aires'
    'Montevideo Standard Time'        = 'America/Montevideo'
    'Magallanes Standard Time'        = 'America/Punta_Arenas'
    'Bahia Standard Time'             = 'America/Bahia'

    # Atlantic, Europe and Africa
    'Azores Standard Time'            = 'Atlantic/Azores'
    'Cape Verde Standard Time'        = 'Atlantic/Cape_Verde'
    'GMT Standard Time'               = 'Europe/London'
    'Greenwich Standard Time'         = 'Atlantic/Reykjavik'
    'Sao Tome Standard Time'          = 'Africa/Sao_Tome'
    'Morocco Standard Time'           = 'Africa/Casablanca'
    'W. Europe Standard Time'         = 'Europe/Berlin'
    'Central Europe Standard Time'    = 'Europe/Budapest'
    'Romance Standard Time'           = 'Europe/Paris'
    'Central European Standard Time'  = 'Europe/Warsaw'
    'W. Central Africa Standard Time' = 'Africa/Lagos'
    'GTB Standard Time'               = 'Europe/Bucharest'
    'Egypt Standard Time'             = 'Africa/Cairo'
    'E. Europe Standard Time'         = 'Europe/Chisinau'
    'South Africa Standard Time'      = 'Africa/Johannesburg'
    'FLE Standard Time'               = 'Europe/Kyiv'
    'South Sudan Standard Time'       = 'Africa/Juba'
    'Kaliningrad Standard Time'       = 'Europe/Kaliningrad'
    'Sudan Standard Time'             = 'Africa/Khartoum'
    'Libya Standard Time'             = 'Africa/Tripoli'
    'Namibia Standard Time'           = 'Africa/Windhoek'
    'Turkey Standard Time'            = 'Europe/Istanbul'
    'Belarus Standard Time'           = 'Europe/Minsk'
    'Russian Standard Time'           = 'Europe/Moscow'
    'E. Africa Standard Time'         = 'Africa/Nairobi'
    'Volgograd Standard Time'         = 'Europe/Volgograd'
    'Astrakhan Standard Time'         = 'Europe/Astrakhan'
    'Russia Time Zone 3'              = 'Europe/Samara'
    'Saratov Standard Time'           = 'Europe/Saratov'
    'Mauritius Standard Time'         = 'Indian/Mauritius'

    # Middle East and Asia
    'Jordan Standard Time'            = 'Asia/Amman'
    'Middle East Standard Time'       = 'Asia/Beirut'
    'Syria Standard Time'             = 'Asia/Damascus'
    'West Bank Standard Time'         = 'Asia/Hebron'
    'Israel Standard Time'            = 'Asia/Jerusalem'
    'Arabic Standard Time'            = 'Asia/Baghdad'
    'Arab Standard Time'              = 'Asia/Riyadh'
    'Iran Standard Time'              = 'Asia/Tehran'
    'Arabian Standard Time'           = 'Asia/Dubai'
    'Azerbaijan Standard Time'        = 'Asia/Baku'
    'Georgian Standard Time'          = 'Asia/Tbilisi'
    'Caucasus Standard Time'          = 'Asia/Yerevan'
    'Armenian Standard Time'          = 'Asia/Yerevan'
    'Afghanistan Standard Time'       = 'Asia/Kabul'
    'West Asia Standard Time'         = 'Asia/Tashkent'
    'Qyzylorda Standard Time'         = 'Asia/Qyzylorda'
    'Ekaterinburg Standard Time'      = 'Asia/Yekaterinburg'
    'Pakistan Standard Time'          = 'Asia/Karachi'
    'India Standard Time'             = 'Asia/Kolkata'
    'Sri Lanka Standard Time'         = 'Asia/Colombo'
    'Nepal Standard Time'             = 'Asia/Kathmandu'
    'Central Asia Standard Time'      = 'Asia/Bishkek'
    'Bangladesh Standard Time'        = 'Asia/Dhaka'
    'Omsk Standard Time'              = 'Asia/Omsk'
    'Myanmar Standard Time'           = 'Asia/Yangon'
    'SE Asia Standard Time'           = 'Asia/Bangkok'
    'Altai Standard Time'             = 'Asia/Barnaul'
    'W. Mongolia Standard Time'       = 'Asia/Hovd'
    'North Asia Standard Time'        = 'Asia/Krasnoyarsk'
    'N. Central Asia Standard Time'   = 'Asia/Novosibirsk'
    'Tomsk Standard Time'             = 'Asia/Tomsk'
    'China Standard Time'             = 'Asia/Shanghai'
    'North Asia East Standard Time'   = 'Asia/Irkutsk'
    'Singapore Standard Time'         = 'Asia/Singapore'
    'Taipei Standard Time'            = 'Asia/Taipei'
    'Ulaanbaatar Standard Time'       = 'Asia/Ulaanbaatar'
    'Transbaikal Standard Time'       = 'Asia/Chita'
    'Tokyo Standard Time'             = 'Asia/Tokyo'
    'North Korea Standard Time'       = 'Asia/Pyongyang'
    'Korea Standard Time'             = 'Asia/Seoul'
    'Yakutsk Standard Time'           = 'Asia/Yakutsk'
    'Vladivostok Standard Time'       = 'Asia/Vladivostok'
    'Russia Time Zone 10'             = 'Asia/Srednekolymsk'
    'Magadan Standard Time'           = 'Asia/Magadan'
    'Sakhalin Standard Time'          = 'Asia/Sakhalin'
    'Russia Time Zone 11'             = 'Asia/Kamchatka'
    'Kamchatka Standard Time'         = 'Asia/Kamchatka'

    # Australia and the Pacific
    'W. Australia Standard Time'      = 'Australia/Perth'
    'Aus Central W. Standard Time'    = 'Australia/Eucla'
    'Cen. Australia Standard Time'    = 'Australia/Adelaide'
    'AUS Central Standard Time'       = 'Australia/Darwin'
    'E. Australia Standard Time'      = 'Australia/Brisbane'
    'AUS Eastern Standard Time'       = 'Australia/Sydney'
    'Tasmania Standard Time'          = 'Australia/Hobart'
    'Lord Howe Standard Time'         = 'Australia/Lord_Howe'
    'West Pacific Standard Time'      = 'Pacific/Port_Moresby'
    'Bougainville Standard Time'      = 'Pacific/Bougainville'
    'Norfolk Standard Time'           = 'Pacific/Norfolk'
    'Central Pacific Standard Time'   = 'Pacific/Guadalcanal'
    'New Zealand Standard Time'       = 'Pacific/Auckland'
    'Fiji Standard Time'              = 'Pacific/Fiji'
    'Chatham Islands Standard Time'   = 'Pacific/Chatham'
    'Tonga Standard Time'             = 'Pacific/Tongatapu'
    'Samoa Standard Time'             = 'Pacific/Apia'
    'Line Islands Standard Time'      = 'Pacific/Kiritimati'
    'Marquesas Standard Time'         = 'Pacific/Marquesas'
}

# The contract's timeZone rule (packages/contract/src/snapshot.ts).
$script:SyncoraIanaPattern = '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){0,3}$|^UTC$'

function Get-SyncoraIanaTimeZone {
    <#
    .SYNOPSIS
    The IANA name of a Windows time zone id, or $null when it is not known.
    Matching is case-insensitive; surrounding spaces are ignored.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$WindowsId)

    if (-not $WindowsId) { return $null }
    $key = $WindowsId.Trim()
    if (-not $key -or -not $script:SyncoraWindowsToIana.ContainsKey($key)) { return $null }
    $iana = [string]$script:SyncoraWindowsToIana[$key]
    if ($iana.Length -gt 64 -or $iana -cnotmatch $script:SyncoraIanaPattern) { return $null }
    return $iana
}
