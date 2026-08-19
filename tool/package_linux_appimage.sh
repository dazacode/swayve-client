#!/usr/bin/env bash
#
# Builds Swayve-<version>-x86_64.AppImage: the portable fallback package,
# meant to run on any reasonably modern x86_64 distro without installing
# anything — see docs/linux-port-audit.md's packaging plan.
#
# Bundles the whole release build (GTK/GStreamer themselves are left as
# system dependencies, not bundled — being conservative about the runtime
# baseline means relying on libraries every Tier 1/2 target already ships,
# rather than shipping a second copy that can drift from the host's own).
#
# Usage: tool/package_linux_appimage.sh

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/linux_package_common.sh"

ensure_release_bundle

if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "rsvg-convert is required (apt install librsvg2-bin)." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
appdir="$work/Swayve.AppDir"

echo "Staging AppDir..."
mkdir -p "$appdir/usr/bin"
cp -a "$bundle_dir/." "$appdir/usr/bin/"

# AppRun is the entry point every AppImage runtime looks for. $APPDIR is set
# by the runtime to wherever it mounted/extracted the image, so this has to
# resolve the bundle relative to that rather than any fixed path.
cat > "$appdir/AppRun" <<'EOF'
#!/usr/bin/env bash
set -e
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$here/usr/bin/music_sync" "$@"
EOF
chmod +x "$appdir/AppRun"

write_desktop_file "$appdir/swayve.desktop"
if command -v desktop-file-validate >/dev/null 2>&1; then
  desktop-file-validate "$appdir/swayve.desktop"
fi

render_icon 256 "$appdir/swayve.png"
# AppImage convention: also expected at .DirIcon.
cp "$appdir/swayve.png" "$appdir/.DirIcon"

# appimagetool has no dated release channel worth pinning a checksum against
# the way ffmpeg/cloudflared do (see tool/fetch_ffmpeg.sh, fetch_cloudflared.sh
# for that pattern) — its "continuous" tag is genuinely the intended way to
# consume it. Cached locally after the first fetch so repeat packaging runs
# don't re-download it.
tool_cache="$repo_root/.cache/linux-package-tools"
mkdir -p "$tool_cache"
appimagetool="$tool_cache/appimagetool-x86_64.AppImage"
if [[ ! -x "$appimagetool" ]]; then
  echo "Fetching appimagetool..."
  curl -fL --retry 3 -o "$appimagetool" \
    "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage"
  chmod +x "$appimagetool"
fi

out="$dist_dir/Swayve-${app_version}-x86_64.AppImage"
rm -f "$out"

echo "Running appimagetool..."
# appimagetool wants to FUSE-mount itself, which isn't available in every
# sandbox (this one included) — --appimage-extract-and-run makes it unpack
# and run directly instead.
ARCH=x86_64 "$appimagetool" --appimage-extract-and-run "$appdir" "$out"

echo "Built $out"
