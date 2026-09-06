#!/usr/bin/env bash
#
# Puts a cloudflared binary where the Linux and macOS builds expect to find it.
#
# Off-Wi-Fi library sharing relays an invite through a Cloudflare Tunnel, and
# cloudflared is the client that opens one. The binary is fetched rather than
# committed, for the same reason tool/fetch_cloudflared.ps1 does the same on
# Windows: a multi-ten-MB executable does not belong in a git history, and a
# download from a published release is something anyone can verify.
#
# tool/cloudflared.lock.json holds one entry per platform; this script reads
# and writes only the entry for the platform it is running on — `uname` picks
# between "linux" and "macos" — so running it disturbs neither the other Unix
# pin nor the Windows one that tool/fetch_cloudflared.ps1 maintains alongside
# them.
#
# What upstream publishes is not the same shape on both. Linux, like Windows,
# gets a bare executable: there is nothing to unpack, and it needs only its
# executable bit set, which a plain download does not carry. Darwin gets a
# .tgz, so there is one `tar -xzf` before the same single `cloudflared` binary
# ends up in the same place. The checksum is taken over whatever actually came
# down the wire — the archive on a Mac, the executable on Linux — and checked
# before anything is unpacked, because verifying after unpacking would be
# verifying a file this script had already trusted.
#
# The first fetch records the checksum in tool/cloudflared.lock.json and
# every fetch after that is verified against it.
#
# Run this once after cloning if you want off-Wi-Fi sharing available
# locally, and again whenever you deliberately change the pinned build.
# Note what does *not* happen afterwards, on either platform: nothing copies
# the result next to the built app. Only Windows has an install rule for it
# (see the CLOUDFLARED_BINARY block in windows/CMakeLists.txt); linux/ has no
# vendor rule anywhere and neither does macos/Runner.xcodeproj. So the binary
# fetched here is found only by the in-checkout candidate that `_candidates()`
# in lib/desktop/relay/cloudflared_binary.dart walks, which means it works when
# the app is run from a checkout and not when it is run from a bundle. That
# gap predates macOS and is Linux's too.
#
# Usage: tool/fetch_cloudflared.sh [--force]
#   --force   Re-download even when the binary is already in place.

set -euo pipefail

force=0
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    *)
      echo "Unknown argument: $arg" >&2
      echo "Usage: tool/fetch_cloudflared.sh [--force]" >&2
      exit 1
      ;;
  esac
done

# Which lock entry to read, and which runner's vendor directory the result
# belongs in. The two travel together: the vendored copy lives under the
# runner it serves — linux/vendor/cloudflared for the Linux build,
# macos/vendor/cloudflared for the Mac one — which is the convention
# `_candidates()` in lib/desktop/relay/cloudflared_binary.dart walks when it
# looks for a binary inside a checkout rather than beside an installed app.
case "$(uname -s)" in
  Linux) platform="linux" ;;
  Darwin) platform="macos" ;;
  *)
    echo "This script fetches the Linux and macOS builds of cloudflared;" >&2
    echo "$(uname -s) is neither. On Windows, run tool/fetch_cloudflared.ps1." >&2
    exit 1
    ;;
esac

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
lock_path="$script_dir/cloudflared.lock.json"
vendor_dir="$repo_root/$platform/vendor/cloudflared"

if [[ ! -f "$lock_path" ]]; then
  echo "Missing $lock_path -- it names the build to fetch." >&2
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to read/update $lock_path (no jq dependency here)." >&2
  exit 1
fi

# A tiny inline JSON helper rather than a jq dependency -- python3 is already
# a build requirement for this repo's tooling elsewhere, jq is not.
lock_get() {
  python3 -c "
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
sys.stdout.write(str(data[sys.argv[2]][sys.argv[3]]))
" "$lock_path" "$platform" "$1"
}

url="$(lock_get url)"
sha256_expected="$(lock_get sha256)"
executable="$(lock_get executable)"
target="$vendor_dir/$executable"

if [[ -f "$target" && "$force" -eq 0 ]]; then
  existing_mb=$(( $(stat -c%s "$target" 2>/dev/null || stat -f%z "$target") / 1024 / 1024 ))
  echo "cloudflared is already in place (${existing_mb} MB)."
  echo "  $target"
  echo "Pass --force to fetch it again."
  exit 0
fi

mkdir -p "$vendor_dir"

# On a Mac the thing at that URL is an archive rather than the binary, so it
# lands beside the target under its own name and is deleted once unpacked.
# Everywhere else the download *is* the target and there is no second step.
if [[ "$platform" == "macos" ]]; then
  download_target="$target.tgz"
else
  download_target="$target"
fi

echo "Downloading $url"

download() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -o "$1" "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$1" "$2"
  else
    echo "Neither curl nor wget is available to download cloudflared." >&2
    exit 1
  fi
}

if ! download "$download_target" "$url"; then
  rm -f "$download_target"
  echo "Could not download cloudflared from $url. If the pinned release has" >&2
  echo "been removed, pick a newer tag from" >&2
  echo "github.com/cloudflare/cloudflared/releases, update the $platform entry's" >&2
  echo "url in $lock_path, clear its sha256, and run this again." >&2
  exit 1
fi

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    python3 -c "
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], 'rb') as f:
    for chunk in iter(lambda: f.read(1 << 20), b''):
        h.update(chunk)
sys.stdout.write(h.hexdigest())
" "$1"
  fi
}

actual="$(sha256 "$download_target" | tr '[:upper:]' '[:lower:]')"

if [[ -n "$sha256_expected" ]]; then
  expected_lower="$(printf '%s' "$sha256_expected" | tr '[:upper:]' '[:lower:]')"
  if [[ "$actual" != "$expected_lower" ]]; then
    rm -f "$download_target"
    cat >&2 <<EOF
Checksum mismatch. The file at that URL is not the one this repository pinned.

  expected  $expected_lower
  received  $actual

Either the pinned release was replaced, or something is wrong. If the change
was expected, clear the $platform entry's "sha256" in $lock_path and run this
again to re-pin.
EOF
    exit 1
  fi
  echo "Checksum verified."
else
  # Nothing to check against yet. Record what arrived so that every other
  # machine, and every later run here, has something to be checked against.
  # Only this platform's entry changes -- the other two entries and the
  # top-level comment come back out untouched.
  python3 -c "
import json, sys
lock_path, platform, actual = sys.argv[1], sys.argv[2], sys.argv[3]
with open(lock_path) as f:
    data = json.load(f)
data[platform]['sha256'] = actual
with open(lock_path, 'w') as f:
    json.dump(data, f, indent=2)
    f.write('\n')
" "$lock_path" "$platform" "$actual"
  echo "Pinned this download in tool/cloudflared.lock.json:"
  echo "  sha256 $actual"
  echo "Warning: first fetch -- nothing verified it. Compare that value against the upstream release if it matters to you." >&2
fi

if [[ "$platform" == "macos" ]]; then
  # The Darwin asset is a gzipped tar holding the one `cloudflared` binary and
  # nothing else, so unpacking it into the vendor directory leaves exactly what
  # the bare download leaves on Linux, at exactly the same path. This happens
  # after the checksum has had its say, never before: an archive is the last
  # thing that should be unpacked on trust.
  if ! tar -xzf "$download_target" -C "$vendor_dir"; then
    rm -f "$download_target"
    echo "Downloaded $url but could not unpack it." >&2
    exit 1
  fi
  rm -f "$download_target"

  if [[ ! -f "$target" ]]; then
    echo "Unpacked $url but there is no $executable in $vendor_dir. Upstream" >&2
    echo "may have changed what the archive holds; look inside it and update" >&2
    echo "the macos entry's executable in $lock_path if so." >&2
    exit 1
  fi
fi

chmod +x "$target"

size_mb=$(( $(stat -c%s "$target" 2>/dev/null || stat -f%z "$target") / 1024 / 1024 ))
echo ""
echo "Done -- $executable (${size_mb} MB) is at"
echo "  $target"
