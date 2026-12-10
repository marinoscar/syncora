# build/New-ConnectorPackage.ps1 (E02.9, #27): the release ZIP holds exactly
# what a user runs (no tests, tools, build files or development settings), with
# forward-slash entry names, and a SHA-256 file in "<hash>  <name>" form.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . ([IO.Path]::Combine($ConnectorRoot, 'lib', 'Install.ps1'))
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $script:Builder = [IO.Path]::Combine($ConnectorRoot, 'build', 'New-ConnectorPackage.ps1')
    $script:Version = [IO.File]::ReadAllText([IO.Path]::Combine($ConnectorRoot, 'VERSION')).Trim()

    function Get-ZipEntryName {
        param([string]$Path)
        $zip = [IO.Compression.ZipFile]::OpenRead($Path)
        try { return @($zip.Entries | ForEach-Object { $_.FullName }) }
        finally { $zip.Dispose() }
    }

    # What the package must hold: the top-level scripts, lib/, the docs and the configuration files.
    function Get-ExpectedEntry {
        $names = New-Object System.Collections.Generic.List[string]
        foreach ($file in (Get-ChildItem -LiteralPath $ConnectorRoot -File -Filter '*.ps1')) { $names.Add($file.Name) }
        foreach ($name in @('README.md', 'VERSION', 'config.example.json', 'config.schema.json')) { $names.Add($name) }
        foreach ($file in (Get-ChildItem -LiteralPath ([IO.Path]::Combine($ConnectorRoot, 'lib')) -Recurse -File)) {
            $names.Add('lib/' + $file.FullName.Substring($ConnectorRoot.Length + 5).Replace('\', '/'))
        }
        $sorted = $names.ToArray()
        [Array]::Sort($sorted, [StringComparer]::Ordinal)
        return , $sorted
    }

    $script:Out = [IO.Path]::Combine($TestDrive, 'dist')
    $script:Result = & $script:Builder -OutputDirectory $script:Out -ExpectedVersion $script:Version
    $script:BuildExit = $LASTEXITCODE
    $script:ZipName = 'syncora-connector-windows-{0}.zip' -f $script:Version
    $script:ZipPath = [IO.Path]::Combine($script:Out, $script:ZipName)
}

Describe 'New-ConnectorPackage.ps1' {
    It 'exits 0 and writes the ZIP and its checksum file' {
        $script:BuildExit | Should -Be 0
        [IO.File]::Exists($script:ZipPath) | Should -BeTrue
        [IO.File]::Exists($script:ZipPath + '.sha256') | Should -BeTrue
        $script:Result.ZipPath | Should -Be $script:ZipPath
        $script:Result.Version | Should -Be $script:Version
        $script:Result.Signed | Should -BeFalse
    }

    It 'holds exactly the expected entries, sorted, with forward slashes' {
        $entries = Get-ZipEntryName -Path $script:ZipPath
        $expected = Get-ExpectedEntry
        ($entries -join "`n") | Should -BeExactly ($expected -join "`n")
        @($entries | Where-Object { $_.Contains('\') }) | Should -BeNullOrEmpty
    }

    It 'holds the files the installer needs at the root' {
        $entries = Get-ZipEntryName -Path $script:ZipPath
        foreach ($name in @('Invoke-SyncoraSync.ps1', 'Install-SyncoraConnector.ps1', 'Get-SyncoraStatus.ps1', 'Uninstall-SyncoraConnector.ps1', 'README.md', 'VERSION', 'config.example.json', 'config.schema.json', 'lib/Install.ps1', 'lib/ExitCodes.ps1')) {
            $entries | Should -Contain $name
        }
    }

    It 'leaves out tests, tools, build files and development settings' {
        $entries = Get-ZipEntryName -Path $script:ZipPath
        @($entries | Where-Object { $_ -match '^(tests|tools|build|dist|TestResults)/' }) | Should -BeNullOrEmpty
        @($entries | Where-Object { $_ -match '(^|/)\.' }) | Should -BeNullOrEmpty
        $entries | Should -Not -Contain 'PSScriptAnalyzerSettings.psd1'
        $entries | Should -Not -Contain '.gitignore'
        @($entries | Where-Object { $_ -like '*.Tests.ps1' }) | Should -BeNullOrEmpty
    }

    It 'installs exactly what it holds (the installer copies every file of the extracted ZIP)' {
        $extracted = [IO.Path]::Combine($TestDrive, 'extracted')
        [IO.Compression.ZipFile]::ExtractToDirectory($script:ZipPath, $extracted)
        $copied = @(Get-SyncoraPackageFile -SourceRoot $extracted | ForEach-Object { $_.Replace('\', '/') } | Sort-Object)
        $entries = @(Get-ZipEntryName -Path $script:ZipPath | Sort-Object)
        ($copied -join "`n") | Should -BeExactly ($entries -join "`n")
        [IO.File]::ReadAllText([IO.Path]::Combine($extracted, 'VERSION')).Trim() | Should -Be $script:Version
    }

    It 'writes the lowercase SHA-256, two spaces and the ZIP name' {
        $text = [IO.File]::ReadAllText($script:ZipPath + '.sha256')
        $hash = (Get-FileHash -LiteralPath $script:ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $text | Should -BeExactly ('{0}  {1}' -f $hash, $script:ZipName + "`n")
        $script:Result.Sha256 | Should -Be $hash
    }

    It 'fails (exit 1) when VERSION is not the expected version, and writes nothing' {
        $other = [IO.Path]::Combine($TestDrive, 'other')
        $null = & $script:Builder -OutputDirectory $other -ExpectedVersion '99.0.0' 2>$null
        $LASTEXITCODE | Should -Be 1
        [IO.Directory]::Exists($other) | Should -BeFalse
    }

    It 'fails (exit 1) when a required file is missing' {
        $broken = [IO.Path]::Combine($TestDrive, 'broken')
        foreach ($relative in (Get-SyncoraPackageFile -SourceRoot $ConnectorRoot)) {
            if ($relative -eq 'config.schema.json') { continue }
            $to = [IO.Path]::Combine($broken, $relative)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy([IO.Path]::Combine($ConnectorRoot, $relative), $to)
        }
        $null = & $script:Builder -SourceRoot $broken -OutputDirectory ([IO.Path]::Combine($TestDrive, 'broken-out')) 2>$null
        $LASTEXITCODE | Should -Be 1
    }
}
