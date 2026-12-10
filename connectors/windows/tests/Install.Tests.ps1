# Install-SyncoraConnector.ps1 and Uninstall-SyncoraConnector.ps1 (E02.8, #26).
# The logic runs on any platform against a fake %LOCALAPPDATA% and %APPDATA%,
# with the Windows-only wrappers (Task Scheduler, Unblock-File, the connector
# process) mocked; outside Windows a symbolic link stands in for the junction.
# The last two Describe blocks run on Windows only: they register a real task
# under a unique test folder and create a real junction.

BeforeDiscovery {
    # -Skip: is evaluated at discovery, so the flag is computed here.
    $IsWindowsLike = ($PSVersionTable.PSEdition -eq 'Desktop') -or ((Test-Path variable:IsWindows) -and $IsWindows)
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Install.ps1'))

    $script:TestSourceId = '3F2504E0-4F89-11D3-9A0C-0305E82C3301'
    $script:TestUrl = 'https://syncora.example.test'
    $script:TestUser = 'TESTPC\PersonA'

    function New-TestPackage {
        # A copy of the connector package with the given VERSION, plus files the
        # installer must leave out (tests/, tools/, TestResults/, dot files).
        param([string]$Version = '0.1.0')
        $dir = [IO.Path]::Combine($TestDrive, ('pkg-' + [guid]::NewGuid().ToString('N')))
        foreach ($relative in (Get-SyncoraPackageFile -SourceRoot $ConnectorRoot)) {
            $to = [IO.Path]::Combine($dir, $relative)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy([IO.Path]::Combine($ConnectorRoot, $relative), $to)
        }
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($dir, 'VERSION')) -Text ($Version + "`n")
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($dir, 'tests', 'X.Tests.ps1')) -Text '# test'
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($dir, 'tools', 'spike', 'probe.ps1')) -Text '# spike'
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($dir, 'TestResults', 'r.xml')) -Text '<x/>'
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($dir, '.gitignore')) -Text 'TestResults/'
        return $dir
    }

    function Get-TestRelativeFile {
        param([string]$Root)
        $full = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
        return @(Get-ChildItem -LiteralPath $full -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($full.Length + 1).Replace('\', '/') } | Sort-Object)
    }

    function Install-TestConnector {
        param([string]$Package, [hashtable]$Extra = @{})
        $params = @{
            SourceRoot     = $Package
            ServerUrl      = $script:TestUrl
            SourceId       = $script:TestSourceId
            SkipToken      = $true
            SkipTest       = $true
            NonInteractive = $true
            UserId         = $script:TestUser
            Now            = (New-Object DateTime 2026, 12, 10, 9, 0, 0)
        }
        foreach ($k in $Extra.Keys) { $params[$k] = $Extra[$k] }
        return (Install-SyncoraConnectorCore @params)
    }
}

Describe 'Get-SyncoraTaskDefinition' {
    BeforeAll {
        $current = 'C:\Users\PersonA\AppData\Local\Syncora\Connector\current'
        $start = New-Object DateTime 2026, 12, 10, 9, 2, 0
    }

    It 'Conhost (the default): conhost.exe --headless with the exact command line of the decision record' {
        $d = Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser -Start $start -SystemRoot 'C:\Windows'
        $d.Launcher | Should -Be 'Conhost'
        $d.Action.Execute | Should -BeExactly 'C:\Windows\System32\conhost.exe'
        $d.Action.Arguments | Should -BeExactly '--headless "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\PersonA\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive'
        $d.Action.WorkingDirectory | Should -BeExactly $current
    }

    It 'Hidden: powershell.exe -WindowStyle Hidden' {
        $d = Get-SyncoraTaskDefinition -CurrentPath ($current + '\') -UserId $TestUser -Start $start -SystemRoot 'C:\Windows\' -Launcher Hidden
        $d.Action.Execute | Should -BeExactly 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
        $d.Action.Arguments | Should -BeExactly '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\Users\PersonA\AppData\Local\Syncora\Connector\current\Invoke-SyncoraSync.ps1" -NonInteractive'
        $d.Action.WorkingDirectory | Should -BeExactly $current
    }

    It 'names the task \Syncora\Connector Sync and runs it as the user, only when logged on, not elevated' {
        $d = Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser -Start $start -Version '1.2.3'
        $d.TaskPath | Should -BeExactly '\Syncora\'
        $d.TaskName | Should -BeExactly 'Connector Sync'
        $d.Description | Should -Match 'version 1\.2\.3'
        $d.Principal.UserId | Should -BeExactly $TestUser
        $d.Principal.LogonType | Should -BeExactly 'Interactive'
        $d.Principal.RunLevel | Should -BeExactly 'Limited'
    }

    It 'triggers at log on + 2 minutes and every -IntervalMinutes with no end' {
        $d = Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser -Start $start -IntervalMinutes 90
        @($d.Triggers).Count | Should -Be 2
        $d.Triggers[0].Kind | Should -Be 'AtLogOn'
        $d.Triggers[0].User | Should -BeExactly $TestUser
        $d.Triggers[0].Delay | Should -BeExactly 'PT2M'
        $d.Triggers[1].Kind | Should -Be 'Repeat'
        $d.Triggers[1].Start | Should -Be $start
        $d.Triggers[1].Interval | Should -BeExactly 'PT1H30M'
        $d.Triggers[1].Duration | Should -BeNullOrEmpty
        (Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser).Triggers[1].Interval | Should -BeExactly 'PT1H'
    }

    It 'settings: no second instance, 15-minute limit, start when available, on battery, not hidden' {
        $s = (Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser).Settings
        $s.MultipleInstances | Should -BeExactly 'IgnoreNew'
        $s.ExecutionTimeLimit | Should -BeExactly 'PT15M'
        $s.StartWhenAvailable | Should -BeTrue
        $s.AllowStartIfOnBatteries | Should -BeTrue
        $s.DontStopIfGoingOnBatteries | Should -BeTrue
        $s.Hidden | Should -BeFalse
    }

    It 'refuses an interval under 15 minutes and an unknown launcher' {
        { Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser -IntervalMinutes 10 } | Should -Throw
        { Get-SyncoraTaskDefinition -CurrentPath $current -UserId $TestUser -Launcher Signed } | Should -Throw
    }
}

Describe 'Install-SyncoraConnectorCore' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        $installRoot = [IO.Path]::Combine($envInfo.Local, 'Syncora', 'Connector')
        $current = [IO.Path]::Combine($installRoot, 'current')
        $script:Registered = New-Object System.Collections.ArrayList
        Mock Unblock-SyncoraFile {}
        Mock Invoke-SyncoraConnectorProcess { return 0 }
        Mock Register-SyncoraScheduledTask { [void]$script:Registered.Add($Definition); return $null }
        Mock Get-SyncoraScheduledTaskInfo { return @{ Available = $true; Exists = $true; NextRunTime = (New-Object DateTime 2026, 12, 10, 9, 2, 0) } }
        Mock Test-SyncoraInteractive { return $false }
    }
    AfterEach {
        Restore-SyncoraTestEnvironment
    }

    It 'a fresh install copies the package, points current at it, creates the config and registers the task' {
        $package = New-TestPackage -Version '0.1.0'
        $summary = Install-TestConnector -Package $package

        $versionPath = [IO.Path]::Combine($installRoot, '0.1.0')
        $summary.Version | Should -Be '0.1.0'
        $summary.VersionPath | Should -Be $versionPath
        $installed = Get-TestRelativeFile -Root $versionPath
        $installed | Should -Contain 'Invoke-SyncoraSync.ps1'
        $installed | Should -Contain 'Install-SyncoraConnector.ps1'
        $installed | Should -Contain 'Get-SyncoraStatus.ps1'
        $installed | Should -Contain 'Uninstall-SyncoraConnector.ps1'
        $installed | Should -Contain 'lib/Install.ps1'
        $installed | Should -Contain 'config.schema.json'
        @($installed | Where-Object { $_ -match '^(tests|tools|TestResults)/' -or $_ -eq '.gitignore' }) | Should -BeNullOrEmpty
        $summary.FilesCopied | Should -Be $installed.Count
        Should -Invoke Unblock-SyncoraFile -Times $installed.Count -Exactly

        Get-SyncoraLinkTarget -Path $current | Should -Be ([IO.Path]::GetFullPath($versionPath))
        [IO.File]::Exists([IO.Path]::Combine($current, 'Invoke-SyncoraSync.ps1')) | Should -BeTrue
        @(Get-ChildItem -LiteralPath $installRoot -Force | Where-Object { $_.Name -like '.staging-*' }) | Should -BeNullOrEmpty

        Should -Invoke Invoke-SyncoraConnectorProcess -Times 0 -Exactly
        @($script:Registered).Count | Should -Be 1
        $script:Registered[0].Action.WorkingDirectory | Should -Be $current
        $script:Registered[0].Action.Arguments | Should -Match ([regex]::Escape('-File "' + $current))
        $script:Registered[0].Principal.UserId | Should -Be $TestUser
        $summary.TaskNextRun | Should -Not -BeNullOrEmpty
    }

    It 'creates config.json with the given url and source id and an absolute $schema to the installed schema' {
        $null = Install-TestConnector -Package (New-TestPackage)
        $envInfo.ConfigPath | Should -Exist
        $text = [IO.File]::ReadAllText($envInfo.ConfigPath)
        $text | Should -Match '^\{'
        $parsed = ConvertFrom-Json -InputObject $text
        $parsed.server.url | Should -BeExactly $TestUrl
        $parsed.sourceId | Should -BeExactly $TestSourceId.ToLowerInvariant()
        $parsed.'$schema' | Should -BeExactly (New-Object System.Uri ([IO.Path]::Combine($current, 'config.schema.json'))).AbsoluteUri
        $parsed.'$schema' | Should -Match '^file:///'
        # The rest is the example, unchanged.
        $parsed.window.futureDays | Should -Be 60
        $config = Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode 'sync'
        $config['sourceId'] | Should -Be $TestSourceId.ToLowerInvariant()
        $bytes = [IO.File]::ReadAllBytes($envInfo.ConfigPath)
        $bytes[0] | Should -Be 0x7B
    }

    It 'leaves an existing config.json alone and says so' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $before = [IO.File]::ReadAllText($envInfo.ConfigPath)
        $summary = Install-TestConnector -Package (New-TestPackage) -Extra @{ ServerUrl = 'https://other.example.test' }
        [IO.File]::ReadAllText($envInfo.ConfigPath) | Should -BeExactly $before
        $summary.ConfigCreated | Should -BeFalse
        ($summary.Warnings -join ' ') | Should -Match 'was not changed'
    }

    It 'asks for the url and source id when not given, in an interactive session' {
        Mock Test-SyncoraInteractive { return $true }
        $script:Answers = New-Object System.Collections.Queue
        foreach ($a in @('not a url', $TestUrl, $TestSourceId)) { $script:Answers.Enqueue($a) }
        Mock Read-SyncoraInstallInput { return $script:Answers.Dequeue() }
        Mock Write-Warning {}
        $null = Install-TestConnector -Package (New-TestPackage) -Extra @{ ServerUrl = ''; SourceId = ''; NonInteractive = $false }
        Should -Invoke Read-SyncoraInstallInput -Times 3 -Exactly
        (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($envInfo.ConfigPath))).server.url | Should -BeExactly $TestUrl
    }

    It 'refuses an invalid -ServerUrl or -SourceId (exit 2) and a missing one when nobody can be asked' {
        $package = New-TestPackage
        $e = { Install-TestConnector -Package $package -Extra @{ ServerUrl = 'http://syncora.example.test' } } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_INPUT_INVALID'
        (Get-SyncoraErrorInfo -ErrorRecord $e).ExitCode | Should -Be 2
        $e = { Install-TestConnector -Package $package -Extra @{ SourceId = '00000000-0000-0000-0000-000000000000' } } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_INPUT_INVALID'
        $e = { Install-TestConnector -Package $package -Extra @{ SourceId = '' } } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_INPUT_MISSING'
        $envInfo.ConfigPath | Should -Not -Exist
    }

    It 'asks for the token when none is saved, then runs the test' {
        $script:Calls = New-Object System.Collections.ArrayList
        Mock Invoke-SyncoraConnectorProcess { [void]$script:Calls.Add(($Arguments -join ' ')); return 0 }
        $summary = Install-TestConnector -Package (New-TestPackage) -Extra @{ SkipToken = $false; SkipTest = $false }
        @($script:Calls) | Should -Be @('-SetToken', '-Test')
        Should -Invoke Invoke-SyncoraConnectorProcess -ParameterFilter { $ScriptPath -eq [IO.Path]::Combine($current, 'Invoke-SyncoraSync.ps1') } -Times 2 -Exactly
        $summary.TokenExitCode | Should -Be 0
        $summary.TestExitCode | Should -Be 0
    }

    It 'does not ask for a token when one is saved, unless -SetToken' {
        Write-SyncoraTestFile -Path (Get-SyncoraCredentialPath) -Text '<saved/>'
        $script:Calls = New-Object System.Collections.ArrayList
        Mock Invoke-SyncoraConnectorProcess { [void]$script:Calls.Add(($Arguments -join ' ')); return 8 }
        $package = New-TestPackage
        $summary = Install-TestConnector -Package $package -Extra @{ SkipTest = $false }
        @($script:Calls) | Should -Be @('-Test')
        $summary.Warnings.Count | Should -Be 0
        $script:Calls.Clear()
        $null = Install-TestConnector -Package $package -Extra @{ SkipToken = $false; SetToken = $true }
        @($script:Calls) | Should -Be @('-SetToken')
    }

    It 'warns, and still schedules, when the token was not saved' {
        Mock Invoke-SyncoraConnectorProcess { return 3 }
        $summary = Install-TestConnector -Package (New-TestPackage) -Extra @{ SkipToken = $false }
        $summary.TokenExitCode | Should -Be 3
        ($summary.Warnings -join ' ') | Should -Match '-SetToken'
        @($script:Registered).Count | Should -Be 1
    }

    It 'passes -Launcher and -IntervalMinutes to the task' {
        $null = Install-TestConnector -Package (New-TestPackage) -Extra @{ Launcher = 'Hidden'; IntervalMinutes = 30 }
        $script:Registered[0].Launcher | Should -Be 'Hidden'
        $script:Registered[0].Action.Arguments | Should -Match '-WindowStyle Hidden'
        $script:Registered[0].Triggers[1].Interval | Should -Be 'PT30M'
        $script:Registered[0].Triggers[1].Start | Should -Be (New-Object DateTime 2026, 12, 10, 9, 2, 0)
    }

    It '-NoSchedule registers no task' {
        $summary = Install-TestConnector -Package (New-TestPackage) -Extra @{ NoSchedule = $true }
        Should -Invoke Register-SyncoraScheduledTask -Times 0 -Exactly
        $summary.Task | Should -BeNullOrEmpty
    }

    It 'an upgrade keeps the previous version, moves current and rewrites the task; older versions go' {
        $null = Install-TestConnector -Package (New-TestPackage -Version '0.1.0')
        $summary = Install-TestConnector -Package (New-TestPackage -Version '0.2.0')
        [IO.Path]::Combine($installRoot, '0.1.0') | Should -Exist
        [IO.Path]::Combine($installRoot, '0.2.0') | Should -Exist
        Get-SyncoraLinkTarget -Path $current | Should -Be ([IO.Path]::GetFullPath([IO.Path]::Combine($installRoot, '0.2.0')))
        $summary.Previous | Should -Be ([IO.Path]::GetFullPath([IO.Path]::Combine($installRoot, '0.1.0')))
        [IO.File]::ReadAllText([IO.Path]::Combine($current, 'VERSION')).Trim() | Should -Be '0.2.0'
        @($script:Registered).Count | Should -Be 2
        $script:Registered[1].Description | Should -Match '0\.2\.0'
        $script:Registered[1].Action.Arguments | Should -BeExactly $script:Registered[0].Action.Arguments

        $summary = Install-TestConnector -Package (New-TestPackage -Version '0.3.0')
        [IO.Path]::Combine($installRoot, '0.1.0') | Should -Not -Exist
        [IO.Path]::Combine($installRoot, '0.2.0') | Should -Exist
        $summary.Removed | Should -Be @('0.1.0')
    }

    It 'a same-version reinstall keeps the files unless -Force' {
        $package = New-TestPackage -Version '0.1.0'
        $null = Install-TestConnector -Package $package
        $readme = [IO.Path]::Combine($installRoot, '0.1.0', 'README.md')
        [IO.File]::WriteAllText($readme, 'changed')
        $summary = Install-TestConnector -Package $package
        [IO.File]::ReadAllText($readme) | Should -Be 'changed'
        ($summary.Warnings -join ' ') | Should -Match '-Force'
        @($script:Registered).Count | Should -Be 2
        $null = Install-TestConnector -Package $package -Extra @{ Force = $true }
        [IO.File]::ReadAllText($readme) | Should -Not -Be 'changed'
        Get-SyncoraLinkTarget -Path $current | Should -Be ([IO.Path]::GetFullPath([IO.Path]::Combine($installRoot, '0.1.0')))
    }

    It 'refuses to run from the installed folder' {
        $null = Install-TestConnector -Package (New-TestPackage)
        $e = { Install-TestConnector -Package ([IO.Path]::Combine($installRoot, '0.1.0')) } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_FROM_INSTALLED'
    }

    It 'refuses a package without a VERSION file' {
        $package = New-TestPackage
        [IO.File]::Delete([IO.Path]::Combine($package, 'VERSION'))
        $e = { Install-TestConnector -Package $package } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_PACKAGE_INVALID'
    }

    It 'refuses when current is a real folder, not a junction' {
        [void][IO.Directory]::CreateDirectory($current)
        $e = { Install-TestConnector -Package (New-TestPackage) } | Should -Throw -PassThru
        (Get-SyncoraErrorInfo -ErrorRecord $e).Code | Should -Be 'INSTALL_CURRENT_NOT_LINK'
    }

    It '-WhatIf changes nothing' {
        $summary = Install-TestConnector -Package (New-TestPackage) -Extra @{ SkipToken = $false; SkipTest = $false; WhatIf = $true }
        $installRoot | Should -Not -Exist
        $envInfo.ConfigPath | Should -Not -Exist
        Should -Invoke Invoke-SyncoraConnectorProcess -Times 0 -Exactly
        # The mock stands in for the real function, whose ShouldProcess is tested on Windows.
        $summary.Version | Should -Be '0.1.0'
    }
}

Describe 'Uninstall-SyncoraConnectorCore' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        $installRoot = [IO.Path]::Combine($envInfo.Local, 'Syncora', 'Connector')
        Mock Unblock-SyncoraFile {}
        Mock Invoke-SyncoraConnectorProcess { return 0 }
        Mock Register-SyncoraScheduledTask { return $null }
        Mock Get-SyncoraScheduledTaskInfo { return @{ Available = $true; Exists = $true; NextRunTime = $null } }
        Mock Unregister-SyncoraScheduledTask { return $true }
        Mock Test-SyncoraInteractive { return $false }
        $null = Install-TestConnector -Package (New-TestPackage)
        $credential = Get-SyncoraCredentialPath
        Write-SyncoraTestFile -Path $credential -Text '<saved/>'
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($envInfo.LogDir, 'connector-2026-12-10.jsonl')) -Text "{}`n"
        Write-SyncoraTestFile -Path $envInfo.StatusPath -Text '{}'
    }
    AfterEach {
        Restore-SyncoraTestEnvironment
    }

    It 'removes the task and the program files and keeps config, token, logs and status' {
        $summary = Uninstall-SyncoraConnectorCore
        Should -Invoke Unregister-SyncoraScheduledTask -Times 1 -Exactly
        $summary.TaskRemoved | Should -BeTrue
        $summary.FilesRemoved | Should -BeTrue
        $installRoot | Should -Not -Exist
        $envInfo.ConfigPath | Should -Exist
        $credential | Should -Exist
        $envInfo.LogDir | Should -Exist
        $envInfo.StatusPath | Should -Exist
        $summary.Kept.Count | Should -Be 4
        $summary.SourceId | Should -Be $TestSourceId.ToLowerInvariant()
    }

    It 'steps out of the program folder before deleting it' {
        Push-Location -LiteralPath ([IO.Path]::Combine($installRoot, 'current'))
        try {
            $null = Uninstall-SyncoraConnectorCore
            $installRoot | Should -Not -Exist
            (Get-Location).ProviderPath | Should -Not -BeLike ($installRoot + '*')
        }
        finally {
            Pop-Location
        }
    }

    It '-Purge -Force also removes config, token, logs and status, and the empty Syncora folders' {
        $summary = Uninstall-SyncoraConnectorCore -Purge -Force
        $installRoot | Should -Not -Exist
        $envInfo.ConfigPath | Should -Not -Exist
        $credential | Should -Not -Exist
        $envInfo.LogDir | Should -Not -Exist
        $envInfo.StatusPath | Should -Not -Exist
        [IO.Path]::Combine($envInfo.Local, 'Syncora') | Should -Not -Exist
        [IO.Path]::Combine($envInfo.Roaming, 'Syncora') | Should -Not -Exist
        $summary.ServerUrl | Should -Be $TestUrl
    }

    It '-Purge removes only the connector''s files from a logging.directory of the person''s choosing' {
        $custom = [IO.Path]::Combine($envInfo.Base, 'mylogs')
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($custom, 'connector-2026-12-09.jsonl')) -Text "{}`n"
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($custom, 'other.txt')) -Text 'keep'
        $config = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($envInfo.ConfigPath))
        $config.logging.directory = $custom
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $config
        $null = Uninstall-SyncoraConnectorCore -Purge -Force
        [IO.Path]::Combine($custom, 'connector-2026-12-09.jsonl') | Should -Not -Exist
        [IO.Path]::Combine($custom, 'other.txt') | Should -Exist
    }

    It '-Purge -WhatIf deletes nothing' {
        $null = Uninstall-SyncoraConnectorCore -Purge -WhatIf
        $installRoot | Should -Exist
        $envInfo.ConfigPath | Should -Exist
        $credential | Should -Exist
        $envInfo.StatusPath | Should -Exist
    }
}

Describe 'Install and uninstall scripts' {
    It '<_> parses and has -WhatIf' -ForEach @('Install-SyncoraConnector.ps1', 'Uninstall-SyncoraConnector.ps1') {
        $command = Get-Command -Name ([IO.Path]::Combine($ConnectorRoot, $_))
        $command.Parameters.Keys | Should -Contain 'WhatIf'
    }

    It 'the installer refuses an invalid -ServerUrl with exit 2, before copying anything' {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
        try {
            $result = Invoke-SyncoraTestProcess -Script ([IO.Path]::Combine($ConnectorRoot, 'Install-SyncoraConnector.ps1')) -Arguments @('-ServerUrl', 'ftp://x', '-SourceId', $TestSourceId, '-SkipToken', '-SkipTest', '-NoSchedule', '-NonInteractive')
            $result.ExitCode | Should -Be 2
            $result.StdErr | Should -Match 'ServerUrl'
            [IO.Path]::Combine($envInfo.Local, 'Syncora', 'Connector') | Should -Not -Exist
        }
        finally {
            Restore-SyncoraTestEnvironment
        }
    }
}

Describe 'Task Scheduler (Windows)' -Skip:(-not $IsWindowsLike) {
    BeforeAll {
        $folder = 'SyncoraTest-' + [guid]::NewGuid().ToString('N')
        $taskPath = '\' + $folder + '\'
        $current = [IO.Path]::Combine($TestDrive, 'Connector', 'current')
        $start = [DateTime]::Now.AddDays(1).Date.AddHours(9)
        $definition = Get-SyncoraTaskDefinition -CurrentPath $current -UserId (Get-SyncoraTaskUserId) -Start $start -IntervalMinutes 60 -TaskPath $taskPath -TaskName 'Connector Sync' -Version '0.0.1'
        $null = Register-SyncoraScheduledTask -Definition $definition
        $task = Get-ScheduledTask -TaskPath $taskPath -TaskName 'Connector Sync'
    }
    AfterAll {
        Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
        $null = Remove-SyncoraTaskFolder -Name $folder
    }

    It 'registers the action exactly as defined' {
        $action = @($task.Actions)[0]
        $action.Execute | Should -BeExactly $definition.Action.Execute
        $action.Arguments | Should -BeExactly $definition.Action.Arguments
        $action.WorkingDirectory | Should -BeExactly $current
        $action.Execute | Should -Match 'conhost\.exe$'
    }

    It 'registers the log-on trigger (2 minutes) and the repeating trigger (1 hour, no end)' {
        $logon = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' })
        $logon.Count | Should -Be 1
        [Xml.XmlConvert]::ToTimeSpan($logon[0].Delay) | Should -Be (New-TimeSpan -Minutes 2)
        $logon[0].UserId | Should -Not -BeNullOrEmpty
        $time = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskTimeTrigger' })
        $time.Count | Should -Be 1
        [Xml.XmlConvert]::ToTimeSpan($time[0].Repetition.Interval) | Should -Be (New-TimeSpan -Hours 1)
        $time[0].Repetition.Duration | Should -BeNullOrEmpty
        [DateTime]::Parse($time[0].StartBoundary) | Should -Be $start
    }

    It 'registers the settings' {
        $s = $task.Settings
        [string]$s.MultipleInstances | Should -Be 'IgnoreNew'
        [Xml.XmlConvert]::ToTimeSpan($s.ExecutionTimeLimit) | Should -Be (New-TimeSpan -Minutes 15)
        $s.StartWhenAvailable | Should -BeTrue
        $s.DisallowStartIfOnBatteries | Should -BeFalse
        $s.StopIfGoingOnBatteries | Should -BeFalse
        $s.Hidden | Should -BeFalse
    }

    It 'registers the principal: this user, only when logged on, not elevated' {
        $p = $task.Principal
        [string]$p.LogonType | Should -Be 'Interactive'
        [string]$p.RunLevel | Should -Be 'Limited'
        $p.UserId | Should -BeLike ('*' + $env:USERNAME)
    }

    It 'Get-SyncoraScheduledTaskInfo reads it back' {
        $info = Get-SyncoraScheduledTaskInfo -TaskPath $taskPath -TaskName 'Connector Sync'
        $info.Exists | Should -BeTrue
        $info.State | Should -Be 'Ready'
        $info.LastRunTime | Should -BeNullOrEmpty
        $info.NextRunTime | Should -Not -BeNullOrEmpty
        $info.Arguments | Should -BeExactly $definition.Action.Arguments
    }

    It 'registering again replaces the task (an upgrade)' {
        $hidden = Get-SyncoraTaskDefinition -CurrentPath $current -UserId (Get-SyncoraTaskUserId) -Start $start -Launcher Hidden -TaskPath $taskPath -TaskName 'Connector Sync'
        $null = Register-SyncoraScheduledTask -Definition $hidden
        $again = Get-ScheduledTask -TaskPath $taskPath -TaskName 'Connector Sync'
        @($again.Actions)[0].Arguments | Should -BeExactly $hidden.Action.Arguments
        @(Get-ScheduledTask -TaskPath $taskPath).Count | Should -Be 1
    }

    It 'Unregister-SyncoraScheduledTask removes the task and its empty folder' {
        Unregister-SyncoraScheduledTask -TaskPath $taskPath -TaskName 'Connector Sync' | Should -BeTrue
        Get-ScheduledTask -TaskPath $taskPath -TaskName 'Connector Sync' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        $service = New-Object -ComObject Schedule.Service
        $service.Connect()
        { $service.GetFolder($taskPath.TrimEnd('\')) } | Should -Throw
    }
}

Describe 'Junction (Windows)' -Skip:(-not $IsWindowsLike) {
    It 'creates a junction, switches it and removes it without touching the targets' {
        $root = [IO.Path]::Combine($TestDrive, 'junction')
        $a = [IO.Path]::Combine($root, '0.1.0')
        $b = [IO.Path]::Combine($root, '0.2.0')
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($a, 'VERSION')) -Text '0.1.0'
        Write-SyncoraTestFile -Path ([IO.Path]::Combine($b, 'VERSION')) -Text '0.2.0'
        $link = [IO.Path]::Combine($root, 'current')

        Set-SyncoraCurrentVersion -CurrentPath $link -Target $a | Should -BeNullOrEmpty
        (Get-Item -LiteralPath $link -Force).LinkType | Should -Be 'Junction'
        [IO.File]::ReadAllText([IO.Path]::Combine($link, 'VERSION')) | Should -Be '0.1.0'

        Set-SyncoraCurrentVersion -CurrentPath $link -Target $b | Should -Be $a
        Get-SyncoraLinkTarget -Path $link | Should -Be $b
        [IO.File]::ReadAllText([IO.Path]::Combine($link, 'VERSION')) | Should -Be '0.2.0'

        Remove-SyncoraLink -Path $link
        $link | Should -Not -Exist
        [IO.Path]::Combine($a, 'VERSION') | Should -Exist
        [IO.Path]::Combine($b, 'VERSION') | Should -Exist
    }
}
