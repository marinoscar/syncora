# lib/Privacy.ps1: the ports of sanitizeLocation and sanitizeSubject give the
# server's results (packages/contract/src/policy.ts), the policy fields, the
# filters and the availability rule.

BeforeDiscovery {
    $fixture = [IO.Path]::Combine($PSScriptRoot, 'fixtures', 'policy-cases.json')
    $policyCases = @((ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($fixture))).cases | ForEach-Object {
            @{ Text = $_.input; Location = $_.location; Subject = $_.subject; Shown = ($_.input.Substring(0, [Math]::Min(40, $_.input.Length)) -replace '[^\x20-\x7E]', '?') }
        })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}

Describe 'sanitizeLocation port (packages/contract/src/contract.test.ts)' {
    It 'drops meeting links, emails and phone numbers' {
        Get-SyncoraSanitizedLocation -Location 'Microsoft Teams Meeting' | Should -BeNullOrEmpty
        Get-SyncoraSanitizedLocation -Location 'https://zoom.us/j/123456789?pwd=abc' | Should -BeNullOrEmpty
        Get-SyncoraSanitizedLocation -Location 'Office, Floor 3; host@example.test' | Should -Be 'Office Floor 3'
    }

    It 'returns $null for $null and empty' {
        Get-SyncoraSanitizedLocation -Location $null | Should -BeNullOrEmpty
        Get-SyncoraSanitizedLocation -Location '' | Should -BeNullOrEmpty
    }
}

Describe 'Same results as the server for "<Shown>"' -ForEach $policyCases {
    # Expected values produced by packages/contract/dist/policy.js (tests/fixtures/policy-cases.json).
    It 'sanitizeLocation' {
        $actual = Get-SyncoraSanitizedLocation -Location $Text
        if ($null -eq $Location) { $actual | Should -BeNullOrEmpty }
        else { $actual | Should -BeExactly $Location }
    }

    It 'sanitizeSubject' {
        $actual = Get-SyncoraSanitizedSubject -Subject $Text
        if ($null -eq $Subject) { $actual | Should -BeNullOrEmpty }
        else { $actual | Should -BeExactly $Subject }
    }
}

Describe 'Policy fields' {
    BeforeAll {
        function New-Privacy {
            param([string]$Subject = 'omit', [string]$Location = 'omit', [string]$PrivateEvents = 'availabilityOnly', [bool]$Strip = $true)
            return [ordered]@{ subject = $Subject; location = $Location; privateEvents = $PrivateEvents; stripLinksFromLocation = $Strip }
        }
    }

    It 'withholds subject and location by default' {
        $r = Get-SyncoraPolicyContent -Privacy (New-Privacy) -Subject 'Board review' -Location 'Room 1'
        $r.Subject | Should -BeNullOrEmpty
        $r.Location | Should -BeNullOrEmpty
    }

    It 'sends a sanitised subject with subject send' {
        (Get-SyncoraPolicyContent -Privacy (New-Privacy -Subject 'send') -Subject ' Sync with a@b.test ').Subject | Should -Be 'Sync with'
    }

    It 'sanitises a sent location, or only trims and clips it when link stripping is off' {
        (Get-SyncoraPolicyContent -Privacy (New-Privacy -Location 'send') -Location 'Room 1, https://x.test/m').Location | Should -Be 'Room 1'
        (Get-SyncoraPolicyContent -Privacy (New-Privacy -Location 'send' -Strip $false) -Location '  Room 1, https://x.test/m  ').Location | Should -Be 'Room 1, https://x.test/m'
        (Get-SyncoraPolicyContent -Privacy (New-Privacy -Location 'send' -Strip $false) -Location ('x' * 700)).Location.Length | Should -Be 500
        (Get-SyncoraPolicyContent -Privacy (New-Privacy -Location 'send' -Strip $false) -Location '   ').Location | Should -BeNullOrEmpty
    }

    It 'makes a private event availability only, unless privateEvents is applyPolicy' {
        $only = Get-SyncoraPolicyContent -Privacy (New-Privacy -Subject 'send' -Location 'send') -Subject 'Doctor' -Location 'Clinic' -Private $true
        $only.Subject | Should -BeNullOrEmpty
        $only.Location | Should -BeNullOrEmpty
        $applied = Get-SyncoraPolicyContent -Privacy (New-Privacy -Subject 'send' -Location 'send' -PrivateEvents 'applyPolicy') -Subject 'Doctor' -Location 'Clinic' -Private $true
        $applied.Subject | Should -Be 'Doctor'
        $applied.Location | Should -Be 'Clinic'
    }
}

Describe 'Filters' {
    It 'matches categories exactly, ignoring case, split on commas and semicolons' {
        Test-SyncoraEventExcluded -Categories 'Red Category, Personal' -ExcludeCategories @('personal') | Should -BeTrue
        Test-SyncoraEventExcluded -Categories 'Red;Personal' -ExcludeCategories @('PERSONAL') | Should -BeTrue
        Test-SyncoraEventExcluded -Categories 'Personal stuff' -ExcludeCategories @('Personal') | Should -BeFalse
        Test-SyncoraEventExcluded -Categories '' -ExcludeCategories @('Personal') | Should -BeFalse
        Test-SyncoraEventExcluded -Categories $null -ExcludeCategories @('Personal') | Should -BeFalse
    }

    It 'matches subject patterns case-insensitively' {
        $filters = New-SyncoraSubjectFilter -Patterns @('^ooo\b', 'interview')
        Test-SyncoraEventExcluded -Subject 'OOO - travel' -SubjectFilters $filters | Should -BeTrue
        Test-SyncoraEventExcluded -Subject 'Final Interview' -SubjectFilters $filters | Should -BeTrue
        Test-SyncoraEventExcluded -Subject 'Planning' -SubjectFilters $filters | Should -BeFalse
        Test-SyncoraEventExcluded -Subject $null -SubjectFilters $filters | Should -BeFalse
    }

    It 'compiles patterns with a 100 ms timeout' {
        $filters = New-SyncoraSubjectFilter -Patterns @('a+')
        $filters[0].MatchTimeout | Should -Be ([TimeSpan]::FromMilliseconds(100))
        ($filters[0].Options -band [Text.RegularExpressions.RegexOptions]::IgnoreCase) | Should -Be ([Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    It 'excludes the event when a pattern times out' {
        $filters = New-SyncoraSubjectFilter -Patterns @('^(a+)+$')
        Test-SyncoraEventExcluded -Subject (('a' * 40) + '!') -SubjectFilters $filters | Should -BeTrue
    }

    It 'compiles nothing for an empty list' {
        (New-SyncoraSubjectFilter -Patterns @()).Count | Should -Be 0
    }
}

Describe 'Availability filter' {
    It 'keeps <Value> when <Include> is included: <Expected>' -TestCases @(
        @{ Value = 'busy'; Include = @('busy'); Expected = $true }
        @{ Value = 'free'; Include = @('busy'); Expected = $false }
        @{ Value = 'unknown'; Include = @('busy'); Expected = $true }
        @{ Value = 'unknown'; Include = @('free', 'tentative'); Expected = $false }
        @{ Value = 'working_elsewhere'; Include = @('working_elsewhere'); Expected = $true }
    ) {
        Test-SyncoraAvailabilityIncluded -Availability $Value -Include $Include | Should -Be $Expected
    }
}
