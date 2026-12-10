# The source files themselves: they parse under the shell running the tests
# (Windows PowerShell 5.1 in CI rejects 7-only syntax), are ASCII, and use no
# PowerShell 7-only construct.

BeforeDiscovery {
    $root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..'))
    $scripts = @(Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.psd1' | ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($root.Length + 1) } })
    $textFiles = @(Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.psd1', '*.json', '*.md', 'VERSION' | Where-Object { $_.FullName -notmatch 'TestResults' } | ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($root.Length + 1) } })
}

Describe 'Source file <Name>' -ForEach $scripts {
    It 'parses without errors' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        @($errors | ForEach-Object { '{0}: {1}' -f $_.Extent.StartLineNumber, $_.Message }) | Should -BeNullOrEmpty
    }

    It 'uses no PowerShell 7-only construct' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $found = New-Object System.Collections.ArrayList
        foreach ($t in $tokens) {
            $kind = $t.Kind.ToString()
            if (@('QuestionQuestion', 'QuestionQuestionEquals', 'QuestionDot', 'QuestionLBracket', 'QuestionMark', 'AndAnd', 'OrOr') -contains $kind) {
                [void]$found.Add(('{0}: {1}' -f $t.Extent.StartLineNumber, $t.Text))
            }
            if ($kind -eq 'Parameter' -and @('-AsHashtable', '-Parallel', '-SkipCertificateCheck') -contains $t.Text) {
                [void]$found.Add(('{0}: {1}' -f $t.Extent.StartLineNumber, $t.Text))
            }
            if ($kind -eq 'Generic' -and @('Test-Json', 'ConvertFrom-Yaml') -contains $t.Text) {
                [void]$found.Add(('{0}: {1}' -f $t.Extent.StartLineNumber, $t.Text))
            }
        }
        $found | Should -BeNullOrEmpty
    }
}

Describe 'Text file <Name>' -ForEach $textFiles {
    It 'is ASCII (no byte order mark)' {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $nonAscii = @($bytes | Where-Object { $_ -gt 0x7E -or ($_ -lt 0x20 -and $_ -ne 0x0A -and $_ -ne 0x0D -and $_ -ne 0x09) })
        $nonAscii.Count | Should -Be 0
    }
}

Describe 'JSON files' {
    It '<_> parses' -ForEach @('config.example.json', 'config.schema.json') {
        $path = [IO.Path]::Combine($PSScriptRoot, '..', $_)
        { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path)) } | Should -Not -Throw
    }
}
