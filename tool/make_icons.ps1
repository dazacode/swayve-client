<#
.SYNOPSIS
    Rasterises the Swayve app icon into every slot the three platforms want.

.DESCRIPTION
    One master drawing - assets/brand/icon-master.svg - becomes:

      ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png   iOS 18 and earlier
      android/app/src/main/res/mipmap-*/ic_launcher.png     API 24-25 launchers
      android/app/src/main/res/mipmap-*/ic_launcher_round.png
      windows/runner/resources/app_icon.ico
      linux/icon.png                                        runtime GTK window icon

    What this script does NOT touch, because those are vector and hand-kept:

      ios/Runner/AppIcon.icon/                 the iOS 26 Liquid Glass icon
      android/.../drawable/ic_launcher_*.xml   the adaptive icon layers
      assets/brand/*.svg                       the marks themselves

    On iOS 26 and Android 8+ the icon is drawn from those vectors and none of
    the PNGs below are used. They exist for the older half of each platform.

    Needs a Chromium (Edge or Chrome, for SVG) and ImageMagick (for the rest).

.EXAMPLE
    pwsh tool/make_icons.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$master = Join-Path $repo 'assets/brand/icon-master.svg'

if (-not (Test-Path $master)) { throw "Missing master drawing: $master" }

# --- tools ------------------------------------------------------------------

$browser = @(
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $browser) { throw 'No Edge or Chrome found; one of them renders the SVG.' }

$magick = (Get-Command magick -ErrorAction SilentlyContinue).Source
if (-not $magick) { throw 'ImageMagick (magick) is not on PATH.' }

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("swayve-icons-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null

# Windows PowerShell turns anything a native exe writes to stderr into an
# ErrorRecord, and both Edge and ImageMagick chat on stderr while succeeding.
# Run them detached from the pipeline and judge them by their exit code.
function Invoke-Exe([string]$Exe, [string[]]$Arguments) {
    $err = Join-Path $work 'stderr.txt'
    # Start-Process joins the list on spaces, so anything holding one - a temp
    # path, an ImageMagick draw primitive - has to carry its own quotes.
    $quoted = $Arguments | ForEach-Object {
        if ($_ -match '\s' -and $_ -notmatch '^".*"$') { '"' + $_ + '"' } else { $_ }
    }
    $p = Start-Process -FilePath $Exe -ArgumentList $quoted -Wait -PassThru `
        -NoNewWindow -RedirectStandardError $err
    if ($p.ExitCode -ne 0) {
        $detail = if (Test-Path $err) { Get-Content $err -Raw } else { '' }
        throw ("{0} exited {1}`n{2}" -f (Split-Path -Leaf $Exe), $p.ExitCode, $detail)
    }
}

try {
    # --- master at full size -------------------------------------------------

    $flat = Join-Path $work 'master-1024.png'
    $url = ([uri](Resolve-Path $master).Path).AbsoluteUri
    Invoke-Exe $browser @(
        '--headless', '--disable-gpu', '--hide-scrollbars',
        '--force-device-scale-factor=1', '--window-size=1024,1024',
        '--virtual-time-budget=4000', "--screenshot=$flat", $url)
    if (-not (Test-Path $flat)) { throw 'The browser produced no screenshot.' }
    Write-Host "master   1024x1024"

    # A circular crop for android:roundIcon. The mark's furthest point sits at
    # 0.482 of the canvas width from centre, so the inscribed circle keeps all
    # of it and this is a plain crop rather than a re-layout.
    $mask = Join-Path $work 'mask.png'
    $round = Join-Path $work 'round-1024.png'
    Invoke-Exe $magick @('-size', '1024x1024', 'xc:black', '-fill', 'white',
        '-draw', 'circle 512,512 512,0', $mask)
    Invoke-Exe $magick @($flat, $mask, '-alpha', 'off', '-compose', 'CopyOpacity',
        '-composite', $round)

    function Write-Png([string]$src, [int]$size, [string]$dest, [switch]$Opaque) {
        $dir = Split-Path -Parent $dest
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ($Opaque) {
            Invoke-Exe $magick @($src, '-filter', 'Lanczos', '-resize', "${size}x${size}",
                '-alpha', 'off', '-strip', "PNG24:$dest")
        } else {
            Invoke-Exe $magick @($src, '-filter', 'Lanczos', '-resize', "${size}x${size}",
                '-strip', "PNG32:$dest")
        }
    }

    # --- iOS, pre-26 --------------------------------------------------------
    # App Store rejects an alpha channel on these, hence -Opaque throughout.

    $appicon = Join-Path $repo 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
    $ios = [ordered]@{
        'Icon-App-20x20@1x.png'     = 20;   'Icon-App-20x20@2x.png'     = 40
        'Icon-App-20x20@3x.png'     = 60;   'Icon-App-29x29@1x.png'     = 29
        'Icon-App-29x29@2x.png'     = 58;   'Icon-App-29x29@3x.png'     = 87
        'Icon-App-40x40@1x.png'     = 40;   'Icon-App-40x40@2x.png'     = 80
        'Icon-App-40x40@3x.png'     = 120;  'Icon-App-60x60@2x.png'     = 120
        'Icon-App-60x60@3x.png'     = 180;  'Icon-App-76x76@1x.png'     = 76
        'Icon-App-76x76@2x.png'     = 152;  'Icon-App-83.5x83.5@2x.png' = 167
        'Icon-App-1024x1024@1x.png' = 1024
    }
    foreach ($name in $ios.Keys) {
        Write-Png $flat $ios[$name] (Join-Path $appicon $name) -Opaque
    }
    Write-Host ("ios      {0} files" -f $ios.Count)

    # --- Android, pre-adaptive ----------------------------------------------

    $res = Join-Path $repo 'android/app/src/main/res'
    $densities = [ordered]@{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }
    foreach ($d in $densities.Keys) {
        $px = $densities[$d]
        Write-Png $flat  $px (Join-Path $res "mipmap-$d/ic_launcher.png") -Opaque
        Write-Png $round $px (Join-Path $res "mipmap-$d/ic_launcher_round.png")
    }
    Write-Host ("android  {0} densities, square and round" -f $densities.Count)

    # --- Windows ------------------------------------------------------------

    $ico = Join-Path $repo 'windows/runner/resources/app_icon.ico'
    Invoke-Exe $magick @($flat, '-filter', 'Lanczos',
        '-define', 'icon:auto-resize=256,128,64,48,40,32,24,20,16', $ico)
    Write-Host "windows  app_icon.ico"

    # --- Linux ----------------------------------------------------------------
    # A single raster committed to the repo, the same way app_icon.ico is: the
    # packaged forms (AppImage/.deb/.rpm) render their own hicolor icon set
    # straight from the SVG at package time (see tool/linux_package_common.sh),
    # but the GTK window itself has to load an icon file at runtime, and that
    # has to exist for an unpackaged `flutter run`/`flutter build` too — there
    # is no packaging step in dev to rasterise anything for it. 512 is large
    # enough for any window-manager taskbar/alt-tab/HiDPI use without needing
    # a multi-resolution format the way Windows' .ico does.
    $linuxIcon = Join-Path $repo 'linux/icon.png'
    Write-Png $flat 512 $linuxIcon
    Write-Host "linux    icon.png"
}
finally {
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host 'Done. The vector icons (iOS 26, Android 8+) were not touched.'
