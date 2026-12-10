<#
.SYNOPSIS
Runs the connector's Pester 5 tests under the current shell (Windows
PowerShell 5.1 or PowerShell 7). Exits non-zero when a test fails.

.PARAMETER OutputPath
The NUnit XML result file. Default: TestResults/<edition>-<version>.xml next to tests/.

.EXAMPLE
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1
pwsh -NoProfile -File ./tests/Invoke-Tests.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

$pester = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -eq [version]'5.7.1' } | Select-Object -First 1
if ($null -eq $pester) {
    $pester = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -eq 5 } | Sort-Object -Property Version -Descending | Select-Object -First 1
}
if ($null -eq $pester) {
    [Console]::Error.WriteLine('Pester 5 is not installed: Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -SkipPublisherCheck')
    exit 2
}
Import-Module $pester.Path -Force

$root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..'))
if (-not $OutputPath) {
    $OutputPath = [IO.Path]::Combine($root, 'TestResults', ('{0}-{1}.xml' -f $PSVersionTable.PSEdition, $PSVersionTable.PSVersion.ToString()))
}
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($OutputPath))

Write-Output ('Pester {0} on PowerShell {1} ({2})' -f $pester.Version, $PSVersionTable.PSVersion, $PSVersionTable.PSEdition)

$configuration = New-PesterConfiguration
$configuration.Run.Path = $PSScriptRoot
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
$configuration.TestResult.Enabled = $true
$configuration.TestResult.OutputFormat = 'NUnitXml'
$configuration.TestResult.OutputPath = $OutputPath

$result = Invoke-Pester -Configuration $configuration

Write-Output ('Passed {0}, failed {1}, skipped {2}, not run {3}. Results: {4}' -f $result.PassedCount, $result.FailedCount, $result.SkippedCount, $result.NotRunCount, $OutputPath)
if ($result.Result -ne 'Passed' -or $result.FailedCount -gt 0 -or $result.FailedBlocksCount -gt 0 -or $result.FailedContainersCount -gt 0) {
    exit 1
}
exit 0
