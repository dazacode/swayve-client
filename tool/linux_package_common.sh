# Sourced by tool/package_linux_{appimage,deb,rpm}.sh — not meant to be run
# directly, hence no shebang or +x bit.
#
# Every Linux package format bundles the same three things — the release
# build, a rasterised app icon, and a freedesktop .desktop entry — into a
# different layout. This prepares those three once so the three scripts stay
# about their format's own packaging rules, not about repeating each other.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bundle_dir="$repo_root/build/linux/x64/release/bundle"

# The human-facing version (e.g. "1.2.0-beta.1") — matches what
# dist/windows/Swayve-<version>-windows.zip already uses, read from the one
# place build_identity_test.dart pins as authoritative: pubspec.yaml's
# version field, "1.2.0-beta.1+6" with the build number split off.
app_version="$(grep -oP '^version:\s*\K[^+]+' "$repo_root/pubspec.yaml")"
app_build="$(grep -oP '^version:\s*\S+\+\K\d+' "$repo_root/pubspec.yaml")"

# Ensure the release bundle actually exists and reports the version we think
# it does, rather than silently packaging a stale build from an earlier run.
ensure_release_bundle() {
  if [[ ! -x "$bundle_dir/music_sync" ]]; then
    echo "No release bundle at $bundle_dir — run 'flutter build linux --release' first." >&2
    exit 1
  fi
  local reported
  reported="$("$bundle_dir/music_sync" --version | grep '^version:' | cut -d' ' -f2)"
  if [[ "$reported" != "$app_version" ]]; then
    echo "Bundle reports version $reported but pubspec.yaml says $app_version — rebuild before packaging." >&2
    exit 1
  fi
}

# Renders assets/brand/icon-master.svg to a square PNG at $1 pixels, written
# to $2. Same master drawing tool/make_icons.ps1 rasterises for the other
# platforms; rsvg-convert is librsvg's renderer, the same engine GTK itself
# uses to draw SVGs, so this icon looks like the rest of the app's chrome
# rather than like a different SVG renderer's interpretation of the same file.
render_icon() {
  local size="$1" dest="$2"
  mkdir -p "$(dirname "$dest")"
  rsvg-convert --width "$size" --height "$size" \
    "$repo_root/assets/brand/icon-master.svg" -o "$dest"
}

# A shared freedesktop entry. `Exec=swayve %U` rather than `music_sync`,
# because every packaged form installs a `swayve` launcher on PATH (a plain
# wrapper around the real binary, kept internally named `music_sync` since
# that is what Flutter's own build tooling controls) — see each package
# script's own launcher for why. StartupWMClass matches the GApplication ID
# `my_application_new()` actually registers
# (linux/CMakeLists.txt's APPLICATION_ID), not the launcher name, which is
# what a desktop environment actually needs to associate a running window
# with this .desktop entry.
write_desktop_file() {
  local dest="$1"
  mkdir -p "$(dirname "$dest")"
  cat > "$dest" <<'EOF'
[Desktop Entry]
Type=Application
Name=Swayve
Comment=Play and share your music library
Exec=swayve %U
Icon=swayve
Terminal=false
Categories=AudioVideo;Audio;Player;
StartupWMClass=dev.seanmusic.music_sync
EOF
}

dist_dir="$repo_root/dist/linux"
mkdir -p "$dist_dir"
