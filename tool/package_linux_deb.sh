#!/usr/bin/env bash
#
# Builds swayve_<version>_amd64.deb, targeting Ubuntu/Debian and their
# derivatives (Tier 1) — see docs/linux-port-audit.md's packaging plan.
#
# Installs the whole release bundle under /opt/swayve (the FHS-sanctioned
# location for a self-contained application with its own private .so files —
# spreading a bundle like this across /usr/bin and /usr/lib file-by-file is
# for packages that only ship a handful of files, not a full Flutter/GTK
# bundle), a `swayve` launcher on PATH, and standard desktop integration.
#
# Usage: tool/package_linux_deb.sh

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/linux_package_common.sh"

ensure_release_bundle

if ! command -v dpkg-deb >/dev/null 2>&1; then
  echo "dpkg-deb is required (should ship by default on Debian/Ubuntu)." >&2
  exit 1
fi
if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "rsvg-convert is required (apt install librsvg2-bin)." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
pkg_root="$work/swayve"

echo "Staging package tree..."
mkdir -p "$pkg_root/opt/swayve" "$pkg_root/usr/bin"
cp -a "$bundle_dir/." "$pkg_root/opt/swayve/"

cat > "$pkg_root/usr/bin/swayve" <<'EOF'
#!/bin/sh
exec /opt/swayve/music_sync "$@"
EOF
chmod +x "$pkg_root/usr/bin/swayve"

write_desktop_file "$pkg_root/usr/share/applications/swayve.desktop"
if command -v desktop-file-validate >/dev/null 2>&1; then
  desktop-file-validate "$pkg_root/usr/share/applications/swayve.desktop"
fi
render_icon 256 "$pkg_root/usr/share/icons/hicolor/256x256/apps/swayve.png"

# Debian version syntax forbids a bare hyphen in the upstream part unless a
# debian_revision follows it — "~" is the conventional pre-release marker
# instead, and dpkg's version comparison sorts anything with a "~" before
# the same string without one, so 1.2.0~beta.1-1 correctly orders before a
# future 1.2.0-1 stable release rather than after it.
deb_version="${app_version/-/\~}-1"

mkdir -p "$pkg_root/DEBIAN"
cat > "$pkg_root/DEBIAN/control" <<EOF
Package: swayve
Version: $deb_version
Section: sound
Priority: optional
Architecture: amd64
Depends: libgtk-3-0, libglib2.0-0, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good
Recommends: gstreamer1.0-plugins-bad
Maintainer: Swayve <support@seanmusic.dev>
Homepage: https://github.com/dazacode/personalmusicsync
Description: Play and share your music library
 Swayve is a personal music player and library-sync client. This package
 installs the desktop client for Ubuntu, Debian and derivatives.
EOF

# Refreshes the desktop database and icon cache so Swayve shows up in an
# application launcher immediately, without waiting for whatever periodic
# refresh the desktop environment does on its own. Both commands are
# advisory best-effort: a minimal system without either installed should
# still finish installing the package rather than failing on them.
cat > "$pkg_root/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
command -v update-desktop-database >/dev/null 2>&1 && \
  update-desktop-database -q /usr/share/applications || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && \
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
exit 0
EOF
chmod +x "$pkg_root/DEBIAN/postinst"

cat > "$pkg_root/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
command -v update-desktop-database >/dev/null 2>&1 && \
  update-desktop-database -q /usr/share/applications || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && \
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
exit 0
EOF
chmod +x "$pkg_root/DEBIAN/postrm"

out="$dist_dir/swayve_${app_version}_amd64.deb"
rm -f "$out"

echo "Building .deb..."
fakeroot dpkg-deb --root-owner-group --build "$pkg_root" "$out"

echo "Built $out"
