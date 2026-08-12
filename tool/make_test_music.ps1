# Generates a small, real music library for testing the scanner, metadata
# reader, artwork extraction, hashing and sync pipeline.
#
# Usage:  powershell -ExecutionPolicy Bypass -File tool\make_test_music.ps1 [-Root <path>]
param(
    [string]$Root = (Join-Path $PSScriptRoot "..\.testmusic")
)

$ErrorActionPreference = "Stop"
$Root = [System.IO.Path]::GetFullPath($Root)

if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
New-Item -ItemType Directory -Path $Root -Force | Out-Null

$work = Join-Path $env:TEMP "musicsync-testgen"
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Path $work -Force | Out-Null

function New-Cover([string]$path, [string]$color) {
    & ffmpeg -y -loglevel error -f lavfi -i "color=c=$($color):s=500x500:d=1" -frames:v 1 $path
}

$coverA = Join-Path $work "cover_a.jpg"
$coverB = Join-Path $work "cover_b.jpg"
New-Cover $coverA "0x2E4A7D"
New-Cover $coverB "0x7D2E4A"

function New-Tagged {
    param(
        [string]$Out, [string]$Cover, [double]$Freq, [int]$Seconds,
        [string]$Title, [string]$Artist, [string]$AlbumArtist,
        [string]$Album, [int]$Track, [int]$Disc, [string]$Codec
    )

    $dir = Split-Path $Out -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $args = @(
        "-y", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=$Freq`:duration=$Seconds"
    )
    if ($Cover) { $args += @("-i", $Cover, "-map", "0:a", "-map", "1:v", "-c:v", "mjpeg", "-disposition:v", "attached_pic") }
    else { $args += @("-map", "0:a") }

    $args += @(
        "-c:a", $Codec,
        "-metadata", "title=$Title",
        "-metadata", "artist=$Artist",
        "-metadata", "album_artist=$AlbumArtist",
        "-metadata", "album=$Album",
        "-metadata", "track=$Track",
        "-metadata", "disc=$Disc",
        "-metadata", "date=2024"
    )
    if ($Codec -eq "libmp3lame") { $args += @("-id3v2_version", "3") }
    $args += $Out

    & ffmpeg @args
    if ($LASTEXITCODE -ne 0) { throw "ffmpeg failed for $Out" }
}

$aurora = Join-Path $Root "Neon Fields\Aurora"
New-Tagged -Out (Join-Path $aurora "01 - First Light.mp3")  -Cover $coverA -Freq 440 -Seconds 4 `
    -Title "First Light" -Artist "Neon Fields" -AlbumArtist "Neon Fields" -Album "Aurora" -Track 1 -Disc 1 -Codec "libmp3lame"
New-Tagged -Out (Join-Path $aurora "02 - Second Wind.mp3") -Cover $coverA -Freq 523 -Seconds 5 `
    -Title "Second Wind" -Artist "Neon Fields" -AlbumArtist "Neon Fields" -Album "Aurora" -Track 2 -Disc 1 -Codec "libmp3lame"
New-Tagged -Out (Join-Path $aurora "03 - Third Rail.flac") -Cover $coverA -Freq 587 -Seconds 3 `
    -Title "Third Rail" -Artist "Neon Fields" -AlbumArtist "Neon Fields" -Album "Aurora" -Track 3 -Disc 1 -Codec "flac"

$dust = Join-Path $Root "Static Halo\Dust EP"
New-Tagged -Out (Join-Path $dust "01 - Dust.m4a") -Cover $coverB -Freq 349 -Seconds 4 `
    -Title "Dust" -Artist "Static Halo" -AlbumArtist "Static Halo" -Album "Dust EP" -Track 1 -Disc 1 -Codec "aac"

# Deliberately untagged, to exercise the filename fallback.
& ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=294:duration=3" `
    -map_metadata -1 -c:a pcm_s16le (Join-Path $Root "07 - Ghost Take.wav")

Write-Output "Test library written to $Root"
Get-ChildItem $Root -Recurse -File | ForEach-Object {
    "{0,10:N0}  {1}" -f $_.Length, $_.FullName.Substring($Root.Length + 1)
}
