#!/usr/bin/env bash
#
# Rasterises the Swayve app icon into the macOS runner's AppIcon slots.
#
#   macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_{16,32,64,128,256,512,1024}.png
#
# The macOS runner was added after tool/make_icons.ps1 was written, and that
# script — the one that fills the iOS, Android, Windows and Linux slots from
# the same master drawing — cannot be the one to fill these. It is PowerShell,
# and more to the point it leans on ImageMagick for every resize. Nothing in
# the Mac toolchain provides ImageMagick, rsvg-convert or Inkscape by default,
# and a Mac is the only machine that can build the macOS runner at all, so the
# resize has to be done with what a Mac already has: sips, which ships in
# /usr/bin. This script is the macOS half of make_icons.ps1 and deliberately
# touches nothing that script owns.
#
# What it does NOT touch, for the same reasons make_icons.ps1 lists:
#
#   ios/Runner/AppIcon.icon/                 the iOS 26 Liquid Glass icon
#   android/.../drawable/ic_launcher_*.xml   the adaptive icon layers
#   assets/brand/*.svg                       the marks themselves
#   every other platform's raster slots       make_icons.ps1's business
#
# The SVG -> PNG step mirrors make_icons.ps1: a headless Chromium screenshots
# the master at 1024x1024. Chrome renders a standalone SVG document at the
# root of the viewport with no page margin, so a 1024x1024 window over a
# 1024x1024 master is a pixel-for-pixel capture rather than a scaled one — no
# background or viewport fixing up is needed, and the mark is not inset or
# clipped. Everything below 1024 is then a Lanczos-ish downscale by sips from
# that single capture, so every slot comes from the same pixels.
#
# Two things about driving Chrome from a script, both learned the hard way on
# this machine (Chrome 152, macOS 27):
#
#   * `--headless --screenshot` writes the PNG within a couple of seconds and
#     then does not exit — it sits there until it is killed. So this runs it in
#     the background, waits for the screenshot to appear and stop growing, and
#     then kills it. A bare foreground call hangs the script forever.
#   * It gets a throwaway --user-data-dir. Without one it wants the real
#     profile, which fails or interferes when the user has Chrome open.
#
# The main failure mode for this kind of script is a silently blank icon — a
# rasteriser that produced a correctly sized, correctly named, entirely empty
# PNG. So the output is checked before it is believed: the generated 128px
# icon is decoded and its colours counted, and anything with fewer than two
# distinct colours is rejected rather than written off as fine.
#
# Idempotent: run it again after editing assets/brand/icon-master.svg and it
# overwrites the same seven files. It writes nothing anywhere else.
#
# Usage: tool/make_icons_macos.sh

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
master="$repo_root/assets/brand/icon-master.svg"
appiconset="$repo_root/macos/Runner/Assets.xcassets/AppIcon.appiconset"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This script fills the macOS icon slots and needs sips, which is macOS-only." >&2
  echo "On Windows, tool/make_icons.ps1 fills every other platform's slots." >&2
  exit 1
fi

if [[ ! -f "$master" ]]; then
  echo "Missing master drawing: $master" >&2
  exit 1
fi

if [[ ! -d "$appiconset" ]]; then
  echo "Missing $appiconset -- is the macOS runner present?" >&2
  exit 1
fi

for required in sips python3; do
  if ! command -v "$required" >/dev/null 2>&1; then
    echo "$required is required and is not on PATH." >&2
    exit 1
  fi
done

# --- the browser ------------------------------------------------------------
# Any Chromium will do; Chrome is what is actually installed here. $CHROME
# overrides the search for a build in an unusual place.

browser=""
for candidate in \
  "${CHROME:-}" \
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  "/Applications/Chromium.app/Contents/MacOS/Chromium" \
  "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge" \
  "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"; do
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    browser="$candidate"
    break
  fi
done

if [[ -z "$browser" ]]; then
  cat >&2 <<'EOF'
No Chromium-based browser found, and one of them has to render the SVG --
there is no ImageMagick, rsvg-convert or Inkscape on a stock Mac to fall
back to. Looked for Google Chrome, Chromium, Edge and Brave in /Applications
and ~/Applications.

Install Google Chrome, or point this script at a build you already have:

  CHROME="/path/to/Chromium.app/Contents/MacOS/Chromium" tool/make_icons_macos.sh
EOF
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

flat="$work/master-1024.png"
profile="$work/chrome-profile"

# --- master at full size ----------------------------------------------------

echo "Rendering $master with $(basename "$browser")..."

"$browser" \
  --headless \
  --disable-gpu \
  --hide-scrollbars \
  --no-first-run \
  --no-default-browser-check \
  --disable-extensions \
  --disable-background-networking \
  --disable-sync \
  --disable-default-apps \
  --disable-component-update \
  --force-device-scale-factor=1 \
  --window-size=1024,1024 \
  --virtual-time-budget=4000 \
  --user-data-dir="$profile" \
  --screenshot="$flat" \
  "file://$master" \
  >"$work/chrome.log" 2>&1 &
chrome_pid=$!

# Wait for the screenshot to appear and stop growing, then stop the browser --
# it will not stop by itself. 60 half-seconds is a long way past the ~2s this
# actually takes; it is a ceiling, not an expectation.
last_size=-1
for _ in $(seq 1 60); do
  sleep 0.5
  if [[ -s "$flat" ]]; then
    size=$(stat -f%z "$flat")
    if [[ "$size" == "$last_size" ]]; then
      break
    fi
    last_size="$size"
  fi
done

kill "$chrome_pid" 2>/dev/null || true
wait "$chrome_pid" 2>/dev/null || true
# The renderer and GPU helpers are separate processes and outlive the parent.
# The profile path is a fresh mktemp directory, so this matches only ours.
pkill -f "$profile" 2>/dev/null || true

if [[ ! -s "$flat" ]]; then
  echo "The browser produced no screenshot. Its output was:" >&2
  cat "$work/chrome.log" >&2
  exit 1
fi

dimensions="$(sips -g pixelWidth -g pixelHeight "$flat" |
  awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w "x" h}')"
echo "master   $dimensions"

# --- every slot the appiconset wants ----------------------------------------
# sips -Z resamples to fit the given box; the master is square, so each of
# these lands exactly on the nominal size. -s format png keeps it a PNG even
# though the input already is one, because sips otherwise infers the output
# format from the extension and this is one fewer thing to be surprised by.

for size in 16 32 64 128 256 512 1024; do
  dest="$appiconset/app_icon_${size}.png"
  sips -s format png -Z "$size" "$flat" --out "$dest" >/dev/null
  echo "macos    app_icon_${size}.png"
done

# --- is any of that actually the mark? --------------------------------------
# A blank PNG of the right size, in the right place, under the right name is
# the failure this whole script is most likely to produce and least likely to
# notice. Decode one of the results and count its colours: the Swayve mark is
# a white glyph on brand blue, so anything with a single colour in it is a
# rasterisation that silently produced nothing.

python3 - "$appiconset/app_icon_128.png" <<'PY'
import struct
import sys
import zlib

path = sys.argv[1]
data = open(path, 'rb').read()
if data[:8] != b'\x89PNG\r\n\x1a\n':
    sys.exit(f"{path} is not a PNG.")

chunks = {}
idat = bytearray()
pos = 8
while pos < len(data):
    length, kind = struct.unpack('>I4s', data[pos:pos + 8])
    body = data[pos + 8:pos + 8 + length]
    if kind == b'IHDR':
        chunks['IHDR'] = body
    elif kind == b'IDAT':
        idat += body
    pos += length + 12

width, height, depth, colour, _, _, interlace = struct.unpack('>IIBBBBB', chunks['IHDR'])
channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[colour]
if depth != 8 or interlace:
    # Not worth a general PNG decoder in here; sips has never produced one of
    # these, and a check that cannot run should say so rather than pass.
    sys.exit(f"{path} is {depth}-bit/interlace={interlace}; cannot verify it is not blank.")

raw = zlib.decompress(bytes(idat))
stride = width * channels
out = bytearray(stride * height)
prev = bytearray(stride)
pos = 0
for row in range(height):
    filt = raw[pos]
    line = bytearray(raw[pos + 1:pos + 1 + stride])
    pos += 1 + stride
    for i in range(stride):
        a = line[i - channels] if i >= channels else 0
        b = prev[i]
        c = prev[i - channels] if i >= channels else 0
        if filt == 1:
            line[i] = (line[i] + a) & 0xFF
        elif filt == 2:
            line[i] = (line[i] + b) & 0xFF
        elif filt == 3:
            line[i] = (line[i] + ((a + b) >> 1)) & 0xFF
        elif filt == 4:
            p = a + b - c
            pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
            pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
            line[i] = (line[i] + pred) & 0xFF
    out[row * stride:(row + 1) * stride] = line
    prev = line

def pixel(x, y):
    i = y * stride + x * channels
    return tuple(out[i:i + 3])

colours = {pixel(x, y) for y in range(height) for x in range(width)}
if len(colours) < 2:
    only = next(iter(colours))
    sys.exit(
        f"{path} is a single flat colour #{only[0]:02X}{only[1]:02X}{only[2]:02X} -- "
        "the SVG rendered blank. Nothing usable was produced."
    )

corner = pixel(1, 1)
centre = pixel(width // 4, height // 2)
print(
    f"checked  {width}x{height}, {len(colours)} colours, "
    f"corner #{corner[0]:02X}{corner[1]:02X}{corner[2]:02X}, "
    f"glyph #{centre[0]:02X}{centre[1]:02X}{centre[2]:02X}"
)
PY

# --- does Contents.json agree with what was written? ------------------------
# Xcode's asset catalogue names its files in Contents.json, and a slot naming
# a file that is not there is a build error a long way from here. This does
# not rewrite it -- it is hand-kept, like the vector icons make_icons.ps1
# leaves alone -- it only says so if the two have drifted.

python3 - "$appiconset" <<'PY'
import json
import os
import sys

appiconset = sys.argv[1]
with open(os.path.join(appiconset, 'Contents.json')) as f:
    contents = json.load(f)

wanted = {image['filename'] for image in contents['images'] if 'filename' in image}
missing = sorted(n for n in wanted if not os.path.exists(os.path.join(appiconset, n)))
if missing:
    sys.exit(
        "Contents.json names files this script did not produce: "
        + ', '.join(missing)
    )

produced = {f'app_icon_{s}.png' for s in (16, 32, 64, 128, 256, 512, 1024)}
unused = sorted(produced - wanted)
if unused:
    print("note     written but not referenced by Contents.json: " + ', '.join(unused))

print(f"contents {len(contents['images'])} slots, {len(wanted)} files, all present")
PY

echo ""
echo "Done. Only the macOS appiconset was touched; every other platform's"
echo "icons remain tool/make_icons.ps1's business."
