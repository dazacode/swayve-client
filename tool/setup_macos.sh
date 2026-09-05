#!/usr/bin/env bash
#
# Gets a fresh clone of this repository ready to build on a Mac.
#
# Everything this does could be done by hand -- it is `flutter pub get`, the
# CocoaPods generation that a first iOS build would do anyway, and a look at
# whether the toolchain is actually present. It exists so that the answer to
# "what do I run after cloning" is one line, and so that a missing piece is
# reported as a sentence rather than as a build failure five minutes in.
#
# It installs nothing on your behalf. Where something is missing it says what
# to install and stops, because silently running a package manager on someone
# else's machine is not this script's business.
#
# Idempotent: run it again after a pull that changes pubspec.yaml or adds an
# iOS plugin.
#
# Usage:
#   tool/setup_macos.sh [--verify]
#
# --verify  Also run `flutter analyze` and `flutter test` at the end, which is
#           the real proof the checkout is good. Takes a few minutes.

set -euo pipefail

verify=0
for arg in "$@"; do
  case "$arg" in
    --verify) verify=1 ;;
    -h|--help) awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

# Colours, but only when a terminal is watching.
if [ -t 1 ]; then
  bold=$'\033[1m'; green=$'\033[32m'; yellow=$'\033[33m'; red=$'\033[31m'; off=$'\033[0m'
else
  bold=''; green=''; yellow=''; red=''; off=''
fi

step() { echo; echo "${bold}==> $*${off}"; }
ok()   { echo "  ${green}OK${off}    $*"; }
warn() { echo "  ${yellow}NOTE${off}  $*"; }
die()  { echo; echo "  ${red}STOP${off}  $*" >&2; exit 1; }

if [ "$(uname -s)" != "Darwin" ]; then
  die "This script is for macOS. On Windows see BUILDING.md; on Linux use tool/fetch_ffmpeg.sh and flutter build linux."
fi

# Run from the repository root no matter where this was invoked from.
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
[ -f pubspec.yaml ] || die "pubspec.yaml is not in $repo_root -- is this a full clone?"

step "Toolchain"

command -v flutter >/dev/null 2>&1 || die \
  "Flutter is not on PATH. Install it (https://docs.flutter.dev/get-started/install/macos), then re-run this."
flutter_version="$(flutter --version 2>/dev/null | sed -n 's/^Flutter \([0-9.]*\).*/\1/p' | head -1)"
ok "Flutter ${flutter_version:-(version not reported)}"
expected="3.47.1"
if [ -n "$flutter_version" ] && [ "$flutter_version" != "$expected" ]; then
  warn "This tree was last built against Flutter $expected. A different version is usually fine,"
  warn "but if analysis or the build disagrees with CI, this is the first thing to check."
fi

if command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1; then
  ok "$(xcodebuild -version | head -1)"
else
  die "Xcode is not installed, or the command line tools are selected instead of the full app.
        Install Xcode from the App Store, then:
          sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
          sudo xcodebuild -license accept
        Xcode 26 or later is what builds the SyncActivity extension's icon -- see BUILDING.md."
fi

if command -v pod >/dev/null 2>&1; then
  ok "CocoaPods $(pod --version 2>/dev/null)"
else
  die "CocoaPods is missing, and the iOS build needs it:
          brew install cocoapods        # or: sudo gem install cocoapods"
fi

step "Packages"

# The plugin catalogue is a separate repository, pinned by commit in
# pubspec.yaml and fetched by pub. A local clone beside this one is only for
# editing both halves together, and is never required to build.
if [ -d swayve-plugins ]; then
  warn "swayve-plugins/ is present. That is a separate repository, gitignored here,"
  warn "and it is only consulted if pubspec_overrides.yaml points at it."
fi
if [ -f pubspec_overrides.yaml ]; then
  warn "pubspec_overrides.yaml exists -- packages will resolve from local paths, not the pinned commits."
fi

flutter pub get
ok "Dart packages resolved"

step "iOS project"

# `--config-only` stops short of compiling: it writes the Generated.xcconfig
# the Xcode project reads, injects the plugins, and runs CocoaPods. That is
# exactly the part of a first build that a fresh clone is missing, without the
# ten minutes of compiling that would follow it.
if flutter build ios --config-only --no-codesign; then
  ok "Xcode configuration written and Pods installed"
else
  warn "flutter build ios --config-only did not finish. Falling back to a direct pod install."
  if [ -f ios/Podfile ]; then
    ( cd ios && pod install )
    ok "Pods installed"
  else
    warn "No ios/Podfile yet -- open ios/Runner.xcworkspace and build once, or re-run this script."
  fi
fi

step "Android"

# Nothing to generate; Gradle fetches what it needs on first build. This only
# reports whether the SDK is there, since an Android build is available on this
# machine too and its absence is worth knowing about now rather than later.
if flutter doctor 2>/dev/null | grep -qE '^\[.\] Android toolchain'; then
  if flutter doctor 2>/dev/null | grep -qE '^\[✓\] Android toolchain'; then
    ok "Android toolchain ready"
  else
    warn "Android toolchain is incomplete -- run 'flutter doctor' for the detail."
    warn "iOS work is unaffected."
  fi
fi

if [ "$verify" -eq 1 ]; then
  step "Verifying"
  flutter analyze
  ok "Analysis clean"
  flutter test
  ok "Tests passed"
fi

step "Ready"
cat <<'NEXT'
  flutter devices                     what you can run on
  flutter run -d <device>             the app, on a simulator or a paired iPhone
  flutter test                        the suite that runs everywhere
  flutter analyze                     strict here -- unused imports are errors
  open ios/Runner.xcworkspace         the workspace, never the .xcodeproj

  There is no macOS desktop build in this repository; on this machine you are
  working on the phone half plus everything platform-independent. AGENTS.md has
  the rest, BUILDING.md has the four targets in full.
NEXT
