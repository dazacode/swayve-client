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
#           the real proof the checkout is good. On an M5 Air that is about a
#           minute on top of the fifteen seconds the rest of this takes:
#           analysis a few seconds, the suite around forty-five.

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
#
# `--no-pub` because the Packages step above has already resolved. Without it
# this command runs its own `flutter pub get` and the resolve happens twice,
# which is the one place in this script that genuinely did pay for it twice.
if flutter build ios --config-only --no-codesign --no-pub; then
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

step "macOS project"

# The same trick as the iOS step above, for the desktop runner this repo gained
# alongside it. It matters for the same reason: `macos/Pods/` is not committed,
# and most of the plugin surface resolves through Swift Package Manager but
# `flutter_inappwebview_macos` does not, so a fresh clone has a Podfile and no
# Pods until something generates them.
#
# There is no `--no-codesign` here, and that is not an omission. macOS has no
# equivalent flag because it does not need one: an unsigned local build is
# ordinary on the Mac, where on iOS it is impossible. See docs/macos-port-plan.md
# section 0.4 for why that asymmetry is the reason a Mac build needs no Apple
# Developer account and an iOS device build does.
if flutter build macos --config-only --no-pub; then
  ok "macOS configuration written and Pods installed"
else
  warn "flutter build macos --config-only did not finish. Falling back to a direct pod install."
  if [ -f macos/Podfile ]; then
    ( cd macos && pod install )
    ok "Pods installed"
  else
    warn "No macos/Podfile yet -- open macos/Runner.xcworkspace and build once, or re-run this script."
  fi
fi

step "Android"

# Nothing to generate; Gradle fetches what it needs on first build. This only
# reports whether the SDK is there, since an Android build is available on this
# machine too and its absence is worth knowing about now rather than later.
#
# `flutter doctor` is called once and captured, for two reasons that are each
# easy to undo by accident:
#
#   * it takes about six seconds -- it probes Xcode, the Android SDK, a JVM and
#     the attached devices -- so it is not something to call once to find the
#     line and again to read it. Little of that is CPU; the cost is the wait.
#   * its status marker is `✓`, three bytes of UTF-8. A `.` in a regex matches
#     it only in a UTF-8 locale; under `LC_ALL=C`, or with LANG unset as is
#     normal over ssh and in an agent's shell, `.` is one byte and the match
#     never fires. Checked against /usr/bin/grep on macOS: `^\[.\]` matches
#     under C.UTF-8 and en_US.UTF-8 and fails under both of the others.
#     Comparing the marker as a whole string sidesteps the locale entirely.
#
# It does *not* need capturing to survive `pipefail`. An earlier version of this
# comment claimed `flutter doctor` exits non-zero when a check fails; it does
# not. A run with `[✗] Android toolchain` and "Doctor found issues in 1
# category" still exits 0, so the pipeline was never the reason this went
# quiet. The locale was.
doctor_output="$(flutter doctor 2>/dev/null || true)"
android_line="$(printf '%s\n' "$doctor_output" | grep -m1 'Android toolchain' || true)"

if [ -z "$android_line" ]; then
  warn "flutter doctor said nothing about the Android toolchain. Run it yourself for the detail."
  warn "iOS work is unaffected."
else
  marker="${android_line%%]*}"
  marker="${marker#\[}"
  if [ "$marker" = "✓" ]; then
    ok "Android toolchain ready"
  else
    warn "Android toolchain is incomplete: ${android_line}"
    warn "Run 'flutter doctor' for the detail. iOS work is unaffected."
  fi
fi

if [ "$verify" -eq 1 ]; then
  step "Verifying"
  # `--no-pub` on both: pub resolved above and the lockfile has not moved, so
  # the implicit `pub get` would only revalidate it locally -- about half a
  # second each. Worth skipping, but it is tidiness rather than heat.
  flutter analyze --no-pub
  ok "Analysis clean"
  flutter test --no-pub
  ok "Tests passed"
fi

step "Ready"
cat <<'NEXT'
  flutter devices                     what you can run on
  flutter run -d <device> --no-pub    the app; the Simulator until signing is set up
  flutter test --no-pub               the suite that runs everywhere
  flutter analyze --no-pub            strict here -- unused imports are errors
  flutter run -d macos --no-pub       the Mac desktop build
  open ios/Runner.xcworkspace         the workspace, never the .xcodeproj
  open macos/Runner.xcworkspace       likewise for the Mac

  `--no-pub` skips an implicit `flutter pub get`. With the lockfile current
  that is a local revalidation worth about half a second, not a trip to
  GitHub. Drop it after anything that changes pubspec.yaml or a pin.

  This machine builds both halves of the product now: the phone, and the
  macOS desktop that owns the library. Two instances can talk to each other
  on one computer --

    flutter run -d macos --no-pub \
      --dart-define=MUSICSYNC_ROLE=mobile --dart-define=MUSICSYNC_INSTANCE=b

  -- which is how the sync protocol gets exercised without a second device.
  The macOS port is not finished; docs/macos-port-plan.md says what is done.
  AGENTS.md has what this machine costs to run hot and what to do instead, and
  BUILDING.md has the shipping targets in full.
NEXT
