<#
.SYNOPSIS
  Zips an already-assembled dist/Swayve-<version>-all-platforms folder
  correctly, so every unzip tool -- not just Windows' own -- can open it.

.DESCRIPTION
  `Compress-Archive -Path <folder>` (the folder itself, not `<folder>\*`) has
  a real bug in Windows PowerShell 5.1's bundled .NET: it writes the entry
  names inside the zip with backslash separators instead of the forward
  slashes the ZIP format actually requires. Windows' own unzip tolerates it.
  Android does not -- its scoped-storage layer rejects `\` as a Windows-
  reserved character, so every entry fails with "Operation not permitted" the
  moment an extractor tries to create it, which is exactly the shape of the
  bug this script exists to stop shipping again.

  This only zips. It does not touch what's inside dist/Swayve-<version>-all-
  platforms/ -- the README and SHA256SUMS in there are written by hand each
  release and are not this script's to regenerate.

.PARAMETER Version
  The release version the folder is named after, e.g. "1.2.0-beta.3".
  dist/Swayve-<Version>-all-platforms/ must already exist and be populated.

.EXAMPLE
  pwsh tool/package_all_platforms.ps1 -Version 1.2.0-beta.3
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Version
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$folderName = "Swayve-$Version-all-platforms"
$sourceDir = Join-Path $repoRoot "dist\$folderName"
$zipPath = Join-Path $repoRoot "dist\$folderName.zip"

if (-not (Test-Path $sourceDir -PathType Container)) {
    throw "$sourceDir does not exist. Assemble it first -- the platform " +
        "artifacts, README.md and SHA256SUMS -- then run this script."
}

$files = Get-ChildItem -Path $sourceDir -Recurse -File
if ($files.Count -eq 0) {
    throw "$sourceDir is empty."
}

if (Test-Path $zipPath) {
    Remove-Item -Path $zipPath -Force
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Built with ZipArchive directly rather than Compress-Archive: the entry name
# passed to CreateEntry is a literal string, under this script's own control,
# rather than whatever separator .NET's directory walk happens to use.
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($sourceDir.Length + 1).Replace('\', '/')
        $entryName = "$folderName/$relative"
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, $file.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal
        ) | Out-Null
    }
} finally {
    $zip.Dispose()
}

# The whole reason this script exists: prove the file it just wrote doesn't
# have the bug, instead of trusting the API not to have reintroduced it.
$verify = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $bad = $verify.Entries | Where-Object { $_.FullName.Contains('\') }
    if ($bad) {
        throw "Wrote backslash-separated entries anyway: $($bad.FullName -join ', ')"
    }
} finally {
    $verify.Dispose()
}

$size = (Get-Item $zipPath).Length / 1MB
Write-Host ("Wrote {0} ({1:N0} MB), {2} files, all forward-slash entries." -f $zipPath, $size, $files.Count)
