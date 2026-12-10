# Get-SyncoraStatus.ps1's report (E02.8, #26): the last run from status.json,
# the scheduled task, the token's expiry and the last problems in the log.
# Everything shown is already content-free (status.json and the log hold only
# whitelisted fields); the log lines are reduced again to ts, level, event and code.

# Common Task Scheduler and Windows results (LastTaskResult), as 8 hex digits.
$script:SyncoraTaskResultText = @{
    '00041300' = 'Task Scheduler: the task is ready to run'
    '00041301' = 'Task Scheduler: the task is running now'
    '00041302' = 'Task Scheduler: the task is disabled'
    '00041303' = 'Task Scheduler: the task has not run yet'
    '00041306' = 'Task Scheduler: the last run was stopped before it ended'
    '00041325' = 'Task Scheduler: the task is queued'
    '8004131F' = 'Task Scheduler: an instance was already running, so this start was skipped'
    '800710E0' = 'Windows: the operator or administrator refused the request (a policy, or the user was not logged on)'
    '800704DD' = 'Windows: the user was not logged on (the task runs only while you are signed in)'
    '80070002' = 'Windows: a file was not found (the program, or the connector folder; reinstall)'
    '80070003' = 'Windows: a folder was not found (the connector folder; reinstall)'
    '8007010B' = 'Windows: the "Start in" folder is missing (reinstall)'
    'C000013A' = 'Windows: the program was stopped (Ctrl+C or the session ended)'
    'FFFD0000' = 'PowerShell: the script file was not found (reinstall)'
}

$script:SyncoraNextStepText = @{
    run_set_token       = 'Save a new personal access token: run Invoke-SyncoraSync.ps1 -SetToken in a PowerShell window.'
    check_network       = 'Check the network and that the Syncora server is up. Nothing is lost; the next run tries again.'
    check_config        = 'Check config.json (sourceId, window, calendars, limits); Invoke-SyncoraSync.ps1 -Test shows the problem.'
    open_outlook        = 'Make sure Classic Outlook is installed and its profile opens without a prompt.'
    use_classic_outlook = 'Switch back to Classic Outlook: New Outlook has no interface the connector can read.'
    contact_admin       = 'The server refused the token or the snapshot: make a token with calendar:write, or ask your Syncora administrator.'
    wait                = 'Another run was in progress; nothing to do.'
    see_log             = 'An unexpected error: see the log (codes only) and report it.'
}

function Get-SyncoraNextStepText {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$NextStep)

    if (-not $NextStep) { return $null }
    if ($script:SyncoraNextStepText.ContainsKey($NextStep)) { return $script:SyncoraNextStepText[$NextStep] }
    return ('See the log ({0}).' -f $NextStep)
}

function ConvertTo-SyncoraTaskResultHex {
    # A LastTaskResult (signed or unsigned 32-bit) as 0x + 8 hex digits.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][long]$Result)

    $value = $Result
    if ($value -lt 0) { $value += 4294967296L }
    return ('0x{0:X8}' -f $value)
}

function Get-SyncoraTaskResultText {
    <#
    .SYNOPSIS
    The meaning of the task's Last Run Result: a connector exit code (0-8) or
    a Windows / Task Scheduler code (shown in hex).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][long]$Result)

    if ($Result -ge 0 -and $Result -le 8) {
        return ('Connector exit {0}: {1}' -f $Result, (Get-SyncoraExitMeaning -Code ([int]$Result)))
    }
    $hex = ConvertTo-SyncoraTaskResultHex -Result $Result
    $key = $hex.Substring(2)
    if ($script:SyncoraTaskResultText.ContainsKey($key)) { return ('{0} ({1})' -f $script:SyncoraTaskResultText[$key], $hex) }
    return ('A Windows or Task Scheduler code, not the connector''s ({0}); search for it in Microsoft''s documentation.' -f $hex)
}

function Get-SyncoraRecentLogProblem {
    <#
    .SYNOPSIS
    The newest warn and error lines of the connector's log, newest first,
    reduced to ts, level, event and code (each checked against its pattern).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$Directory, [int]$Count = 5, [int]$MaxFiles = 3)

    $found = New-Object System.Collections.ArrayList
    if (-not [IO.Directory]::Exists($Directory)) { return , $found.ToArray() }
    $files = @(Get-ChildItem -LiteralPath $Directory -File -Filter 'connector-*.jsonl' | Sort-Object -Property @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true }, @{ Expression = { $_.Name }; Descending = $true } | Select-Object -First $MaxFiles)
    foreach ($file in $files) {
        $lines = $null
        try { $lines = [IO.File]::ReadAllLines($file.FullName, [Text.Encoding]::UTF8) } catch { continue }
        for ($i = $lines.Length - 1; $i -ge 0 -and $found.Count -lt $Count; $i--) {
            $line = $lines[$i]
            if (-not $line -or ($line.IndexOf('"warn"') -lt 0 -and $line.IndexOf('"error"') -lt 0)) { continue }
            $entry = $null
            try { $entry = ConvertFrom-Json -InputObject $line } catch { continue }
            if ($null -eq $entry -or $entry -isnot [System.Management.Automation.PSCustomObject]) { continue }
            $level = $null
            if ($entry.PSObject.Properties['level']) { $level = [string]$entry.level }
            if ($level -ne 'warn' -and $level -ne 'error') { continue }
            $item = [ordered]@{ ts = $null; level = $level; event = $null; code = $null }
            if ($entry.PSObject.Properties['ts']) {
                # PowerShell 7's ConvertFrom-Json turns an ISO string into a DateTime.
                $ts = $entry.ts
                if ($ts -is [DateTime]) { $ts = Format-SyncoraTimestamp -Value $ts }
                if ([string]$ts -match $script:SyncoraKindPatterns['timestamp']) { $item.ts = [string]$ts }
            }
            if ($entry.PSObject.Properties['event'] -and [string]$entry.event -match '^[a-z][a-z0-9_.]{0,63}$') { $item.event = [string]$entry.event }
            if ($entry.PSObject.Properties['code'] -and [string]$entry.code -cmatch $script:SyncoraKindPatterns['code']) { $item.code = [string]$entry.code }
            [void]$found.Add($item)
        }
        if ($found.Count -ge $Count) { break }
    }
    return , $found.ToArray()
}

function Get-SyncoraStatusReport {
    <#
    .SYNOPSIS
    Everything Get-SyncoraStatus.ps1 shows, as one ordered hashtable (its -Json output).
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([switch]$History, [AllowNull()] $Now = $null)

    $utcNow = [DateTime]::UtcNow
    if ($null -ne $Now) { $utcNow = ([DateTime]$Now).ToUniversalTime() }

    # The installation.
    $currentPath = Get-SyncoraCurrentPath
    $target = $null
    try { $target = Get-SyncoraLinkTarget -Path $currentPath } catch { $target = $null }
    $installedVersion = $null
    if ($null -ne $target -and [IO.File]::Exists([IO.Path]::Combine($currentPath, 'VERSION'))) {
        $installedVersion = Get-SyncoraConnectorVersion -Root $currentPath
    }
    $configPath = Resolve-SyncoraConfigPath -Path ''
    $logDirectory = Get-SyncoraDefaultLogDirectory
    $configValid = $false
    if ([IO.File]::Exists($configPath)) {
        try {
            $config = Get-SyncoraConfig -Path $configPath -Mode 'test'
            $logDirectory = Get-SyncoraLogDirectory -Config $config
            $configValid = $true
        }
        catch {
            $null = $_
        }
    }

    # The last run.
    $status = Read-SyncoraStatus -Path (Get-SyncoraStatusPath)
    $lastRun = $null
    $lastSuccessAt = $null
    $runs = @()
    if ($null -ne $status) {
        $lastSuccessAt = $status.lastSuccessAt
        $runs = @($status.history)
        if ($null -ne $status.lastRun) {
            $lastRun = [ordered]@{}
            foreach ($key in $status.lastRun.Keys) { $lastRun[$key] = $status.lastRun[$key] }
            if ($lastRun.Contains('exitCode') -and (Test-SyncoraNumber -Value $lastRun['exitCode'])) {
                $lastRun['meaning'] = Get-SyncoraExitMeaning -Code ([int]$lastRun['exitCode'])
            }
            if ($lastRun.Contains('nextStep')) { $lastRun['nextStepText'] = Get-SyncoraNextStepText -NextStep ([string]$lastRun['nextStep']) }
        }
    }

    # The token: the newest run that knew its expiry.
    $token = [ordered]@{
        saved          = [IO.File]::Exists((Get-SyncoraCredentialPath))
        required       = ($null -ne $lastRun -and $lastRun.Contains('state') -and $lastRun['state'] -eq 'token_required')
        expiresAt      = $null
        daysToExpiry   = $null
    }
    foreach ($run in $runs) {
        if ($run.Contains('tokenExpiresAt') -and $run['tokenExpiresAt'] -is [string] -and $run['tokenExpiresAt'] -match $script:SyncoraKindPatterns['timestamp']) {
            $token.expiresAt = $run['tokenExpiresAt']
            $expires = [DateTime]::Parse($token.expiresAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
            $token.daysToExpiry = [int][Math]::Floor(($expires - $utcNow).TotalDays)
            break
        }
    }

    # The scheduled task.
    $task = [ordered]@{ name = ($script:SyncoraTaskPath + $script:SyncoraTaskName); available = $false; exists = $false }
    $info = Get-SyncoraScheduledTaskInfo
    if ($null -ne $info) {
        $task.available = [bool]$info.Available
        $task.exists = [bool]$info.Exists
        if ($info.Exists) {
            $task['state'] = $info.State
            $task['lastRunTime'] = $null
            if ($null -ne $info.LastRunTime) { $task['lastRunTime'] = ([DateTime]$info.LastRunTime).ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture) }
            $task['lastTaskResult'] = [long]$info.LastTaskResult
            $task['lastTaskResultHex'] = ConvertTo-SyncoraTaskResultHex -Result ([long]$info.LastTaskResult)
            $task['lastTaskResultText'] = Get-SyncoraTaskResultText -Result ([long]$info.LastTaskResult)
            $task['nextRunTime'] = $null
            if ($null -ne $info.NextRunTime) { $task['nextRunTime'] = ([DateTime]$info.NextRunTime).ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture) }
            $task['execute'] = $info.Execute
            $task['arguments'] = $info.Arguments
        }
    }

    $report = [ordered]@{
        installedVersion = $installedVersion
        installPath      = $target
        currentPath      = $currentPath
        configPath       = $configPath
        configExists     = [IO.File]::Exists($configPath)
        configValid      = $configValid
        statusPath       = Get-SyncoraStatusPath
        logDirectory     = $logDirectory
        lastRun          = $lastRun
        lastSuccessAt    = $lastSuccessAt
        token            = $token
        task             = $task
        recentProblems   = (Get-SyncoraRecentLogProblem -Directory $logDirectory)
    }
    if ($History) {
        $list = New-Object System.Collections.ArrayList
        foreach ($run in $runs) {
            $row = [ordered]@{}
            foreach ($name in @('startedAt', 'mode', 'exitCode', 'code', 'events', 'received', 'added', 'updated', 'deleted', 'durationMs', 'nextStep')) {
                if ($run.Contains($name)) { $row[$name] = $run[$name] }
            }
            [void]$list.Add($row)
        }
        $report['history'] = $list.ToArray()
    }
    return $report
}

function Format-SyncoraLocalTime {
    # A UTC ISO timestamp from status.json as local time for people.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $Value)

    if ($null -eq $Value -or -not ($Value -is [string]) -or -not $Value) { return '-' }
    try {
        $parsed = [DateTimeOffset]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture)
        return $parsed.ToLocalTime().ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        return $Value
    }
}

function Format-SyncoraStatusReport {
    <#
    .SYNOPSIS
    The report as lines for the console.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)] $Report)

    $out = New-Object System.Collections.Generic.List[string]
    $fmt = '{0,-14}{1}'
    $out.Add('Syncora connector status')
    $out.Add('')
    $version = '(not installed)'
    if ($Report.installedVersion) { $version = ('{0} ({1})' -f $Report.installedVersion, $Report.installPath) }
    $out.Add(($fmt -f 'Installed', $version))
    $configText = $Report.configPath
    if (-not $Report.configExists) { $configText += ' (missing)' }
    elseif (-not $Report.configValid) { $configText += ' (invalid: run Invoke-SyncoraSync.ps1 -Test to see why)' }
    $out.Add(($fmt -f 'Config', $configText))
    $out.Add(($fmt -f 'Logs', $Report.logDirectory))
    $out.Add('')

    $run = $Report.lastRun
    if ($null -eq $run) {
        $out.Add(($fmt -f 'Last run', 'none recorded yet'))
    }
    else {
        $when = Format-SyncoraLocalTime -Value $run['startedAt']
        $mode = ''
        if ($run.Contains('mode')) { $mode = (' (' + $run['mode'] + ')') }
        $out.Add(($fmt -f 'Last run', ($when + $mode)))
        if ($run.Contains('exitCode')) {
            $codeText = ''
            if ($run.Contains('code')) { $codeText = (', ' + $run['code']) }
            $out.Add(($fmt -f 'Result', ('exit {0}{1}: {2}' -f $run['exitCode'], $codeText, $run['meaning'])))
        }
        $counts = New-Object System.Collections.Generic.List[string]
        foreach ($name in @('events', 'filtered', 'received', 'added', 'updated', 'deleted', 'unchanged')) {
            if ($run.Contains($name)) { $counts.Add(('{0} {1}' -f $name, $run[$name])) }
        }
        if ($run.Contains('complete')) { $counts.Add(('complete {0}' -f ([string]$run['complete']).ToLowerInvariant())) }
        if ($counts.Count -gt 0) { $out.Add(($fmt -f 'Counts', ($counts -join ', '))) }
        if ($run.Contains('nextStepText') -and $run['nextStepText']) { $out.Add(($fmt -f 'Next step', $run['nextStepText'])) }
    }
    $out.Add(($fmt -f 'Last success', (Format-SyncoraLocalTime -Value $Report.lastSuccessAt)))
    $out.Add('')

    $token = $Report.token
    $tokenText = 'not saved (run Invoke-SyncoraSync.ps1 -SetToken)'
    if ($token.saved) {
        $tokenText = 'saved'
        if ($token.expiresAt) { $tokenText += (', expires {0} ({1} day(s))' -f (Format-SyncoraLocalTime -Value $token.expiresAt), $token.daysToExpiry) }
    }
    if ($token.required) { $tokenText += '; the last run needed a new token' }
    $out.Add(($fmt -f 'Token', $tokenText))
    $out.Add('')

    $task = $Report.task
    if (-not $task.available) {
        $out.Add(($fmt -f 'Task', 'Task Scheduler is not available here'))
    }
    elseif (-not $task.exists) {
        $out.Add(($fmt -f 'Task', ('{0} is not registered (run Install-SyncoraConnector.ps1)' -f $task.name)))
    }
    else {
        $out.Add(($fmt -f 'Task', ('{0}: {1}' -f $task.name, $task.state)))
        $last = '-'
        if ($task.lastRunTime) { $last = ([DateTimeOffset]::Parse($task.lastRunTime, [Globalization.CultureInfo]::InvariantCulture)).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        $out.Add(($fmt -f 'Task last run', $last))
        $out.Add(($fmt -f 'Task result', ('{0} = {1}' -f $task.lastTaskResultHex, $task.lastTaskResultText)))
        $next = '-'
        if ($task.nextRunTime) { $next = ([DateTimeOffset]::Parse($task.nextRunTime, [Globalization.CultureInfo]::InvariantCulture)).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        $out.Add(($fmt -f 'Next run', $next))
    }
    $out.Add('')

    $problems = @($Report.recentProblems)
    if ($problems.Count -eq 0) {
        $out.Add(($fmt -f 'Log problems', 'none in the newest log files'))
    }
    else {
        $out.Add('Last problems in the log (newest first):')
        foreach ($p in $problems) {
            $code = ''
            if ($p.code) { $code = (' ' + $p.code) }
            $out.Add(('  {0}  {1,-5} {2}{3}' -f (Format-SyncoraLocalTime -Value $p.ts), $p.level, $p.event, $code))
        }
    }

    if ($Report.Contains('history')) {
        $out.Add('')
        $out.Add(('Last {0} run(s), newest first:' -f @($Report.history).Count))
        $out.Add(('  {0,-16}  {1,-11}  {2,4}  {3,-22}  {4,6}  {5,8}' -f 'Started', 'Mode', 'Exit', 'Code', 'Events', 'Ms'))
        foreach ($h in @($Report.history)) {
            $get = { param($n) if ($h.Contains($n)) { return [string]$h[$n] } return '' }
            $out.Add(('  {0,-16}  {1,-11}  {2,4}  {3,-22}  {4,6}  {5,8}' -f (Format-SyncoraLocalTime -Value $h['startedAt']), (& $get 'mode'), (& $get 'exitCode'), (& $get 'code'), (& $get 'events'), (& $get 'durationMs')))
        }
    }
    return , $out.ToArray()
}
