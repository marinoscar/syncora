<#
.SYNOPSIS
Builds the Syncora Windows connector's release ZIP and its SHA-256 file
(E02.9, #27).

.DESCRIPTION
Writes, in -OutputDirectory:
  syncora-connector-windows-<version>.zip         the package
  syncora-connector-windows-<version>.zip.sha256  "<sha256>  <zip name>" (lowercase hex, two spaces)

The ZIP holds exactly what a user runs, at its root (no top folder): the
top-level scripts (*.ps1), lib/, README.md, VERSION, config.example.json,
config.schema.json and a LICENSE when there is one. Everything else (tests/,
tools/, build/, dist/, TestResults/, dot files, PSScriptAnalyzerSettings.psd1)
is left out: the list is an allowlist, so a new development file never ships
by accident. Entry names use forward slashes and are sorted.

With -CertificatePath, every .ps1 of the package is Authenticode-signed (on a
copy; the source files are not changed) with a timestamp, before zipping.
Signing needs Windows.

Windows PowerShell 5.1 and PowerShell 7, on Windows, Linux or macOS (without
signing). Exit 0 on success, 1 on any error.

.PARAMETER SourceRoot
The connector folder. Default: the folder above build/.

.PARAMETER OutputDirectory
Where the ZIP and the .sha256 file go (created when missing). Default: dist/
in the connector folder (git-ignored).

.PARAMETER ExpectedVersion
Fails unless VERSION holds exactly this version (a release tag connector-v<version>).

.PARAMETER CertificatePath
A PFX file with a code-signing certificate and its private key. Optional.

.PARAMETER CertificatePassword
The PFX file's password.

.PARAMETER TimestampServer
The RFC 3161 timestamp server for signatures. Default: http://timestamp.digicert.com

.EXAMPLE
pwsh -NoProfile -File ./build/New-ConnectorPackage.ps1

.EXAMPLE
pwsh -NoProfile -File ./build/New-ConnectorPackage.ps1 -ExpectedVersion 0.1.0 -OutputDirectory ./dist
#>
[CmdletBinding()]
param(
    [string]$SourceRoot,
    [string]$OutputDirectory,
    [string]$ExpectedVersion,
    [string]$CertificatePath,
    [System.Security.SecureString]$CertificatePassword,
    [string]$TimestampServer = 'http://timestamp.digicert.com'
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# The package's top-level files (wildcards allowed) and folders (all their files).
$script:PackageTopFiles = @('*.ps1', 'README.md', 'VERSION', 'config.example.json', 'config.schema.json', 'LICENSE', 'LICENSE.*')
$script:PackageTopFolders = @('lib')
$script:VersionPattern = '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$'

function Get-PackageEntry {
    <#
    .SYNOPSIS
    The package's files as relative names with forward slashes, sorted (ordinal).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$Root)

    $names = New-Object System.Collections.Generic.List[string]
    foreach ($file in (Get-ChildItem -LiteralPath $Root -File -Force)) {
        foreach ($pattern in $script:PackageTopFiles) {
            if ($file.Name -like $pattern) { $names.Add($file.Name); break }
        }
    }
    foreach ($folder in $script:PackageTopFolders) {
        $path = [IO.Path]::Combine($Root, $folder)
        if (-not [IO.Directory]::Exists($path)) { continue }
        foreach ($file in (Get-ChildItem -LiteralPath $path -Recurse -File -Force)) {
            $relative = $file.FullName.Substring($Root.Length + 1).Replace('\', '/')
            # No dot files or folders anywhere in the package.
            if (@($relative.Split('/') | Where-Object { $_.StartsWith('.') }).Count -gt 0) { continue }
            $names.Add($relative)
        }
    }
    $sorted = $names.ToArray()
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    return , $sorted
}

function Add-PackageSignature {
    <#
    .SYNOPSIS
    Authenticode-signs every .ps1 under a folder; throws unless each signature is Valid.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Folder,
        [Parameter(Mandatory = $true)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
        [Parameter(Mandatory = $true)][string]$Timestamp
    )

    if ($null -eq (Get-Command -Name 'Set-AuthenticodeSignature' -ErrorAction SilentlyContinue)) {
        throw 'Signing needs Windows (Set-AuthenticodeSignature is not available here).'
    }
    if (-not $Certificate.HasPrivateKey) { throw 'The signing certificate has no private key.' }
    foreach ($file in (Get-ChildItem -LiteralPath $Folder -Recurse -File -Filter '*.ps1')) {
        $result = Set-AuthenticodeSignature -LiteralPath $file.FullName -Certificate $Certificate -TimestampServer $Timestamp -HashAlgorithm SHA256
        if ([string]$result.Status -ne 'Valid') {
            throw ('Signing {0} failed: {1} ({2}).' -f $file.Name, $result.Status, $result.StatusMessage)
        }
    }
}

try {
    if (-not $SourceRoot) { $SourceRoot = [IO.Path]::Combine($PSScriptRoot, '..') }
    $root = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\', '/')
    if (-not $OutputDirectory) { $OutputDirectory = [IO.Path]::Combine($root, 'dist') }
    $out = [IO.Path]::GetFullPath($OutputDirectory)

    $versionFile = [IO.Path]::Combine($root, 'VERSION')
    if (-not [IO.File]::Exists($versionFile)) { throw ('No VERSION file in {0}.' -f $root) }
    $version = [IO.File]::ReadAllText($versionFile).Trim()
    if ($version -notmatch $script:VersionPattern) { throw ('VERSION holds "{0}", not a version such as 0.1.0.' -f $version) }
    if ($ExpectedVersion -and $ExpectedVersion -ne $version) {
        throw ('VERSION is {0}, but {1} was expected (the release tag must be connector-v{0}, or VERSION must change).' -f $version, $ExpectedVersion)
    }

    $entries = Get-PackageEntry -Root $root
    foreach ($required in @('Invoke-SyncoraSync.ps1', 'Install-SyncoraConnector.ps1', 'Get-SyncoraStatus.ps1', 'Uninstall-SyncoraConnector.ps1', 'README.md', 'VERSION', 'config.example.json', 'config.schema.json')) {
        if ($entries -notcontains $required) { throw ('The package would miss {0}.' -f $required) }
    }
    if (@($entries | Where-Object { $_.StartsWith('lib/') }).Count -eq 0) { throw 'The package would miss lib/.' }

    # Stage a copy (signing changes the files; the source stays as it is).
    $staging = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('syncora-package-' + [guid]::NewGuid().ToString('N')))
    $signed = $false
    try {
        foreach ($name in $entries) {
            $to = [IO.Path]::Combine($staging, $name)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy([IO.Path]::Combine($root, $name), $to, $true)
        }
        if ($CertificatePath) {
            $pfx = [IO.Path]::GetFullPath($CertificatePath)
            if ($null -eq $CertificatePassword) { $CertificatePassword = New-Object System.Security.SecureString }
            $certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $pfx, $CertificatePassword
            Add-PackageSignature -Folder $staging -Certificate $certificate -Timestamp $TimestampServer
            $signed = $true
        }

        [void][IO.Directory]::CreateDirectory($out)
        $zipName = 'syncora-connector-windows-{0}.zip' -f $version
        $zipPath = [IO.Path]::Combine($out, $zipName)
        $shaPath = $zipPath + '.sha256'
        foreach ($path in @($zipPath, $shaPath)) { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } }

        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $entries) {
                $source = [IO.Path]::Combine($staging, $name)
                $entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
                $entry.LastWriteTime = New-Object DateTimeOffset ([IO.File]::GetLastWriteTime([IO.Path]::Combine($root, $name)))
                $reader = [IO.File]::OpenRead($source)
                $writer = $entry.Open()
                try { $reader.CopyTo($writer) }
                finally {
                    $writer.Dispose()
                    $reader.Dispose()
                }
            }
        }
        finally {
            $zip.Dispose()
        }
    }
    finally {
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
    }

    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($shaPath, ('{0}  {1}' -f $hash, $zipName) + "`n", (New-Object System.Text.UTF8Encoding $false))

    Write-Output ([pscustomobject][ordered]@{
            Version    = $version
            ZipPath    = $zipPath
            Sha256Path = $shaPath
            Sha256     = $hash
            Signed     = $signed
            Entries    = $entries
        })
    exit 0
}
catch {
    [Console]::Error.WriteLine('New-ConnectorPackage: ' + $_.Exception.Message)
    exit 1
}
