BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function New-TestRun {
        param([int]$ExitCode = 0, [string]$Code = 'OK')
        return [ordered]@{
            runId            = [guid]::NewGuid().ToString()
            startedAt        = [DateTime]::UtcNow.AddSeconds(-2)
            endedAt          = [DateTime]::UtcNow
            durationMs       = 2000
            mode             = 'sync'
            exitCode         = $ExitCode
            code             = $Code
            connectorVersion = '0.1.0'
            psVersion        = $PSVersionTable.PSVersion.ToString()
        }
    }
}

Describe 'status.json' {
    BeforeEach {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'status.json')
    }

    It 'records the last run, creating the directory' {
        $run = New-TestRun
        Write-SyncoraStatus -Path $path -Run $run | Should -BeTrue
        $status = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path))
        $status.version | Should -Be 1
        $status.lastRun.runId | Should -Be $run.runId
        $status.lastRun.exitCode | Should -Be 0
        $status.lastRun.code | Should -Be 'OK'
        $status.lastRun.durationMs | Should -Be 2000
        @($status.history).Count | Should -Be 1
    }

    It 'keeps the newest 20 runs, newest first' {
        $ids = @()
        for ($i = 0; $i -lt 25; $i++) {
            $run = New-TestRun
            $ids += $run.runId
            $null = Write-SyncoraStatus -Path $path -Run $run
        }
        $status = Read-SyncoraStatus -Path $path
        $status.history.Count | Should -Be 20
        $status.history[0]['runId'] | Should -Be $ids[24]
        $status.history[19]['runId'] | Should -Be $ids[5]
        $status.lastRun['runId'] | Should -Be $ids[24]
    }

    It 'keeps lastSuccessAt through failed runs' {
        $ok = New-TestRun -ExitCode 0
        $null = Write-SyncoraStatus -Path $path -Run $ok
        $null = Write-SyncoraStatus -Path $path -Run (New-TestRun -ExitCode 5 -Code 'SERVER_UNREACHABLE')
        $status = Read-SyncoraStatus -Path $path
        $status.lastRun['exitCode'] | Should -Be 5
        $status.lastSuccessAt | Should -Be (Format-SyncoraTimestamp -Value $ok.endedAt)
    }

    It 'accepts later fields (counts, token expiry) and drops unknown ones' {
        $run = New-TestRun
        $run['received'] = 12
        $run['tokenExpiresAt'] = '2027-01-09T18:00:00.000Z'
        $run['daysToExpiry'] = 30
        $run['subject'] = 'SUBJECT-MARKER-7f3a'
        $null = Write-SyncoraStatus -Path $path -Run $run
        $text = [IO.File]::ReadAllText($path)
        $text | Should -Not -Match 'MARKER'
        $status = Read-SyncoraStatus -Path $path
        $status.lastRun['received'] | Should -Be 12
        $status.lastRun['tokenExpiresAt'] | Should -Be '2027-01-09T18:00:00.000Z'
        $status.lastRun['daysToExpiry'] | Should -Be 30
        $status.lastRun['droppedFields'] | Should -Be 1
    }

    It 'starts over from a corrupt file' {
        Write-SyncoraTestFile -Path $path -Text '{ not json'
        Write-SyncoraStatus -Path $path -Run (New-TestRun) | Should -BeTrue
        @((Read-SyncoraStatus -Path $path).history).Count | Should -Be 1
    }

    It 're-sanitises an edited file' {
        Write-SyncoraTestFile -Path $path -Text '{ "version": 1, "lastRun": { "code": "OK", "note": "LOCATION-MARKER-9c2e" }, "history": [ { "code": "pat_TOKENMARKER0000", "body": "x" } ] }'
        $null = Write-SyncoraStatus -Path $path -Run (New-TestRun)
        $text = [IO.File]::ReadAllText($path)
        foreach ($marker in $PrivacyMarkers) { $text | Should -Not -Match $marker }
        (Read-SyncoraStatus -Path $path).history.Count | Should -Be 2
    }

    It 'never throws when the path cannot be written' {
        $file = [IO.Path]::Combine($TestDrive, 'blocker')
        [IO.File]::WriteAllText($file, 'x')
        { Write-SyncoraStatus -Path ([IO.Path]::Combine($file, 'status.json')) -Run (New-TestRun) } | Should -Not -Throw
        Write-SyncoraStatus -Path ([IO.Path]::Combine($file, 'status.json')) -Run (New-TestRun) | Should -BeFalse
    }

    It 'Read-SyncoraStatus returns $null for a missing file' {
        Read-SyncoraStatus -Path $path | Should -BeNullOrEmpty
    }
}
