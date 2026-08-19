<#
.SYNOPSIS
  Puts an ffmpeg binary where the Windows build expects to find it.

.DESCRIPTION
  The desktop half converts lossless albums to AAC before sending them to a
  phone. Windows has its own AAC encoder, but it tops out at 192 kbps and gives
  no control over anything else, so the app uses ffmpeg instead.

  The binary is fetched rather than committed: a 100 MB executable does not
  belong in a git history, and a download from a published release is something
  anyone can verify. The first fetch records the checksum in tool/ffmpeg.lock.json
  and every fetch after that is verified against it.

  Run this once after cloning, and again whenever you deliberately change the
  pinned build. `flutter build windows` copies the result next to the app.

.PARAMETER Force
  Re-download even when the binary is already in place.

.EXAMPLE
  pwsh tool/fetch_ffmpeg.ps1
#>
[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$lockPath = Join-Path $PSScriptRoot 'ffmpeg.lock.json'
$vendorDir = Join-Path $repoRoot 'windows\vendor\ffmpeg'

if (-not (Test-Path $lockPath)) {
    throw "Missing $lockPath -- it names the build to fetch."
}

$lock = Get-Content -Raw -Path $lockPath | ConvertFrom-Json
$entry = $lock.windows
$target = Join-Path $vendorDir $entry.executable

if ((Test-Path $target) -and -not $Force) {
    $existing = (Get-Item $target).Length / 1MB
    Write-Host ("ffmpeg is already in place ({0:N0} MB)." -f $existing)
    Write-Host "  $target"
    Write-Host "Pass -Force to fetch it again."
    exit 0
}

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("ffmpeg-fetch-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null

try {
    $zip = Join-Path $work 'ffmpeg.zip'

    Write-Host "Downloading $($entry.url)"
    Write-Host "This is a ~100 MB archive; it runs once."

    # Invoke-WebRequest's progress bar makes the download several times slower
    # in Windows PowerShell, and this is the largest thing the repo ever pulls.
    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest -Uri $entry.url -OutFile $zip -UseBasicParsing
    } finally {
        $ProgressPreference = $previousProgress
    }

    $actual = (Get-FileHash -Path $zip -Algorithm SHA256).Hash.ToLowerInvariant()

    if ($entry.sha256) {
        $expected = ([string]$entry.sha256).ToLowerInvariant()
        if ($actual -ne $expected) {
            throw @"
Checksum mismatch. The archive at that URL is not the one this repository pinned.

  expected  $expected
  received  $actual

Either the upstream 'latest' tag moved (BtbN republishes it), or something is
wrong. If the move was expected, clear "windows.sha256" in tool/ffmpeg.lock.json and run
this again to re-pin.
"@
        }
        Write-Host "Checksum verified."
    } else {
        # Nothing to check against yet. Record what arrived so that every other
        # machine, and every later run here, has something to be checked against.
        $entry.sha256 = $actual
        $lock | ConvertTo-Json -Depth 5 | Set-Content -Path $lockPath -Encoding utf8
        Write-Host "Pinned this download in tool/ffmpeg.lock.json:"
        Write-Host "  sha256 $actual"
        Write-Warning "First fetch -- nothing verified it. Compare that value against the upstream release if it matters to you."
    }

    Write-Host "Extracting..."
    $unpacked = Join-Path $work 'unpacked'
    Expand-Archive -Path $zip -DestinationPath $unpacked -Force

    $binary = Get-ChildItem -Path $unpacked -Recurse -Filter $entry.executable |
        Select-Object -First 1
    if (-not $binary) {
        throw "The archive did not contain $($entry.executable)."
    }

    New-Item -ItemType Directory -Path $vendorDir -Force | Out-Null
    Copy-Item -Path $binary.FullName -Destination $target -Force

    # Ship the licence next to the binary. LGPL builds may be redistributed,
    # and the terms travelling with the file is part of how.
    $license = Get-ChildItem -Path $unpacked -Recurse -Include 'LICENSE*', 'COPYING*' |
        Select-Object -First 1
    if ($license) {
        Copy-Item -Path $license.FullName -Destination (Join-Path $vendorDir 'LICENSE-ffmpeg.txt') -Force
    }

    $size = (Get-Item $target).Length / 1MB
    Write-Host ""
    Write-Host ("Done -- ffmpeg.exe ({0:N0} MB) is at" -f $size)
    Write-Host "  $target"
    Write-Host ""
    Write-Host 'flutter build windows will now copy it next to music_sync.exe.'
} finally {
    if (Test-Path $work) {
        Remove-Item -Path $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
