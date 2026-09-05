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
| macOS desktop | **Does not exist.** There is no `macos/` runner in this repo |

That last row matters more than it looks. Swayve is two roles — a desktop that
owns the library and a phone that carries a copy of it — and the desktop half
has no macOS build. `flutter run -d macos` is not a command that works here, and
adding a macOS runner is a project decision, not a setup step. On this machine
you are working on the phone half, plus everything platform-independent: the
scanner, the database, the plugins, the sync protocol, the design system.

`flutter test` runs all of it regardless of platform, which is why it is the
first thing to reach for.

## The commands

```bash
flutter analyze          # must be clean — see below
flutter test             # unit and widget tests
flutter test test/some_test.dart -r expanded    # one file, verbose
flutter run -d <device>  # a simulator, or a paired iPhone
open ios/Runner.xcworkspace   # the workspace, never the .xcodeproj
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

Measured on this tree, on a warm cache:

| Command | What it costs |
|---|---|
| `flutter analyze` | ~2.5 minutes, most of the machine — 131k lines in `lib/`, 44k in `test/` |
| `flutter test` | 149 files, `cores / 2` test VMs at once by default |
| `flutter run -d <device>` | one JIT VM — cheap to keep alive, expensive to restart |
| `flutter build ipa` | minutes of every core; nothing is reused between runs |
| `flutter clean` | free in itself, and then a full rebuild of sixteen plugin pods |

Four things follow from that.

**Do not build an IPA to find out whether something works.** `flutter build
ipa` AOT-compiles the whole app to arm64 and then archives Runner, SyncActivity
and every plugin pod in Release — whole-module, `-O`, dSYMs — with no
incremental reuse between runs. It is the hottest command in this repository
and it answers a question `flutter run` answers in seconds. When you do need
the artifact, the macOS runner is free:

```bash
gh workflow run "Build iOS IPA" --repo dazacode/swayve-ci -f ref=codex-macos
```

**Prefer a paired iPhone to the Simulator.** The Simulator runs an iOS
userspace and renders it on this machine's CPU and GPU, on top of the app
itself. A paired phone does its own work; the Mac only compiles and pushes.
Same build, same Dart, and the thermal difference over an afternoon is large.

**Pass `--no-pub` in the inner loop.** `run`, `test`, `analyze` and `build apk`
each do an implicit `flutter pub get` first, which re-checks two pinned git
dependencies against GitHub every single time. After one resolve that is pure
repetition, so turn it off (`build ipa` has no such flag, which is one more
reason not to be running it):

```bash
flutter analyze --no-pub
flutter test --no-pub test/some_test.dart -r expanded
```

Drop the flag after anything that changes `pubspec.yaml` or a pin.

**Do not reach for `flutter clean`.** It is the reflex when something looks
stale, and here it throws away the Pods, the Dart kernel cache and Xcode's
incremental state together — the next build recompiles all sixteen plugin pods
from nothing. Delete the specific thing that is stale instead; `flutter clean`
is for when you already know the build directory is the problem.

The Xcode side has already been checked and there is nothing left to turn down:
Debug builds use `dwarf` rather than dSYMs, `ONLY_ACTIVE_ARCH = YES`,
`-Onone`, and no whole-module compilation, and `PreviewsEnabled` is off in the
workspace settings. The expensive configuration is Release, which is correct
for Release and is CI's job. The Pods' own build settings are deliberately left
alone: `ios/SyncActivity` is sensitive to what the Pods project injects, and a
blanket `post_install` hook is how the Live Activity ends up rendering blank.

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
serve the desktop half, so there is no macOS fetch script and nothing to fetch
here.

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

A Mac can now run `flutter build ipa` itself, and there are reasons to — an
artifact you need to unzip and look inside, a signing or entitlement question
that only shows up in an archive. Reaching for it to find out whether a change
works is a different matter: *The machine is fanless* above has why that is the
most expensive thing this machine can be asked to do. CI
also remains where releases are published, as the in-app updater reads that
repository.
