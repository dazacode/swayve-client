#!/usr/bin/env bash
#
# Builds swayve-<version>-1.x86_64.rpm, targeting Fedora and RPM-compatible
# systems — see docs/linux-port-audit.md's packaging plan.
#
# Same layout as tool/package_linux_deb.sh: the whole release bundle under
# /opt/swayve, a `swayve` launcher on PATH, standard desktop integration.
# Not a from-source spec (no %prep/%build) — this packages the release build
# that already exists, the same convenience tradeoff the .deb script makes.
#
# Usage: tool/package_linux_rpm.sh

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/linux_package_common.sh"

ensure_release_bundle

if ! command -v rpmbuild >/dev/null 2>&1; then
  echo "rpmbuild is required (apt install rpm)." >&2
  exit 1
fi
if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "rsvg-convert is required (apt install librsvg2-bin)." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
topdir="$work/rpmbuild"
mkdir -p "$topdir"/{BUILD,RPMS,SOURCES,SPECS,SRPMS,BUILDROOT}

stage="$work/stage"
mkdir -p "$stage"
write_desktop_file "$stage/swayve.desktop"
if command -v desktop-file-validate >/dev/null 2>&1; then
  desktop-file-validate "$stage/swayve.desktop"
fi
render_icon 256 "$stage/swayve.png"

cat > "$stage/swayve" <<'EOF'
#!/bin/sh
exec /opt/swayve/music_sync "$@"
EOF
chmod +x "$stage/swayve"

# RPM's Version field cannot contain a hyphen at all (it's the field
# separator against Release), unlike Debian's tilde convention — "1.2.0" and
# a Release of "0.beta.1" is the standard Fedora pattern for a pre-release,
# and rpm's version comparison sorts a "0."-prefixed release before the
# eventual "1" a stable 1.2.0 would ship as.
rpm_version="${app_version%%-*}"
rpm_prerelease="${app_version#*-}"
rpm_release="0.${rpm_prerelease:-1}"

spec="$topdir/SPECS/swayve.spec"
cat > "$spec" <<EOF
Name: swayve
Version: $rpm_version
Release: $rpm_release%{?dist}
Summary: Play and share your music library
License: Proprietary
URL: https://github.com/dazacode/personalmusicsync
BuildArch: x86_64
Requires: gtk3, glib2, gstreamer1, gstreamer1-plugins-base, gstreamer1-plugins-good
%global _build_id_links none

%description
Swayve is a personal music player and library-sync client. This package
installs the desktop client for Fedora and RPM-compatible systems.

%install
mkdir -p %{buildroot}/opt/swayve
cp -a $bundle_dir/. %{buildroot}/opt/swayve/
mkdir -p %{buildroot}%{_bindir}
install -m 755 $stage/swayve %{buildroot}%{_bindir}/swayve
mkdir -p %{buildroot}%{_datadir}/applications
install -m 644 $stage/swayve.desktop %{buildroot}%{_datadir}/applications/swayve.desktop
mkdir -p %{buildroot}%{_datadir}/icons/hicolor/256x256/apps
install -m 644 $stage/swayve.png %{buildroot}%{_datadir}/icons/hicolor/256x256/apps/swayve.png

%files
/opt/swayve
%{_bindir}/swayve
%{_datadir}/applications/swayve.desktop
%{_datadir}/icons/hicolor/256x256/apps/swayve.png

%post
update-desktop-database -q %{_datadir}/applications &>/dev/null || :
gtk-update-icon-cache -q -t -f %{_datadir}/icons/hicolor &>/dev/null || :

%postun
update-desktop-database -q %{_datadir}/applications &>/dev/null || :
gtk-update-icon-cache -q -t -f %{_datadir}/icons/hicolor &>/dev/null || :

%changelog
* $(date '+%a %b %d %Y') Swayve <support@seanmusic.dev> - ${rpm_version}-${rpm_release}
- Automated Linux port packaging build.
EOF

echo "Running rpmbuild..."
rpmbuild --define "_topdir $topdir" --target x86_64 -bb "$spec"

built_rpm="$(find "$topdir/RPMS" -name '*.rpm' | head -1)"
if [[ -z "$built_rpm" ]]; then
  echo "rpmbuild did not produce an RPM." >&2
  exit 1
fi

out="$dist_dir/swayve-${rpm_version}-${rpm_release}.x86_64.rpm"
cp "$built_rpm" "$out"

echo "Built $out"
