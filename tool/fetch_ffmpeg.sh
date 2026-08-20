#!/usr/bin/env bash
#
# Puts an ffmpeg binary where the Linux build expects to find it.
#
# The desktop half converts lossless albums to AAC before sending them to a
# phone, the same on Linux as on Windows. There is no bundled binary here
# today -- system ffmpeg on PATH is the default (see encoder.dart and
# docs/linux-port-audit.md's FFmpeg bundling note) -- but for anyone who
# wants the same "ships next to the app" behaviour Windows gets, this is
# that fetch, pointed at BtbN's Linux autobuild instead of the Windows one.
#
# The binary is fetched rather than committed: a 100 MB executable does not
# belong in a git history, and a download from a published release is
# something anyone can verify. The first fetch records the checksum in
# tool/ffmpeg.lock.json's "linux" entry and every fetch after that is
# verified against it.
#
# Run this once after cloning if you want a vendored copy, and again
# whenever you deliberately change the pinned build. `flutter build linux`
# copies the result next to the app.
#
# Usage:
#   tool/fetch_ffmpeg.sh [--force]
#
# --force  Re-download even when the binary is already in place.

set -euo pipefail

force=0
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(dirname "$script_dir")"
lock_path="$script_dir/ffmpeg.lock.json"
vendor_dir="$repo_root/linux/vendor/ffmpeg"

if [[ ! -f "$lock_path" ]]; then
  echo "Missing $lock_path -- it names the build to fetch." >&2
  exit 1
fi

# python3 rather than jq: it is already a dependency of the Flutter/Linux dev
# setup documented in docs/linux-wsl-development.md, whereas jq is one more
# thing to apt-install on every machine and CI image that runs this.
read_field() {
  python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['linux'][sys.argv[2]])" "$lock_path" "$1"
}

url="$(read_field url)"
sha256_expected="$(read_field sha256)"
executable="$(read_field executable)"
target="$vendor_dir/$executable"

if [[ -f "$target" && "$force" -ne 1 ]]; then
  existing_mb=$(( $(stat -c%s "$target") / 1024 / 1024 ))
  echo "ffmpeg is already in place (${existing_mb} MB)."
  echo "  $target"
  echo "Pass --force to fetch it again."
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

archive="$work/ffmpeg.tar.xz"

echo "Downloading $url"
echo "This is a ~100 MB archive; it runs once."
curl -fSL --progress-bar -o "$archive" "$url"

actual="$(sha256sum "$archive" | cut -d' ' -f1)"

if [[ -n "$sha256_expected" && "$sha256_expected" != "null" ]]; then
  if [[ "$actual" != "$sha256_expected" ]]; then
    cat >&2 <<EOF
Checksum mismatch. The archive at that URL is not the one this repository pinned.

  expected  $sha256_expected
  received  $actual

Either the upstream 'latest' tag moved (BtbN republishes it), or something is
wrong. If the move was expected, clear "linux.sha256" in tool/ffmpeg.lock.json
and run this again to re-pin.
EOF
    exit 1
  fi
  echo "Checksum verified."
else
  # Nothing to check against yet. Record what arrived so that every other
  # machine, and every later run here, has something to be checked against.
  python3 -c "
import json, sys
path = sys.argv[1]
with open(path) as f:
    lock = json.load(f)
lock['linux']['sha256'] = sys.argv[2]
with open(path, 'w') as f:
    json.dump(lock, f, indent=2)
    f.write('\n')
" "$lock_path" "$actual"
  echo "Pinned this download in tool/ffmpeg.lock.json:"
  echo "  sha256 $actual"
  echo "First fetch -- nothing verified it. Compare that value against the upstream release if it matters to you." >&2
fi

echo "Extracting..."
unpacked="$work/unpacked"
mkdir -p "$unpacked"
tar -xJf "$archive" -C "$unpacked"

binary="$(find "$unpacked" -type f -name "$executable" -print -quit)"
if [[ -z "$binary" ]]; then
  echo "The archive did not contain $executable." >&2
  exit 1
fi

mkdir -p "$vendor_dir"
cp "$binary" "$target"
chmod +x "$target"

# Ship the licence next to the binary. LGPL builds may be redistributed, and
# the terms travelling with the file is part of how.
license="$(find "$unpacked" \( -iname 'LICENSE*' -o -iname 'COPYING*' \) -type f -print -quit)"
if [[ -n "$license" ]]; then
  cp "$license" "$vendor_dir/LICENSE-ffmpeg.txt"
fi

size_mb=$(( $(stat -c%s "$target") / 1024 / 1024 ))
echo ""
echo "Done -- $executable (${size_mb} MB) is at"
echo "  $target"
echo ""
echo "There is no Linux install step copying this next to the built binary yet"
echo "(unlike Windows -- see windows/CMakeLists.txt) since the app already"
echo "works without it: encoder.dart falls back to bare 'ffmpeg' on PATH."
echo "This vendored copy is picked up when the app runs from this checkout,"
echo "e.g. under 'flutter run', and is here for whoever wants that CMake step"
echo "added later."
