# Install, schedule and uninstall the Syncora Windows connector, per user and
# without administrator rights (E02.8, #26; the window decision is
# docs/decisions/connector-windowless-run.md, #19).
#
# Layout:
#   %LOCALAPPDATA%\Syncora\Connector\<version>\   one folder per installed version
#   %LOCALAPPDATA%\Syncora\Connector\current      a directory junction to the installed version
#   %APPDATA%\Syncora\config.json                 created from config.example.json
#   Task Scheduler: \Syncora\Connector Sync       runs current\Invoke-SyncoraSync.ps1
#
# Every Windows-only call (Unblock-File, the junction, the ScheduledTasks
# cmdlets, the Task Scheduler COM folder, starting the connector in a new
# process, Read-Host) goes through one small wrapper here, so the logic is
# tested with mocks on any platform. The task definition is plain data
# (Get-SyncoraTaskDefinition); Register-SyncoraScheduledTask turns it into the
# real cmdlets' objects.

$script:SyncoraTaskPath = '\Syncora\'
$script:SyncoraTaskName = 'Connector Sync'
$script:SyncoraTaskFolderName = 'Syncora'
# Never copied into the installed folder (development, spike, packaging and its output).
$script:SyncoraPackageExclude = @('tests', 'tools', 'TestResults', 'build', 'dist')
$script:SyncoraVersionPattern = '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$'
$script:SyncoraGuidInputPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$script:SyncoraLaunchers = @('Conhost', 'Hidden')
# Task Scheduler's "never run" LastRunTime is 1999-11-30; anything before 2000 means none.
$script:SyncoraTaskTimeFloor = New-Object DateTime 2000, 1, 1

function Get-SyncoraInstallRoot {
    # %LOCALAPPDATA%\Syncora\Connector
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [IO.Path]::Combine((Get-SyncoraLocalDataDirectory), 'Connector')
}

function Get-SyncoraCurrentPath {
    # %LOCALAPPDATA%\Syncora\Connector\current (the junction)
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [IO.Path]::Combine((Get-SyncoraInstallRoot), 'current')
}

function Get-SyncoraSystemRoot {
    # %SystemRoot%, C:\Windows when unset (tests on Linux).
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:SystemRoot) { return $env:SystemRoot.TrimEnd('\') }
    return 'C:\Windows'
}

function Get-SyncoraWindowsPowerShellPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$SystemRoot = (Get-SyncoraSystemRoot))
    return ($SystemRoot.TrimEnd('\') + '\System32\WindowsPowerShell\v1.0\powershell.exe')
}

function ConvertTo-SyncoraTaskDuration {
    # A TimeSpan as Task Scheduler writes it: PT2M, PT15M, PT1H ...
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][TimeSpan]$Value)
    return [Xml.XmlConvert]::ToString($Value)
}

function Get-SyncoraTaskUserId {
    # DOMAIN\user of the person running the installer. The task runs as them.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    try {
        $name = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        if ($name) { return $name }
    }
    catch {
        $null = $_
    }
    if ($env:USERDOMAIN -and $env:USERNAME) { return ($env:USERDOMAIN + '\' + $env:USERNAME) }
    return [Environment]::UserName
}

function Get-SyncoraTaskDefinition {
    <#
    .SYNOPSIS
    The scheduled task as plain data: the exact command line of the decision
    record (docs/decisions/connector-windowless-run.md), triggers, settings
    and principal. Register-SyncoraScheduledTask registers it.

    .PARAMETER Launcher
    Conhost (default; conhost.exe --headless, no window) or Hidden
    (powershell.exe -WindowStyle Hidden; flashes a window, for machines where
    conhost --headless is blocked).

    .PARAMETER CurrentPath
    The folder the task runs from: %LOCALAPPDATA%\Syncora\Connector\current.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)][string]$CurrentPath,
        [Parameter(Mandatory = $true)][string]$UserId,
        [ValidateSet('Conhost', 'Hidden')][string]$Launcher = 'Conhost',
        [ValidateRange(15, 1440)][int]$IntervalMinutes = 60,
        [DateTime]$Start = ([DateTime]::Now.AddMinutes(2)),
        [string]$SystemRoot = (Get-SyncoraSystemRoot),
        [string]$Version = '',
        [string]$TaskPath = $script:SyncoraTaskPath,
        [string]$TaskName = $script:SyncoraTaskName
    )

    $current = $CurrentPath.TrimEnd('\', '/')
    $separator = '\'
    if ($current.Contains('/') -and -not $current.Contains('\')) { $separator = '/' }
    $script = $current + $separator + 'Invoke-SyncoraSync.ps1'
    $powershell = Get-SyncoraWindowsPowerShellPath -SystemRoot $SystemRoot
    # -NonInteractive twice: PowerShell's (no prompt from the host) and the
    # connector's own (never ask for a token; exit 3 instead).
    $common = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -NonInteractive' -f $script
    switch ($Launcher) {
        'Conhost' {
            $execute = $SystemRoot.TrimEnd('\') + '\System32\conhost.exe'
            $arguments = '--headless "{0}" {1}' -f $powershell, $common
        }
        'Hidden' {
            $execute = $powershell
            $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -NonInteractive' -f $script
        }
    }
    $description = 'Syncora connector: sends selected Outlook calendar events to your Syncora server. Installed by Install-SyncoraConnector.ps1'
    if ($Version) { $description += (' (version {0})' -f $Version) }
    $description += '. Remove it with Uninstall-SyncoraConnector.ps1.'

    return [ordered]@{
        TaskPath    = $TaskPath
        TaskName    = $TaskName
        Description = $description
        Launcher    = $Launcher
        Action      = [ordered]@{ Execute = $execute; Arguments = $arguments; WorkingDirectory = $current }
        Triggers    = @(
            [ordered]@{ Kind = 'AtLogOn'; User = $UserId; Delay = (ConvertTo-SyncoraTaskDuration -Value (New-TimeSpan -Minutes 2)) },
            [ordered]@{ Kind = 'Repeat'; Start = $Start; Interval = (ConvertTo-SyncoraTaskDuration -Value (New-TimeSpan -Minutes $IntervalMinutes)); Duration = $null }
        )
        Settings    = [ordered]@{
            MultipleInstances          = 'IgnoreNew'
            ExecutionTimeLimit         = (ConvertTo-SyncoraTaskDuration -Value (New-TimeSpan -Minutes 15))
            StartWhenAvailable         = $true
            AllowStartIfOnBatteries    = $true
            DontStopIfGoingOnBatteries = $true
            Hidden                     = $false
        }
        Principal   = [ordered]@{ UserId = $UserId; LogonType = 'Interactive'; RunLevel = 'Limited' }
    }
}

function Register-SyncoraScheduledTask {
    <#
    .SYNOPSIS
    Registers (or replaces) the task Get-SyncoraTaskDefinition describes, with
    the ScheduledTasks cmdlets. Windows only. Returns the registered task.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)] $Definition)

    $target = $Definition.TaskPath + $Definition.TaskName
    if (-not $PSCmdlet.ShouldProcess($target, 'Register the scheduled task')) { return $null }

    $a = $Definition.Action
    $action = New-ScheduledTaskAction -Execute $a.Execute -Argument $a.Arguments -WorkingDirectory $a.WorkingDirectory
    $triggers = New-Object System.Collections.ArrayList
    foreach ($t in $Definition.Triggers) {
        if ($t.Kind -eq 'AtLogOn') {
            $trigger = New-ScheduledTaskTrigger -AtLogOn -User $t.User
            $trigger.Delay = $t.Delay
        }
        else {
            # No -RepetitionDuration: the repetition never ends (Windows 10 and later).
            $trigger = New-ScheduledTaskTrigger -Once -At $t.Start -RepetitionInterval ([Xml.XmlConvert]::ToTimeSpan($t.Interval))
            if ($null -ne $trigger.Repetition -and $trigger.Repetition.Duration) { $trigger.Repetition.Duration = '' }
        }
        [void]$triggers.Add($trigger)
    }
    $s = $Definition.Settings
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances $s.MultipleInstances -ExecutionTimeLimit ([Xml.XmlConvert]::ToTimeSpan($s.ExecutionTimeLimit)) -StartWhenAvailable:$s.StartWhenAvailable -AllowStartIfOnBatteries:$s.AllowStartIfOnBatteries -DontStopIfGoingOnBatteries:$s.DontStopIfGoingOnBatteries -Hidden:$s.Hidden
    $p = $Definition.Principal
    $principal = New-ScheduledTaskPrincipal -UserId $p.UserId -LogonType $p.LogonType -RunLevel $p.RunLevel
    return (Register-ScheduledTask -TaskPath $Definition.TaskPath -TaskName $Definition.TaskName -Description $Definition.Description -Action $action -Trigger $triggers.ToArray() -Settings $settings -Principal $principal -Force)
}

function Test-SyncoraScheduledTaskAvailable {
    # The ScheduledTasks module (Windows).
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return ($null -ne (Get-Command -Name 'Get-ScheduledTask' -ErrorAction SilentlyContinue))
}

function Get-SyncoraScheduledTaskInfo {
    <#
    .SYNOPSIS
    The task's state, last run, last result and next run, or Exists = $false.
    Available = $false where Task Scheduler cannot be read (not Windows).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$TaskPath = $script:SyncoraTaskPath, [string]$TaskName = $script:SyncoraTaskName)

    if (-not (Test-SyncoraScheduledTaskAvailable)) { return @{ Available = $false; Exists = $false } }
    $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $task) { return @{ Available = $true; Exists = $false } }
    $info = $task | Get-ScheduledTaskInfo
    $last = $null
    if ($null -ne $info.LastRunTime -and $info.LastRunTime -ge $script:SyncoraTaskTimeFloor) { $last = $info.LastRunTime }
    $next = $null
    if ($null -ne $info.NextRunTime -and $info.NextRunTime -ge $script:SyncoraTaskTimeFloor) { $next = $info.NextRunTime }
    $execute = $null
    $arguments = $null
    $first = @($task.Actions) | Select-Object -First 1
    if ($null -ne $first) { $execute = $first.Execute; $arguments = $first.Arguments }
    return @{
        Available      = $true
        Exists         = $true
        State          = [string]$task.State
        LastRunTime    = $last
        LastTaskResult = [long]$info.LastTaskResult
        NextRunTime    = $next
        Execute        = $execute
        Arguments      = $arguments
    }
}

function Remove-SyncoraTaskFolder {
    # Deletes a Task Scheduler folder under the root when it holds nothing. Never throws.
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param([string]$Name = $script:SyncoraTaskFolderName)

    try {
        $service = New-Object -ComObject Schedule.Service
        $service.Connect()
        $folder = $service.GetFolder('\' + $Name)
        if ($folder.GetTasks(1).Count -gt 0 -or $folder.GetFolders(0).Count -gt 0) { return $false }
        if (-not $PSCmdlet.ShouldProcess('\' + $Name + '\', 'Remove the empty Task Scheduler folder')) { return $false }
        $service.GetFolder('\').DeleteFolder($Name, 0)
        return $true
    }
    catch {
        return $false
    }
}

function Unregister-SyncoraScheduledTask {
    <#
    .SYNOPSIS
    Removes the task, then its folder when empty. Returns $true when a task was removed.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param([string]$TaskPath = $script:SyncoraTaskPath, [string]$TaskName = $script:SyncoraTaskName)

    if (-not (Test-SyncoraScheduledTaskAvailable)) { return $false }
    $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    $removed = $false
    if ($null -ne $task -and $PSCmdlet.ShouldProcess($TaskPath + $TaskName, 'Remove the scheduled task')) {
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Confirm:$false
        $removed = $true
    }
    $null = Remove-SyncoraTaskFolder -Name $TaskPath.Trim('\')
    return $removed
}

function Unblock-SyncoraFile {
    # Removes the "downloaded from the internet" mark (Windows; a no-op elsewhere).
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Path)

    if ($null -eq (Get-Command -Name 'Unblock-File' -ErrorAction SilentlyContinue)) { return }
    if ($PSCmdlet.ShouldProcess($Path, 'Unblock')) { Unblock-File -LiteralPath $Path -Confirm:$false }
}

function Get-SyncoraLinkTarget {
    <#
    .SYNOPSIS
    The full path a junction (or symbolic link) points to; $null when the path
    does not exist. Throws when it exists but is not a link.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    $linkType = $null
    if ($item.PSObject.Properties['LinkType']) { $linkType = $item.LinkType }
    if (@('Junction', 'SymbolicLink') -notcontains $linkType) {
        throw (New-SyncoraError -Code 'INSTALL_CURRENT_NOT_LINK' -Exit 1 -Message ('{0} exists and is not a junction. Move it away and run the installer again.' -f $Path))
    }
    $target = @($item.Target) | Select-Object -First 1
    if (-not $target) { return $null }
    $target = [string]$target
    if (-not [IO.Path]::IsPathRooted($target)) { $target = [IO.Path]::Combine([IO.Path]::GetDirectoryName($Path), $target) }
    return [IO.Path]::GetFullPath($target)
}

function Remove-SyncoraLink {
    # Deletes the junction itself, never what it points to.
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Path)

    if ($null -eq (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) { return }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Remove the junction')) { return }
    if ([IO.Directory]::Exists($Path)) {
        # Non-recursive: removes the reparse point only (a junction, or a symbolic link to a folder).
        [IO.Directory]::Delete($Path, $false)
    }
    else {
        [IO.File]::Delete($Path)
    }
}

function New-SyncoraJunction {
    <#
    .SYNOPSIS
    Creates a directory junction (no administrator rights needed). Outside
    Windows (the tests), a symbolic link stands in for it.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Target)

    if (-not $PSCmdlet.ShouldProcess($Path, ('Point the junction at {0}' -f $Target))) { return }
    $type = 'Junction'
    if (-not (Test-SyncoraDpapiAvailable)) { $type = 'SymbolicLink' }
    $null = New-Item -ItemType $type -Path $Path -Value $Target -Confirm:$false
}

function Set-SyncoraCurrentVersion {
    <#
    .SYNOPSIS
    Points current at a version folder. Returns the folder it pointed to before ($null if none).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$CurrentPath, [Parameter(Mandatory = $true)][string]$Target)

    $previous = Get-SyncoraLinkTarget -Path $CurrentPath
    $full = [IO.Path]::GetFullPath($Target)
    if ($null -ne $previous -and $previous.TrimEnd('\', '/') -eq $full.TrimEnd('\', '/') -and [IO.Directory]::Exists($full)) { return $previous }
    if (-not $PSCmdlet.ShouldProcess($CurrentPath, ('Point at {0}' -f $full))) { return $previous }
    if ($null -ne $previous -or $null -ne (Get-Item -LiteralPath $CurrentPath -Force -ErrorAction SilentlyContinue)) {
        Remove-SyncoraLink -Path $CurrentPath -Confirm:$false
    }
    New-SyncoraJunction -Path $CurrentPath -Target $full -Confirm:$false
    return $previous
}

function Get-SyncoraPackageFile {
    <#
    .SYNOPSIS
    The files of the package to install, relative to its folder: everything
    but tests/, tools/, TestResults/, build/, dist/ and dot files at the top level.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$SourceRoot)

    $root = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\', '/')
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
        $relative = $file.FullName.Substring($root.Length + 1)
        $top = ($relative -split '[\\/]')[0]
        if ($script:SyncoraPackageExclude -contains $top) { continue }
        if ($top.StartsWith('.')) { continue }
        $files.Add($relative)
    }
    return , $files.ToArray()
}

function Copy-SyncoraPackage {
    <#
    .SYNOPSIS
    Copies the package into a new version folder: first into a staging folder
    beside it, then renamed into place, so a failed copy never leaves a
    half-installed version. -Force replaces an existing version folder.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$Force
    )

    if (-not $PSCmdlet.ShouldProcess($Destination, 'Copy the connector files')) { return 0 }
    $parent = [IO.Path]::GetDirectoryName($Destination)
    [void][IO.Directory]::CreateDirectory($parent)
    $staging = [IO.Path]::Combine($parent, ('.staging-' + [guid]::NewGuid().ToString('N')))
    $files = Get-SyncoraPackageFile -SourceRoot $SourceRoot
    try {
        foreach ($relative in $files) {
            $to = [IO.Path]::Combine($staging, $relative)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy([IO.Path]::Combine($SourceRoot, $relative), $to, $true)
        }
        if ([IO.Directory]::Exists($Destination)) {
            if (-not $Force) { throw (New-SyncoraError -Code 'INSTALL_VERSION_EXISTS' -Exit 1 -Message ('{0} already exists; use -Force to replace it.' -f $Destination)) }
            [IO.Directory]::Delete($Destination, $true)
        }
        [IO.Directory]::Move($staging, $Destination)
    }
    finally {
        if ([IO.Directory]::Exists($staging)) { try { [IO.Directory]::Delete($staging, $true) } catch { $null = $_ } }
    }
    return $files.Count
}

function Remove-SyncoraOldVersion {
    <#
    .SYNOPSIS
    Removes version folders other than the ones to keep (the new and the
    previous version), and staging folders a failed install left. Returns the
    names removed.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$InstallRoot, [string[]]$Keep = @())

    $removed = New-Object System.Collections.Generic.List[string]
    if (-not [IO.Directory]::Exists($InstallRoot)) { return , $removed.ToArray() }
    foreach ($dir in (Get-ChildItem -LiteralPath $InstallRoot -Directory -Force)) {
        $name = $dir.Name
        if ($name -eq 'current' -or $Keep -contains $name) { continue }
        if ($name -notmatch $script:SyncoraVersionPattern -and -not $name.StartsWith('.staging-')) { continue }
        if ($PSCmdlet.ShouldProcess($dir.FullName, 'Remove the old connector version')) {
            [IO.Directory]::Delete($dir.FullName, $true)
            $removed.Add($name)
        }
    }
    return , $removed.ToArray()
}

function Test-SyncoraSourceIdInput {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    return ([bool]$Value -and $Value -match $script:SyncoraGuidInputPattern -and $Value -ne $script:SyncoraPlaceholderSourceId)
}

function Test-SyncoraServerUrlInput {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if (-not $Value -or $Value.Length -gt 2048) { return $false }
    return (Test-SyncoraUrl -Value $Value)
}

function Read-SyncoraInstallInput {
    # Read-Host, behind a wrapper the tests mock.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Prompt)
    return [string](Read-Host -Prompt $Prompt)
}

function Resolve-SyncoraInstallValue {
    <#
    .SYNOPSIS
    The value of -ServerUrl or -SourceId: the parameter when valid, otherwise
    asked for (3 attempts) in an interactive session. Throws (exit 2) when it
    stays invalid or nobody can be asked.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory = $true)][ValidateSet('ServerUrl', 'SourceId')][string]$Name,
        [switch]$NonInteractive
    )

    $expected = @{
        ServerUrl = 'an https:// address such as https://syncora.example.com (http:// only for localhost), without user name, query or fragment'
        SourceId  = 'the id of your Outlook source in the Syncora web app (Sources), a GUID such as 3f2504e0-4f89-11d3-9a0c-0305e82c3301'
    }[$Name]
    $prompt = @{
        ServerUrl = 'Syncora server address (https://...)'
        SourceId  = 'Source id (from Sources in the Syncora web app)'
    }[$Name]

    $test = {
        param($v)
        if ($Name -eq 'ServerUrl') { return (Test-SyncoraServerUrlInput -Value $v) }
        return (Test-SyncoraSourceIdInput -Value $v)
    }
    if ($Value) {
        $Value = $Value.Trim()
        if (& $test $Value) { return $Value }
        throw (New-SyncoraError -Code 'INSTALL_INPUT_INVALID' -Exit 2 -Message ('-{0}: expected {1}.' -f $Name, $expected))
    }
    if ($NonInteractive -or -not (Test-SyncoraInteractive)) {
        throw (New-SyncoraError -Code 'INSTALL_INPUT_MISSING' -Exit 2 -Message ('-{0} is required when nobody can be asked: {1}.' -f $Name, $expected))
    }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $answer = Read-SyncoraInstallInput -Prompt $prompt
        if ($answer) { $answer = $answer.Trim() }
        if (& $test $answer) { return $answer }
        Write-Warning ('Expected {0}.' -f $expected)
    }
    throw (New-SyncoraError -Code 'INSTALL_INPUT_INVALID' -Exit 2 -Message ('No valid value for -{0} after 3 attempts: expected {1}.' -f $Name, $expected))
}

function New-SyncoraConfigFile {
    <#
    .SYNOPSIS
    Writes config.json from config.example.json with server.url, sourceId and
    $schema (an absolute file URI to the installed config.schema.json, so an
    editor finds it wherever config.json is). Keeps the example's layout.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$ExamplePath,
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)][string]$ServerUrl,
        [Parameter(Mandatory = $true)][string]$SourceId,
        [Parameter(Mandatory = $true)][string]$SchemaPath
    )

    $text = [IO.File]::ReadAllText($ExamplePath, [Text.Encoding]::UTF8)
    $schemaUri = (New-Object System.Uri ([IO.Path]::GetFullPath($SchemaPath))).AbsoluteUri
    $replacements = [ordered]@{
        '"\$schema"\s*:\s*"[^"]*"' = '"$schema": ' + (ConvertTo-SyncoraJsonString -Value $schemaUri)
        '"url"\s*:\s*"[^"]*"'      = '"url": ' + (ConvertTo-SyncoraJsonString -Value $ServerUrl)
        '"sourceId"\s*:\s*"[^"]*"' = '"sourceId": ' + (ConvertTo-SyncoraJsonString -Value $SourceId.ToLowerInvariant())
    }
    foreach ($pattern in $replacements.Keys) {
        $regex = New-Object System.Text.RegularExpressions.Regex $pattern
        if (-not $regex.IsMatch($text)) {
            throw (New-SyncoraError -Code 'INSTALL_PACKAGE_INVALID' -Exit 1 -Message 'config.example.json does not have the expected keys ($schema, server.url, sourceId); the package is damaged.')
        }
        # '$' doubled: the replacement is literal (no $1 substitutions).
        $text = $regex.Replace($text, $replacements[$pattern].Replace('$', '$$'), 1)
    }
    if (-not $PSCmdlet.ShouldProcess($ConfigPath, 'Create the configuration file')) { return }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($ConfigPath))
    [IO.File]::WriteAllText($ConfigPath, $text, (New-Object System.Text.UTF8Encoding $false))
}

function Invoke-SyncoraConnectorProcess {
    <#
    .SYNOPSIS
    Runs Invoke-SyncoraSync.ps1 in a new Windows PowerShell process (the shell
    the task uses) in this console, so it can ask for the token and print its
    summary. Returns its exit code.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory = $true)][string]$ScriptPath, [string[]]$Arguments = @())

    $shell = Get-SyncoraWindowsPowerShellPath
    if (-not [IO.File]::Exists($shell)) { $shell = (Get-Process -Id $PID).Path }
    $line = ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $ScriptPath)
    if ($Arguments.Count -gt 0) { $line += ' ' + ($Arguments -join ' ') }
    $process = Start-Process -FilePath $shell -ArgumentList $line -NoNewWindow -Wait -PassThru
    return [int]$process.ExitCode
}

function Install-SyncoraConnectorCore {
    <#
    .SYNOPSIS
    Install-SyncoraConnector.ps1's work. Returns a summary (ordered hashtable).
    Throws typed errors (New-SyncoraError) for problems the person can fix.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [string]$ServerUrl,
        [string]$SourceId,
        [ValidateRange(15, 1440)][int]$IntervalMinutes = 60,
        [ValidateSet('Conhost', 'Hidden')][string]$Launcher = 'Conhost',
        [switch]$SetToken,
        [switch]$SkipToken,
        [switch]$SkipTest,
        [switch]$NoSchedule,
        [switch]$Force,
        [switch]$NonInteractive,
        [string]$UserId,
        [AllowNull()] $Now = $null
    )

    $SourceRoot = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\', '/')
    $version = Get-SyncoraConnectorVersion -Root $SourceRoot
    foreach ($required in @('Invoke-SyncoraSync.ps1', 'config.example.json', 'config.schema.json', 'VERSION', 'lib')) {
        if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($SourceRoot, $required)))) {
            throw (New-SyncoraError -Code 'INSTALL_PACKAGE_INVALID' -Exit 1 -Message ('The connector package is incomplete ({0} is missing). Extract the whole ZIP again.' -f $required))
        }
    }
    if ($version -notmatch $script:SyncoraVersionPattern) {
        throw (New-SyncoraError -Code 'INSTALL_PACKAGE_INVALID' -Exit 1 -Message 'The connector package has no valid VERSION file. Extract the whole ZIP again.')
    }

    # Given values are checked before anything is copied.
    if ($ServerUrl) { $ServerUrl = Resolve-SyncoraInstallValue -Value $ServerUrl -Name 'ServerUrl' }
    if ($SourceId) { $SourceId = Resolve-SyncoraInstallValue -Value $SourceId -Name 'SourceId' }

    $installRoot = Get-SyncoraInstallRoot
    $currentPath = Get-SyncoraCurrentPath
    $versionPath = [IO.Path]::Combine($installRoot, $version)
    if (($SourceRoot + [IO.Path]::DirectorySeparatorChar).StartsWith(($installRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar), [StringComparison]::OrdinalIgnoreCase)) {
        throw (New-SyncoraError -Code 'INSTALL_FROM_INSTALLED' -Exit 2 -Message ('Run the installer from the extracted package, not from {0}.' -f $installRoot))
    }

    $summary = [ordered]@{
        Version       = $version
        InstallRoot   = $installRoot
        VersionPath   = $versionPath
        CurrentPath   = $currentPath
        FilesCopied   = 0
        Previous      = $null
        Removed       = @()
        ConfigPath    = $null
        ConfigCreated = $false
        ConfigProblem = $null
        TokenExitCode = $null
        TestExitCode  = $null
        Task          = $null
        TaskNextRun   = $null
        Launcher      = $Launcher
        Warnings      = (New-Object System.Collections.Generic.List[string])
    }

    # 1. Program files: a new version folder beside the previous one.
    if ([IO.Directory]::Exists($versionPath) -and -not $Force) {
        $summary.Warnings.Add(('Version {0} is already installed in {1}; its files were kept (use -Force to copy them again).' -f $version, $versionPath))
    }
    else {
        $summary.FilesCopied = Copy-SyncoraPackage -SourceRoot $SourceRoot -Destination $versionPath -Force:$Force
    }
    if ([IO.Directory]::Exists($versionPath) -and -not $WhatIfPreference) {
        foreach ($file in (Get-ChildItem -LiteralPath $versionPath -Recurse -File -Force)) { Unblock-SyncoraFile -Path $file.FullName }
    }

    # 2. current -> the new version; keep the previous version, remove older ones.
    $previous = Set-SyncoraCurrentVersion -CurrentPath $currentPath -Target $versionPath
    $summary.Previous = $previous
    if ($null -ne $previous) {
        $previousName = [IO.Path]::GetFileName($previous.TrimEnd('\', '/'))
        if ($previousName -ne $version) {
            $summary.Removed = Remove-SyncoraOldVersion -InstallRoot $installRoot -Keep @($version, $previousName)
        }
    }

    # 3. The configuration, when there is none.
    $configPath = Resolve-SyncoraConfigPath -Path ''
    $summary.ConfigPath = $configPath
    if (-not [IO.File]::Exists($configPath)) {
        $url = Resolve-SyncoraInstallValue -Value $ServerUrl -Name 'ServerUrl' -NonInteractive:$NonInteractive
        $id = Resolve-SyncoraInstallValue -Value $SourceId -Name 'SourceId' -NonInteractive:$NonInteractive
        New-SyncoraConfigFile -ExamplePath ([IO.Path]::Combine($SourceRoot, 'config.example.json')) -ConfigPath $configPath -ServerUrl $url -SourceId $id -SchemaPath ([IO.Path]::Combine($currentPath, 'config.schema.json'))
        $summary.ConfigCreated = [IO.File]::Exists($configPath)
    }
    elseif ($ServerUrl -or $SourceId) {
        $summary.Warnings.Add(('{0} already exists and was not changed: -ServerUrl and -SourceId are used only to create it. Edit the file to change them.' -f $configPath))
    }
    if ([IO.File]::Exists($configPath)) {
        try {
            $null = Get-SyncoraConfig -Path $configPath -Mode 'sync'
        }
        catch {
            $info = Get-SyncoraErrorInfo -ErrorRecord $_
            $summary.ConfigProblem = $info.Message
            $summary.Warnings.Add('The configuration has a problem; scheduled runs end with exit 2 until it is fixed: ' + $info.Message)
        }
    }

    # 4. The token, when none is saved (or -SetToken), then one -Test run.
    $script = [IO.Path]::Combine($currentPath, 'Invoke-SyncoraSync.ps1')
    $canRun = [IO.File]::Exists($script) -and $null -eq $summary.ConfigProblem
    $needToken = $SetToken -or -not [IO.File]::Exists((Get-SyncoraCredentialPath))
    if (-not $SkipToken -and $needToken -and $canRun -and $PSCmdlet.ShouldProcess('the Syncora token', 'Ask for and save a personal access token (Invoke-SyncoraSync.ps1 -SetToken)')) {
        $summary.TokenExitCode = Invoke-SyncoraConnectorProcess -ScriptPath $script -Arguments @('-SetToken')
        if ($summary.TokenExitCode -ne 0) {
            $summary.Warnings.Add(('The token was not saved (exit {0}: {1}). Scheduled runs end with exit 3 until you run: {2} -SetToken' -f $summary.TokenExitCode, (Get-SyncoraExitMeaning -Code $summary.TokenExitCode), $script))
        }
    }
    if (-not $SkipTest -and $canRun -and $PSCmdlet.ShouldProcess('Outlook', 'Read Outlook once and show what would be sent (Invoke-SyncoraSync.ps1 -Test)')) {
        $summary.TestExitCode = Invoke-SyncoraConnectorProcess -ScriptPath $script -Arguments @('-Test')
        if ($summary.TestExitCode -ne 0 -and $summary.TestExitCode -ne 8) {
            $summary.Warnings.Add(('The test run ended with exit {0}: {1}.' -f $summary.TestExitCode, (Get-SyncoraExitMeaning -Code $summary.TestExitCode)))
        }
    }

    # 5. The scheduled task (rewritten on every install, so it matches this version).
    if (-not $NoSchedule) {
        if (-not $UserId) { $UserId = Get-SyncoraTaskUserId }
        $start = [DateTime]::Now.AddMinutes(2)
        if ($null -ne $Now) { $start = ([DateTime]$Now).AddMinutes(2) }
        $definition = Get-SyncoraTaskDefinition -CurrentPath $currentPath -UserId $UserId -Launcher $Launcher -IntervalMinutes $IntervalMinutes -Start $start -Version $version
        $summary.Task = $definition
        $null = Register-SyncoraScheduledTask -Definition $definition
        $info = Get-SyncoraScheduledTaskInfo -TaskPath $definition.TaskPath -TaskName $definition.TaskName
        if ($null -ne $info -and $info.Exists) { $summary.TaskNextRun = $info.NextRunTime }
    }
    return $summary
}

function Uninstall-SyncoraConnectorCore {
    <#
    .SYNOPSIS
    Uninstall-SyncoraConnector.ps1's work: the task and the program files;
    with -Purge also config.json, the token, the logs and status.json. Never
    touches synchronized events. Returns a summary.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([switch]$Purge, [switch]$Force)

    $summary = [ordered]@{
        TaskRemoved  = $false
        FilesRemoved = $false
        Purged       = (New-Object System.Collections.Generic.List[string])
        Kept         = (New-Object System.Collections.Generic.List[string])
        SourceId     = $null
        ServerUrl    = $null
    }

    # What the configuration says, read before anything is deleted.
    $configPath = Resolve-SyncoraConfigPath -Path ''
    $logDirectory = $null
    if ([IO.File]::Exists($configPath)) {
        try {
            $config = Get-SyncoraConfig -Path $configPath -Mode 'test'
            $summary.SourceId = $config['sourceId']
            $summary.ServerUrl = $config['server']['url']
            $logDirectory = $config['logging']['directory']
        }
        catch {
            $null = $_
        }
    }

    $summary.TaskRemoved = Unregister-SyncoraScheduledTask

    $installRoot = Get-SyncoraInstallRoot
    if ([IO.Directory]::Exists($installRoot)) {
        # Never delete the folder this process stands in (Windows refuses).
        $here = (Get-Location -PSProvider FileSystem).ProviderPath
        if (($here.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar).StartsWith($installRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            Set-Location -LiteralPath ([IO.Path]::GetTempPath())
        }
        if ($PSCmdlet.ShouldProcess($installRoot, 'Remove the connector program files')) {
            Remove-SyncoraLink -Path (Get-SyncoraCurrentPath) -Confirm:$false
            [IO.Directory]::Delete($installRoot, $true)
            $summary.FilesRemoved = $true
        }
    }

    $local = Get-SyncoraLocalDataDirectory
    $roaming = Get-SyncoraRoamingDataDirectory
    $data = [ordered]@{
        $configPath                                = 'file'
        (Get-SyncoraCredentialPath)                = 'file'
        (Get-SyncoraStatusPath)                    = 'file'
        (Get-SyncoraDefaultLogDirectory)           = 'directory'
    }
    if (-not $Purge) {
        foreach ($path in $data.Keys) { if (Test-Path -LiteralPath $path) { $summary.Kept.Add($path) } }
        return $summary
    }
    if (-not $Force -and -not $WhatIfPreference -and -not $PSCmdlet.ShouldContinue('Delete config.json, the saved token, the logs and status.json? Synchronized events are not affected.', 'Purge the Syncora connector data')) {
        foreach ($path in $data.Keys) { if (Test-Path -LiteralPath $path) { $summary.Kept.Add($path) } }
        return $summary
    }
    foreach ($path in $data.Keys) {
        if ($data[$path] -eq 'file' -and [IO.File]::Exists($path)) {
            if ($PSCmdlet.ShouldProcess($path, 'Delete')) { [IO.File]::Delete($path); $summary.Purged.Add($path) }
        }
        elseif ($data[$path] -eq 'directory' -and [IO.Directory]::Exists($path)) {
            if ($PSCmdlet.ShouldProcess($path, 'Delete the folder')) { [IO.Directory]::Delete($path, $true); $summary.Purged.Add($path) }
        }
    }
    # A logging.directory of the person's choosing: only the connector's own files.
    if ($logDirectory -and [IO.Directory]::Exists($logDirectory)) {
        foreach ($file in (Get-ChildItem -LiteralPath $logDirectory -File -Filter 'connector-*.jsonl')) {
            if ($PSCmdlet.ShouldProcess($file.FullName, 'Delete')) { [IO.File]::Delete($file.FullName); $summary.Purged.Add($file.FullName) }
        }
    }
    foreach ($dir in @($local, $roaming)) {
        if ([IO.Directory]::Exists($dir) -and @(Get-ChildItem -LiteralPath $dir -Force).Count -eq 0 -and $PSCmdlet.ShouldProcess($dir, 'Remove the empty folder')) {
            [IO.Directory]::Delete($dir, $false)
            $summary.Purged.Add($dir)
        }
    }
    return $summary
}
