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

Now that there is a Mac, a local `flutter build ipa` is the faster loop; CI
remains how a release artifact is produced and where releases are published, as
the in-app updater reads that repository.
