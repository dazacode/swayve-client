# Working on Swayve

Notes for an agent — Codex in particular — working in this repository on a Mac.
Read [README.md](README.md) for what the product is and
[BUILDING.md](BUILDING.md) for how each target is built. This file covers only
the things that are easy to get wrong here.

## The branch

This branch, `codex-macos`, is the Codex working line. Commit here; open a pull
request against `main` when something is ready. Do not push to `main` directly —
it is force-push protected, and it is also a long way behind: the live work sits
on feature branches like `plugin-radio-and-playlists`, which is where this
branch was cut from.

## Setting up a fresh clone

```bash
git clone -b codex-macos https://github.com/dazacode/swayve-client.git
cd swayve-client
tool/setup_macos.sh
```

The script is idempotent — run it again after a pull that changes `pubspec.yaml`
or adds an iOS plugin. It checks the toolchain, resolves packages, and generates
the iOS Pods that are not committed. It installs nothing behind your back; if
Xcode or CocoaPods is missing it says so and stops.

Flutter 3.47.1 on the stable channel, Dart 3.13.1. `pubspec.yaml` asks for Dart
`^3.12.2` and `.metadata` pins the revision the project was created against.

## What this machine can and cannot build

| Target | On a Mac |
|---|---|
| `.ipa` (iOS) | Yes — this is the only kind of machine that can |
| `.apk` (Android) | Yes |
| `.exe` (Windows) | No |
| AppImage / `.deb` / `.rpm` (Linux) | No |
| macOS desktop | Yes — there is a `macos/` runner, and it builds and runs |

That last row used to read "does not exist", and the change is recent enough to
be worth explaining. Swayve is two roles — a desktop that owns the library and a
phone that carries a copy of it — and until this branch the desktop half had no
macOS build at all. It has one now: `flutter run -d macos` works, the app
launches as Swayve.app, and macOS takes the **desktop** role, the same as
Windows and Linux. So this machine can now drive both halves of the product,
which is what makes a two-instance sync test possible on one computer:

```bash
flutter run -d macos --dart-define=MUSICSYNC_ROLE=mobile \
                     --dart-define=MUSICSYNC_INSTANCE=b
```

The port is not finished. `docs/macos-port-plan.md` is the plan and says what is
done and what is not; the short version is that the app runs and looks right,
`sound_engine` has no macOS half yet, and the Mac chrome — menu bar, media keys,
⌘ shortcuts — is still to come.

`flutter test` runs all of it regardless of platform, which is why it is the
first thing to reach for.

## The commands

```bash
flutter analyze          # must be clean — see below
flutter test             # unit and widget tests
flutter test test/some_test.dart -r expanded    # one file, verbose
flutter run -d <device>  # a simulator, or a paired iPhone
flutter run -d macos     # the Mac desktop build
open ios/Runner.xcworkspace     # the workspace, never the .xcodeproj
open macos/Runner.xcworkspace   # likewise for the Mac
```

`flutter analyze` is stricter here than in most Flutter projects, deliberately.
`analysis_options.yaml` turns on `strict-casts`, `strict-inference` and
`strict-raw-types`, because this app decodes a lot of untyped JSON — plugin
payloads, MusicBrainz, InnerTube — and an implicit downcast there becomes a
runtime failure a long way from the code that caused it. Unused imports, unused
locals and dead code are **errors**, not warnings. A branch that does not
analyse clean is not finished.

## The machine is fanless

A MacBook Air has no fan. It does not slow down under sustained load and then
recover — it slows down and stays there, because throttling is the only way it
has to shed heat. What matters here is therefore not how long any one command
takes but how much of the day is spent at full tilt, and the two are not the
same thing: the cheapest change you can make is to stop asking for work whose
answer you already have.

Measured on this machine — an M5 Air, four performance cores and six
efficiency cores — against a warm pub cache:

| Command | What it costs |
|---|---|
| `flutter analyze` | ~9 s cold, 2–7 s warm, about one core — 131k lines in `lib/`, 44k in `test/` |
| `flutter test` | 148 files, 1726 tests, ~46 s at roughly two cores; `cores / 2` VMs by default, so five here |
| `flutter run -d <device>` | one JIT VM — cheap to keep alive, expensive to restart |
| `flutter build ipa` | minutes of every core; nothing is reused between runs |
| `flutter build macos --release` | the same, for the Mac. `flutter run -d macos` answers most questions instead |
| `flutter clean` | ~4 s in itself, and then a full Dart and Xcode rebuild behind it |

Those first two numbers are the reason to measure rather than guess: the Dart
half of this repository is cheap. Analysis and the whole suite together cost
about a minute, and neither is worth avoiding or working around — an earlier
version of this section put analysis at two and a half minutes, which was a
Windows figure and wrong here by more than an order of magnitude. What is
expensive is everything that goes through Xcode, and that is where the care
belongs. Three things follow.

**Do not build an IPA to find out whether something works.** `flutter build
ipa` AOT-compiles the whole app to arm64 and then archives Runner, SyncActivity
and the plugin pods in Release — whole-module, `-O`, dSYMs — with no
incremental reuse between runs. It is the hottest command in this repository
and it answers a question `flutter run` answers in seconds. When you do need
the artifact, the macOS runner is free:

```bash
gh workflow run "Build iOS IPA" --repo dazacode/swayve-ci -f ref=<branch>
```

**A paired iPhone beats the Simulator, when there is one to pair.** The
Simulator runs an iOS userspace and renders it on this machine's CPU and GPU,
on top of the app itself; a paired phone does its own work and the Mac only
compiles and pushes. The catch is signing, and it is not a small one: there is
no `DEVELOPMENT_TEAM` in `ios/Runner.xcodeproj`, no signing identity in the
keychain and no provisioning profile installed, so as things stand a device
build stops at codesign and the Simulator is the only target that runs. Sort
the signing out before relying on this; do not assume it is already there.

**Do not reach for `flutter clean`.** It is the reflex when something looks
stale, and it throws away `build/`, `.dart_tool/` and `ios/Flutter/ephemeral/`
together — the Dart kernel cache, Xcode's incremental state, the generated
xcconfig and the resolved Swift packages — so the next build recompiles the app
and re-runs `pod install` from nothing. It does *not* delete `ios/Pods/`,
`ios/Podfile` or `ios/Podfile.lock`; those survive it. Delete the specific
thing that is stale instead; `flutter clean` is for when you already know the
build directory is the problem.

`--no-pub` appears in `tool/setup_macos.sh` and in the crib it prints, on
`run`, `test` and `analyze`. It is worth about half a second: with the lockfile
current and both plugin dependencies pinned to a commit, the implicit `flutter
pub get` revalidates locally and does not reach GitHub. Keep it, but it is
tidiness rather than heat. `build ipa` accepts it too.

```bash
flutter analyze --no-pub
flutter test --no-pub test/some_test.dart -r expanded
```

Drop the flag after anything that changes `pubspec.yaml` or a pin.

The Xcode side has been checked and most of it is already as low as it should
go: Debug builds use `dwarf` rather than dSYMs, `ONLY_ACTIVE_ARCH = YES`,
`-Onone`, and no whole-module compilation, and `PreviewsEnabled` is off in the
workspace settings. The expensive configuration is Release, which is correct
for Release and is CI's job. The Pods' own build settings are deliberately left
alone: `ios/SyncActivity` is sensitive to what the Pods project injects, and a
blanket `post_install` hook is how the Live Activity ends up rendering blank.

Two of the sixteen iOS plugins build as pods — `flutter_inappwebview_ios` and
the vendored `sound_engine`, neither of which ships a `Package.swift`. The rest
resolve through Swift Package Manager. `ios/Pods` is about half a megabyte, and
it is not where the build time goes.

## Things that are not in this repository, on purpose

**`swayve-plugins/`** — the plugin catalogue is a separate git repository
(`github.com/dazacode/swayve-plugins`). `pubspec.yaml` depends on it by `git`
with an exact `ref:` so that any checkout, CI runners included, resolves the
commit this app was last verified against. Clone it beside this repo only if you
need to edit both halves together; it is gitignored and must never be committed,
neither as files nor as a submodule. The app builds and runs with the folder
absent.

The two pins — `swayve_plugin_sdk` and `swayve_plugin_registry` — are separate
entries. Bump the one whose package actually changed, not both reflexively.

**`pubspec_overrides.yaml`** — a per-machine `path:` override used while both
repos are edited together. Gitignored, and it must stay that way: a lockfile
resolved against it points at a directory that exists on nobody else's disk.

**Vendored binaries** — ffmpeg and cloudflared are fetched by the scripts in
`tool/`, pinned by checksum in `tool/*.lock.json`, and never committed. Both
serve the desktop half, which now includes this machine.

`tool/fetch_cloudflared.sh` serves Linux and macOS both, picking the lock entry
and the vendor directory from `uname`; the Mac asset is a `.tgz` rather than a
bare executable, so there is one extraction step there and none on Linux.

ffmpeg has **no macOS fetch**, and that is deliberate rather than missing: the
lock pins BtbN autobuilds, and BtbN publishes win64 and linux64 only. There is
no Mac asset to point at. `brew install ffmpeg` and `encoder.dart` finds it on
PATH, which is exactly what Linux does today.

One thing to know before assuming a fetched binary is reachable: **nothing
copies either binary next to a built app except on Windows**, which has install
rules in `windows/CMakeLists.txt`. `linux/` has no vendor rule and neither does
`macos/Runner.xcodeproj`, so on those two the vendored copy is found only when
the app runs from a checkout. That gap predates the macOS port.

**`dist/`** and **`build/`** — build output. `dist/` is gitignored except for
release IPAs, which are added with `git add -f` when a release is cut.

## Where things live

```
lib/app/         the shell: composition root, router, splash, theme
lib/core/        scanner, database, networking, plugins, services, models
lib/features/    the app's screens, by feature
lib/design/      tokens and the design system (see docs/DESIGN_SYSTEM.md)
lib/desktop/     the desktop composition
lib/mobile/      the phone composition
packages/        first-party packages: sound_engine, just_audio_fork
ios/             Runner, RunnerTests, and SyncActivity (the Live Activity)
tool/            build, packaging and setup scripts
docs/            design system, brand, platform notes
```

`ios/SyncActivity` is a widget extension and is sensitive to build settings — it
must not inherit Flutter's linker flags, or the Live Activity renders blank. See
the comments in the Xcode project before touching its configuration.

## Commits

Commit messages here are prose, not conventional-commit prefixes: a sentence for
the subject, then paragraphs explaining what changed and why it was worth
changing. Look at `git log` for the register. Say what was verified and what was
not — the history is used as a record of what has actually been run on real
hardware.

Stage files by name. `git add -A` in this repository sweeps in the untracked
agent directories and any work in progress that happens to be open.

## CI

There is no `.github/` here. iOS builds run in a separate public repository so
that macOS runner minutes are free:

```bash
gh workflow run "Build iOS IPA" --repo dazacode/swayve-ci -f ref=<branch>
```

A Mac can in principle run `flutter build ipa` itself, and there are reasons to
— an artifact you need to unzip and look inside, a signing or entitlement
question that only shows up in an archive. Both need a signing identity this
machine does not currently have, so in practice CI still builds every IPA.
Reaching for a local build to find out whether a change works is a different
matter regardless: *The machine is fanless* above has why that is the most
expensive thing this machine can be asked to do. CI also remains where releases
are published, as the in-app updater reads that repository.
