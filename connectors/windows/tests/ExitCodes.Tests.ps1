BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}

Describe 'Exit code table' {
    It 'matches the epic table' {
        $SyncoraExit.Success | Should -Be 0
        $SyncoraExit.Unexpected | Should -Be 1
        $SyncoraExit.ConfigInvalid | Should -Be 2
        $SyncoraExit.TokenInvalid | Should -Be 3
        $SyncoraExit.OutlookUnavailable | Should -Be 4
        $SyncoraExit.ServerUnreachable | Should -Be 5
        $SyncoraExit.SnapshotRefused | Should -Be 6
        $SyncoraExit.RunInProgress | Should -Be 7
        $SyncoraExit.Partial | Should -Be 8
    }

    It 'is read-only' {
        ((Get-Variable -Name SyncoraExit).Options -band [System.Management.Automation.ScopedItemOptions]::ReadOnly) | Should -Be ([System.Management.Automation.ScopedItemOptions]::ReadOnly)
    }

    It 'has a meaning for every code 0-8' {
        foreach ($code in 0..8) {
            Get-SyncoraExitMeaning -Code $code | Should -Not -BeLike 'Unknown*'
        }
        Get-SyncoraExitMeaning -Code 7 | Should -Be 'Another run is in progress'
        Get-SyncoraExitMeaning -Code 42 | Should -Be 'Unknown exit code 42'
    }
}

Describe 'Typed errors' {
    It 'keeps the code, the exit code and the message' {
        $record = New-SyncoraError -Code 'CONFIG_INVALID' -Exit 2 -Message 'server.url: expected https'
        try { throw $record } catch { $info = Get-SyncoraErrorInfo -ErrorRecord $_ }
        $info.Typed | Should -BeTrue
        $info.Code | Should -Be 'CONFIG_INVALID'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -Be 'server.url: expected https'
    }

    It 'is found inside a wrapping exception' {
        $record = New-SyncoraError -Code 'OUTLOOK_UNAVAILABLE' -Exit 4 -Message 'x'
        $outer = New-Object System.Management.Automation.RuntimeException 'outer', $record.Exception
        $info = Get-SyncoraErrorInfo -ErrorRecord $outer
        $info.ExitCode | Should -Be 4
        $info.Code | Should -Be 'OUTLOOK_UNAVAILABLE'
    }

    It 'maps any other exception to exit 1 with its type and HResult, never its message' {
        try { throw (New-Object System.IO.IOException 'SUBJECT-MARKER-7f3a in a message') } catch { $info = Get-SyncoraErrorInfo -ErrorRecord $_ }
        $info.Typed | Should -BeFalse
        $info.ExitCode | Should -Be 1
        $info.Code | Should -Be 'UNEXPECTED'
        $info.ErrorType | Should -Be 'System.IO.IOException'
        $info.HResult | Should -BeOfType [int]
        $info.Message | Should -Not -Match 'MARKER'
    }

    It 'unwraps a .NET method exception to its inner type' {
        try { [void][int]::Parse('LOCATION-MARKER-9c2e') } catch { $info = Get-SyncoraErrorInfo -ErrorRecord $_ }
        $info.ErrorType | Should -Be 'System.FormatException'
        $info.Message | Should -Not -Match 'MARKER'
    }

    It 'rejects a malformed code' {
        { New-SyncoraError -Code 'not a code' -Exit 2 -Message 'x' } | Should -Throw
    }
}
