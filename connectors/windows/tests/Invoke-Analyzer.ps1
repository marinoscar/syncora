<#
.SYNOPSIS
Runs PSScriptAnalyzer over the connector (default rules, ../PSScriptAnalyzerSettings.psd1)
and its tests (tests/PSScriptAnalyzerSettings.psd1). Prints every finding and
exits 1 when any has severity Error.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module PSScriptAnalyzer

$root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..'))
$testsDir = $PSScriptRoot
$findings = New-Object System.Collections.ArrayList

$product = Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.psd1' | Where-Object { -not $_.FullName.StartsWith($testsDir) }
foreach ($file in $product) {
    foreach ($f in (Invoke-ScriptAnalyzer -Path $file.FullName -Settings ([IO.Path]::Combine($root, 'PSScriptAnalyzerSettings.psd1')))) { [void]$findings.Add($f) }
}
foreach ($file in (Get-ChildItem -Path $testsDir -Recurse -File -Include '*.ps1', '*.psd1')) {
    foreach ($f in (Invoke-ScriptAnalyzer -Path $file.FullName -Settings ([IO.Path]::Combine($testsDir, 'PSScriptAnalyzerSettings.psd1')))) { [void]$findings.Add($f) }
}

foreach ($f in $findings) {
    Write-Output ('{0} {1}:{2} {3}: {4}' -f $f.Severity, $f.ScriptPath.Substring($root.Length + 1), $f.Line, $f.RuleName, $f.Message)
}
$errors = @($findings | Where-Object { $_.Severity -eq 'Error' -or $_.Severity -eq 'ParseError' })
Write-Output ('PSScriptAnalyzer: {0} finding(s), {1} error(s), {2} file(s).' -f $findings.Count, $errors.Count, (@($product).Count + @(Get-ChildItem -Path $testsDir -Recurse -File -Include '*.ps1', '*.psd1').Count))
if ($errors.Count -gt 0) { exit 1 }
exit 0
