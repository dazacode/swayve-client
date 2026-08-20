<#
.SYNOPSIS
  Puts a cloudflared binary where the Windows build expects to find it.

.DESCRIPTION
  Off-Wi-Fi library sharing relays an invite through a Cloudflare Tunnel, and
  cloudflared is the client that opens one. The binary is fetched rather than
  committed, for the same reason tool/fetch_ffmpeg.ps1 does the same for
  ffmpeg: a ~40 MB executable does not belong in a git history, and a download
  from a published release is something anyone can verify.

  Unlike ffmpeg's archive, a cloudflared release publishes the Windows binary
  as a bare .exe, so there is nothing to unpack.

  tool/cloudflared.lock.json holds one entry per platform; this script only
  ever reads and writes the "windows" one, so running it never disturbs the
  Linux pin that tool/fetch_cloudflared.sh maintains alongside it. The first
  fetch records the checksum and every fetch after that is verified against
  it.

  Run this once after cloning if you want off-Wi-Fi sharing available locally,
  and again whenever you deliberately change the pinned build.
  `flutter build windows` copies the result next to the app.

.PARAMETER Force
  Re-download even when the binary is already in place.

.EXAMPLE
  pwsh tool/fetch_cloudflared.ps1
#>
[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$lockPath = Join-Path $PSScriptRoot 'cloudflared.lock.json'
$vendorDir = Join-Path $repoRoot 'windows\vendor\cloudflared'

if (-not (Test-Path $lockPath)) {
    throw "Missing $lockPath -- it names the build to fetch."
}

$allLocks = Get-Content -Raw -Path $lockPath | ConvertFrom-Json
$lock = $allLocks.windows
$target = Join-Path $vendorDir $lock.executable

if ((Test-Path $target) -and -not $Force) {
    $existing = (Get-Item $target).Length / 1MB
    Write-Host ("cloudflared is already in place ({0:N0} MB)." -f $existing)
    Write-Host "  $target"
    Write-Host "Pass -Force to fetch it again."
    exit 0
}

New-Item -ItemType Directory -Path $vendorDir -Force | Out-Null

Write-Host "Downloading $($lock.url)"

# Invoke-WebRequest's progress bar makes the download several times slower in
# Windows PowerShell.
$previousProgress = $ProgressPreference
$ProgressPreference = 'SilentlyContinue'
try {
    Invoke-WebRequest -Uri $lock.url -OutFile $target -UseBasicParsing
} catch {
    Remove-Item -Path $target -ErrorAction SilentlyContinue
    throw "Could not download cloudflared from $($lock.url). If the pinned " +
        "release has been removed, pick a newer tag from " +
        "github.com/cloudflare/cloudflared/releases, update the windows " +
        "entry's url in $lockPath, clear its sha256, and run this again.`n$_"
} finally {
    $ProgressPreference = $previousProgress
}

$actual = (Get-FileHash -Path $target -Algorithm SHA256).Hash.ToLowerInvariant()

if ($lock.sha256) {
    $expected = ([string]$lock.sha256).ToLowerInvariant()
    if ($actual -ne $expected) {
        Remove-Item -Path $target -ErrorAction SilentlyContinue
        throw @"
Checksum mismatch. The file at that URL is not the one this repository pinned.

  expected  $expected
  received  $actual

Either the pinned release was replaced, or something is wrong. If the change
was expected, clear the windows entry's "sha256" in $lockPath and run this
again to re-pin.
"@
    }
    Write-Host "Checksum verified."
} else {
    # Nothing to check against yet. Record what arrived so that every other
    # machine, and every later run here, has something to be checked against.
    # Only this platform's entry changes -- $allLocks still carries Linux's,
    # untouched, back out to disk.
    $lock.sha256 = $actual
    $allLocks.windows = $lock
    $allLocks | ConvertTo-Json -Depth 5 | Set-Content -Path $lockPath -Encoding utf8
    Write-Host "Pinned this download in tool/cloudflared.lock.json:"
    Write-Host "  sha256 $actual"
    Write-Warning "First fetch -- nothing verified it. Compare that value against the upstream release if it matters to you."
}

$size = (Get-Item $target).Length / 1MB
Write-Host ""
Write-Host ("Done -- cloudflared.exe ({0:N0} MB) is at" -f $size)
Write-Host "  $target"
