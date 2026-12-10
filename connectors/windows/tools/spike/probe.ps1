<#
.SYNOPSIS
    Syncora connector spike probe (E02.1, #19). NOT shipped with the connector.

.DESCRIPTION
    Answers, for one way of starting a scheduled task, the questions the
    windowless-run decision depends on:
      - Does the run see the user's interactive session?
      - Can it reach Classic Outlook over COM and read 5 calendar items?
      - Can it decrypt a DPAPI (CurrentUser) secret written by the same user?
    It writes ONE JSON line per run to %LOCALAPPDATA%\Syncora\spike\<Candidate>.jsonl.
    It never writes a subject, a location, a user name or any other content:
    only counts, property NAMES it could read, session facts and error types.

    Run it once interactively with -Candidate setup first: that writes the
    DPAPI test secret the other runs decrypt (Register-ProbeTasks.ps1 does it).

.PARAMETER Candidate
    A label for the start method being measured (setup, baseline, conhost, s4u, password, manual).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\probe.ps1 -Candidate manual
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-z0-9-]{1,32}$')]
    [string]$Candidate
)

$ErrorActionPreference = 'Stop'
$base = $env:LOCALAPPDATA
if (-not $base) { $base = $env:TEMP }
$root = Join-Path $base 'Syncora\spike'
New-Item -ItemType Directory -Force -Path $root | Out-Null

$result = [ordered]@{
    ts                = (Get-Date).ToUniversalTime().ToString('o')
    candidate         = $Candidate
    psVersion         = $PSVersionTable.PSVersion.ToString()
    userInteractive   = [Environment]::UserInteractive
    sessionId         = (Get-Process -Id $PID).SessionId
    parentProcess     = $null
    outlookRunning    = [bool](Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue)
    outlookComClass   = Test-Path 'Registry::HKEY_CLASSES_ROOT\Outlook.Application'
    newOutlookDefault = $null
    comOk             = $false
    itemsRead         = 0
    propertiesRead    = @()
    comError          = $null
    dpapiOk           = $false
    dpapiError        = $null
    durationMs        = 0
}
$sw = [Diagnostics.Stopwatch]::StartNew()

try {
    $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
    $result.parentProcess = (Get-Process -Id $parentId -ErrorAction Stop).ProcessName
}
catch { $result.parentProcess = 'unknown' }

try {
    $pref = Get-ItemProperty 'HKCU:\Software\Microsoft\Office\16.0\Outlook\Preferences' -Name UseNewOutlook -ErrorAction Stop
    $result.newOutlookDefault = [bool]$pref.UseNewOutlook
}
catch { $result.newOutlookDefault = $false }

# --- Outlook COM -----------------------------------------------------------
$outlook = $null; $ns = $null; $folder = $null; $items = $null; $window = $null
try {
    $outlook = New-Object -ComObject Outlook.Application
    $ns = $outlook.GetNamespace('MAPI')
    $folder = $ns.GetDefaultFolder(9)   # olFolderCalendar
    $items = $folder.Items
    $items.Sort('[Start]')
    $items.IncludeRecurrences = $true
    $from = (Get-Date).Date.AddDays(-7).ToString('g')
    $to = (Get-Date).Date.AddDays(60).ToString('g')
    $window = $items.Restrict("[Start] < '$to' AND [End] > '$from'")
    $names = 'Subject', 'Location', 'StartUTC', 'EndUTC', 'AllDayEvent', 'BusyStatus', 'Sensitivity', 'IsRecurring', 'GlobalAppointmentID'
    $readable = @{}
    # GetFirst/GetNext: with IncludeRecurrences, Count is not meaningful.
    $item = $window.GetFirst()
    while ($null -ne $item -and $result.itemsRead -lt 5) {
        foreach ($n in $names) {
            try { $null = $item.$n; $readable[$n] = $true } catch { $readable[$n] = $false }
        }
        $result.itemsRead++
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($item)
        $item = $window.GetNext()
    }
    if ($null -ne $item) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($item) }
    $result.propertiesRead = @($readable.Keys | Where-Object { $readable[$_] } | Sort-Object)
    $result.comOk = $true
}
catch {
    $result.comError = $_.Exception.GetType().FullName + ': HRESULT 0x' + ('{0:X8}' -f $_.Exception.HResult)
}
finally {
    foreach ($o in @($window, $items, $folder, $ns, $outlook)) {
        if ($null -ne $o) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
}

# --- DPAPI -----------------------------------------------------------------
function Get-SyncoraProbeHash([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)) | ForEach-Object { $_.ToString('x2') }) -join '') }
    finally { $sha.Dispose() }
}
$secretPath = Join-Path $root 'dpapi-test.txt'
$markerPath = Join-Path $root 'dpapi-test.sha256'
if ($Candidate -eq 'setup') {
    # A random value, never a fixed string: only its SHA-256 is kept in clear,
    # to check that a later run decrypts the same value.
    $value = [guid]::NewGuid().ToString('N')
    $secure = New-Object Security.SecureString
    foreach ($c in $value.ToCharArray()) { $secure.AppendChar($c) }
    $secure | ConvertFrom-SecureString | Set-Content -Path $secretPath
    Set-Content -Path $markerPath -Value (Get-SyncoraProbeHash -Text $value)
}
try {
    if (-not (Test-Path $secretPath)) {
        throw 'No DPAPI test secret yet: run probe.ps1 -Candidate setup interactively once first.'
    }
    $secure = Get-Content $secretPath -Raw | ConvertTo-SecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    $result.dpapiOk = ((Get-SyncoraProbeHash -Text $plain) -eq (Get-Content $markerPath -Raw).Trim())
}
catch {
    $result.dpapiError = $_.Exception.GetType().FullName
}

$result.durationMs = [int]$sw.Elapsed.TotalMilliseconds
($result | ConvertTo-Json -Compress -Depth 3) | Add-Content -Path (Join-Path $root "$Candidate.jsonl")
if (-not $result.comOk) { exit 4 }
if (-not $result.dpapiOk) { exit 3 }
exit 0
