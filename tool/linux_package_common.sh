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
# dist/windows/Swayve-<version>-windows.zip already uses. Set by
# ensure_release_bundle() below, once the bundle it has to come from is
# confirmed to exist.
app_version=""

# Ensure the release bundle actually exists, and read the version to package
# it under from the binary itself rather than from pubspec.yaml — a plain
# local build matches pubspec.yaml's committed version by default, but
# swayve-ci's release workflow overrides it per-build via
# --dart-define=MUSICSYNC_VERSION/--build-name (see release.yml's ios/
# android/windows jobs), and the packaged filename has to follow whatever
# version actually got built, not what happens to be committed.
ensure_release_bundle() {
  if [[ ! -x "$bundle_dir/music_sync" ]]; then
    echo "No release bundle at $bundle_dir — run 'flutter build linux --release' first." >&2
    exit 1
  fi
  app_version="$("$bundle_dir/music_sync" --version | grep '^version:' | cut -d' ' -f2)"
  if [[ -z "$app_version" ]]; then
    echo "Could not read a version out of '$bundle_dir/music_sync --version'." >&2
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

# Populates a freedesktop hicolor icon theme tree at $1 (the directory that
# will become .../icons/hicolor) with every size a desktop environment
# actually looks up — the window list, the app grid, a notification, and a
# HiDPI panel each want a different one, and an icon theme that only offers
# 256 makes GTK/Qt upscale it (soft) for every smaller slot rather than use a
# rendering meant for that size. The scalable/ variant is the master SVG
# itself, which most modern environments prefer outright over any raster when
# it's available.
install_hicolor_icons() {
  local icons_root="$1"
  local size
  for size in 16 22 24 32 48 64 128 256 512; do
    render_icon "$size" "$icons_root/${size}x${size}/apps/swayve.png"
  done
  mkdir -p "$icons_root/scalable/apps"
  cp "$repo_root/assets/brand/icon-master.svg" \
    "$icons_root/scalable/apps/swayve.svg"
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
GenericName=Music Player
Comment=Play and share your music library
Exec=swayve %U
Icon=swayve
Terminal=false
Categories=AudioVideo;Audio;Player;
Keywords=Music;Player;Audio;Sync;
StartupWMClass=dev.seanmusic.music_sync
EOF
}

dist_dir="$repo_root/dist/linux"
mkdir -p "$dist_dir"
