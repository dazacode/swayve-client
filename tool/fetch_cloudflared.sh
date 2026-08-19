#!/usr/bin/env bash
#
# Puts a cloudflared binary where the Linux build expects to find it.
#
# Off-Wi-Fi library sharing relays an invite through a Cloudflare Tunnel, and
# cloudflared is the client that opens one. The binary is fetched rather than
# committed, for the same reason tool/fetch_cloudflared.ps1 does the same on
# Windows: a multi-ten-MB executable does not belong in a git history, and a
# download from a published release is something anyone can verify.
#
# tool/cloudflared.lock.json holds one entry per platform; this script only
# ever reads and writes the "linux" one, so running it never disturbs the
# Windows pin that tool/fetch_cloudflared.ps1 maintains alongside it. Like
# the Windows release, cloudflared publishes the Linux binary as a bare
# executable, so there is nothing to unpack — it just needs its executable
# bit set, which a plain download does not carry.
#
# The first fetch records the checksum in tool/cloudflared.lock.json and
# every fetch after that is verified against it.
#
# Run this once after cloning if you want off-Wi-Fi sharing available
# locally, and again whenever you deliberately change the pinned build.
# `flutter build linux` copies the result next to the app.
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

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
lock_path="$script_dir/cloudflared.lock.json"
vendor_dir="$repo_root/linux/vendor/cloudflared"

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
sys.stdout.write(str(data['linux'][sys.argv[2]]))
" "$lock_path" "$1"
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

if ! download "$target" "$url"; then
  rm -f "$target"
  echo "Could not download cloudflared from $url. If the pinned release has" >&2
  echo "been removed, pick a newer tag from" >&2
  echo "github.com/cloudflare/cloudflared/releases, update the linux entry's" >&2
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

actual="$(sha256 "$target" | tr '[:upper:]' '[:lower:]')"

if [[ -n "$sha256_expected" ]]; then
  expected_lower="$(printf '%s' "$sha256_expected" | tr '[:upper:]' '[:lower:]')"
  if [[ "$actual" != "$expected_lower" ]]; then
    rm -f "$target"
    cat >&2 <<EOF
Checksum mismatch. The file at that URL is not the one this repository pinned.

  expected  $expected_lower
  received  $actual

Either the pinned release was replaced, or something is wrong. If the change
was expected, clear the linux entry's "sha256" in $lock_path and run this
again to re-pin.
EOF
    exit 1
  fi
  echo "Checksum verified."
else
  # Nothing to check against yet. Record what arrived so that every other
  # machine, and every later run here, has something to be checked against.
  # Only the linux entry changes -- the windows entry and the top-level
  # comment come back out untouched.
  python3 -c "
import json, sys
lock_path, actual = sys.argv[1], sys.argv[2]
with open(lock_path) as f:
    data = json.load(f)
data['linux']['sha256'] = actual
with open(lock_path, 'w') as f:
    json.dump(data, f, indent=2)
    f.write('\n')
" "$lock_path" "$actual"
  echo "Pinned this download in tool/cloudflared.lock.json:"
  echo "  sha256 $actual"
  echo "Warning: first fetch -- nothing verified it. Compare that value against the upstream release if it matters to you." >&2
fi

chmod +x "$target"

size_mb=$(( $(stat -c%s "$target" 2>/dev/null || stat -f%z "$target") / 1024 / 1024 ))
echo ""
echo "Done -- $executable (${size_mb} MB) is at"
echo "  $target"
