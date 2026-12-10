# lib/TimeZones.ps1: Windows time zone ids to IANA names.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}

Describe 'Windows to IANA' {
    It 'maps <Windows> to <Iana>' -TestCases @(
        @{ Windows = 'Pacific Standard Time'; Iana = 'America/Los_Angeles' }
        @{ Windows = 'Eastern Standard Time'; Iana = 'America/New_York' }
        @{ Windows = 'Central America Standard Time'; Iana = 'America/Guatemala' }
        @{ Windows = 'SA Pacific Standard Time'; Iana = 'America/Bogota' }
        @{ Windows = 'E. South America Standard Time'; Iana = 'America/Sao_Paulo' }
        @{ Windows = 'Argentina Standard Time'; Iana = 'America/Argentina/Buenos_Aires' }
        @{ Windows = 'GMT Standard Time'; Iana = 'Europe/London' }
        @{ Windows = 'W. Europe Standard Time'; Iana = 'Europe/Berlin' }
        @{ Windows = 'Romance Standard Time'; Iana = 'Europe/Paris' }
        @{ Windows = 'FLE Standard Time'; Iana = 'Europe/Kyiv' }
        @{ Windows = 'India Standard Time'; Iana = 'Asia/Kolkata' }
        @{ Windows = 'China Standard Time'; Iana = 'Asia/Shanghai' }
        @{ Windows = 'Tokyo Standard Time'; Iana = 'Asia/Tokyo' }
        @{ Windows = 'AUS Eastern Standard Time'; Iana = 'Australia/Sydney' }
        @{ Windows = 'New Zealand Standard Time'; Iana = 'Pacific/Auckland' }
        @{ Windows = 'UTC'; Iana = 'UTC' }
        @{ Windows = 'UTC-11'; Iana = 'Etc/GMT+11' }
        @{ Windows = '  pacific standard time '; Iana = 'America/Los_Angeles' }
    ) {
        Get-SyncoraIanaTimeZone -WindowsId $Windows | Should -BeExactly $Iana
    }

    It 'gives $null for an unknown, custom or empty id (never a guess)' {
        Get-SyncoraIanaTimeZone -WindowsId 'tzone://Microsoft/Custom' | Should -BeNullOrEmpty
        Get-SyncoraIanaTimeZone -WindowsId 'Mars Standard Time' | Should -BeNullOrEmpty
        Get-SyncoraIanaTimeZone -WindowsId '' | Should -BeNullOrEmpty
        Get-SyncoraIanaTimeZone -WindowsId $null | Should -BeNullOrEmpty
    }

    It 'holds only names the contract accepts' {
        $bad = @($script:SyncoraWindowsToIana.Values | Where-Object { $_ -cnotmatch '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){0,3}$|^UTC$' -or $_.Length -gt 64 })
        $bad | Should -BeNullOrEmpty
        $script:SyncoraWindowsToIana.Count | Should -BeGreaterThan 130
    }

    It 'covers every Windows zone .NET (ICU, CLDR) knows on this machine' -Skip:($null -eq [TimeZoneInfo].GetMethod('TryConvertIanaIdToWindowsId', [type[]]@([string], [string].MakeByRefType()))) {
        # PowerShell 7 only (.NET 6+). On Linux the system zones are IANA names,
        # on Windows they are Windows ids: collect the Windows ids either way.
        $windowsIds = @{}
        foreach ($tz in [TimeZoneInfo]::GetSystemTimeZones()) {
            $converted = $null
            if ([TimeZoneInfo]::TryConvertIanaIdToWindowsId($tz.Id, [ref]$converted)) { $windowsIds[$converted] = $true }
            elseif ([TimeZoneInfo]::TryConvertWindowsIdToIanaId($tz.Id, [ref]$converted)) { $windowsIds[$tz.Id] = $true }
        }
        $windowsIds.Count | Should -BeGreaterThan 0
        @($windowsIds.Keys | Where-Object { $null -eq (Get-SyncoraIanaTimeZone -WindowsId $_) } | Sort-Object) | Should -BeNullOrEmpty
    }
}
