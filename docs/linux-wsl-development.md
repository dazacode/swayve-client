# Linux Development via WSL2/WSLg

Phase 2 of the Linux port. This is a **development convenience workflow**, not proof that Swayve
works correctly on native Linux — see "What WSL does and doesn't validate" at the end. Everything
below was actually run against this machine's WSL2 Ubuntu instance and the real Swayve repo, not
assumed from documentation.

## Prerequisites

- Windows 11 (or Windows 10 with WSLg backported) with WSL2 installed and a distro set up. This
  guide targets **Ubuntu 24.04 LTS** (Tier 1 target), verified via `wsl.exe -l -v`.
- WSLg (GUI + audio passthrough) ships built in on current WSL2 — no separate install step should be
  needed. Verify with the checks below before assuming it's missing.

## 1. Install Flutter *inside* WSL — do not reuse a Windows-mounted SDK

**Do not** point `PATH` at a Flutter SDK checked out on the Windows side and accessed via `/mnt/c/...`.
This was tested directly: running `/mnt/c/Users/<you>/flutter/bin/flutter --version` from inside WSL
Ubuntu fails immediately with:

```
/mnt/c/Users/<you>/flutter/bin/internal/shared.sh: line 5: $'\r': command not found
```

That's a CRLF line-ending failure — the SDK's shell scripts were checked out with Windows line
endings (typically via `core.autocrlf`), which breaks under `bash` on Linux. Even if you work around
that, running Flutter's tooling off a DrvFs (`/mnt/c`) mount is also meaningfully slower than the
native Linux filesystem for anything that touches many small files (which `flutter` does constantly).

Install a separate, native-Linux Flutter SDK instead:

```bash
mkdir -p ~/development
git clone --branch stable --depth 1 https://github.com/flutter/flutter.git ~/development/flutter
export PATH="$HOME/development/flutter/bin:$PATH"   # add this line to ~/.bashrc
flutter --version
flutter config --enable-linux-desktop
```

Verified output on this machine:

```
Flutter 3.47.0 • channel stable • https://github.com/flutter/flutter.git
Framework • revision 4cf2416426
Engine • hash 59d54a2b2896a6bbf356c94b7fac7b9e235bdacd
Tools • Dart 3.13.0 • DevTools 2.60.0
```

This matched the Flutter version already installed on the Windows host exactly (same revision) — if
yours differs, see the "Keeping Flutter versions aligned" note under Clean Builds below, since a
version/build mismatch between your Windows and WSL Flutter installs is a real source of dependency
drift (verified below, not theoretical).

## 2. Linux desktop build dependencies

`flutter doctor -v` will report a `Linux toolchain` failure until these are installed. Confirmed
missing on a fresh Ubuntu 24.04 WSL instance, confirmed fixed after installing:

```bash
sudo apt update && sudo apt install -y \
  clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev \
  build-essential \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-pulseaudio
```

- `clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev` — Flutter's own
  required Linux desktop toolchain (this is exactly what `flutter doctor -v` names as missing/needed).
- `build-essential` — needed for `sqlite3`'s Dart native-assets build (a C++ toolchain requirement
  flagged as a potential blocker in `docs/linux-port-audit.md`, §6).
- The `gstreamer1.0-*` / `libgstreamer*-dev` packages — needed for the vendored GStreamer Linux audio
  backend decided in `docs/linux-audio.md`. Not required to get `flutter build linux` to succeed
  today (that plugin has no Linux implementation yet at all), but required once Phase 3 audio work
  starts.

After installing, `flutter doctor -v` shows:

```
[✓] Linux toolchain - develop for Linux desktop
    • Ubuntu clang version 18.1.3 (1ubuntu1)
    • cmake version 3.28.3
    • ninja version 1.11.1
    • pkg-config version 1.8.1
    ! Unable to access driver information using 'eglinfo'.
      It is likely available from your distribution (e.g.: apt install mesa-utils)
```

The `eglinfo` warning is optional (`sudo apt install mesa-utils`) — useful for diagnosing GPU/driver
issues later, not required to build or run.

Ignore `Android toolchain` / `Chrome` doctor failures — irrelevant to this port.

## 3. Verifying GUI support (WSLg)

Before assuming WSLg works, check:

```bash
echo "DISPLAY=$DISPLAY WAYLAND_DISPLAY=$WAYLAND_DISPLAY XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR"
ls -la /mnt/wslg
```

Expected on a working WSLg setup (verified on this machine):

```
DISPLAY=:0 WAYLAND_DISPLAY=wayland-0 XDG_RUNTIME_DIR=/run/user/1000/
```

`/mnt/wslg` should contain `.X11-unix` and a `PulseAudioRDPSink` socket. If `DISPLAY`/
`WAYLAND_DISPLAY` are empty, WSLg isn't active — update WSL (`wsl --update` from PowerShell) before
proceeding; a from-scratch WSLg install is out of scope here since it's already functional by default
on current WSL2/Windows 11.

`flutter doctor -v` should list a `Connected device` entry for `Linux (desktop)` once the toolchain
is installed — this appeared automatically, no extra device configuration needed:

```
[✓] Connected device (1 available)
    • Linux (desktop) • linux • linux-x64 • Ubuntu 24.04.3 LTS 6.6.87.2-microsoft-standard-WSL2
```

## 4. Running Swayve

### Scaffolding the linux/ platform (one-time, already done in this repo as of this doc)

```bash
cd /path/to/personalmusicsync
flutter create --platforms=linux --project-name music_sync .
```

**Two gotchas found running this for real, both worth checking for on any future re-run:**

1. **`flutter create` regenerates `test/widget_test.dart`.** This is Flutter's generic
   counter-app smoke test template — it references a `MyApp` widget that doesn't reflect Swayve's
   actual app entry point and isn't part of the project's real test suite. Delete it after scaffolding.
2. **`flutter create` re-resolved and silently downgraded several transitive dependencies** in
   `pubspec.lock` (e.g. `vm_service` 15.2.0→15.3.0 reversed, `record_use` 1.1.0→0.6.0, `hooks`
   2.1.0→2.0.2, and others) — even though the WSL and Windows Flutter installs reported the identical
   version and revision. Plain `flutter pub get` (run separately, after reverting the lockfile) did
   **not** reproduce this drift — it left `pubspec.lock` untouched, matching the committed lockfile
   exactly. So: run `flutter create --platforms=linux .` once to generate the `linux/` folder, then
   immediately `git diff pubspec.lock` and `git checkout -- pubspec.lock` if it changed before doing
   anything else. Use plain `flutter pub get` for all normal dependency work — it's the one confirmed
   not to drift the lock silently. `.metadata` also had its `android`/`ios`/`windows` migration
   entries dropped by the regeneration — restore those manually alongside the new `linux` entry rather
   than accepting the file wholesale.

### Building and running

```bash
flutter pub get
flutter build linux --debug   # or: flutter run -d linux
```

**Verified: this actually builds.** `flutter build linux --debug` succeeds and produces
`build/linux/x64/debug/bundle/music_sync`. Per the project's own stated principle, **this alone
proves nothing** — `sound_engine` and `just_audio_fork` have no Linux native implementation yet, so
Flutter's plugin registration simply omits them from the Linux build rather than failing it.

**Verified: launching the built binary under WSLg.** Running the bundle directly
(`./build/linux/x64/debug/bundle/music_sync`) with `DISPLAY`/`WAYLAND_DISPLAY` set:

- GTK/EGL initialize (Impeller/OpenGLES render backend selected; benign `MESA: error: ZINK: failed to
  choose pdev` warnings are WSLg's virtualized GPU passthrough falling back to software rendering —
  not a real-Linux concern, see limitations below).
- The SQLite database opens successfully (`Library database opened`) — confirms `AppPaths`/
  `path_provider` Linux path resolution works at runtime, matching the audit's "already portable"
  finding for filesystem/database.
- Platform detection logs correctly: `role=desktop platform=linux`.
- Then, immediately: a **FATAL**-logged (per Swayve's own logger, not a hard process crash)
  `MissingPluginException` on `dev.seanmusic.music_sync/sound_route` — the `sound_engine` event
  channel. This is the predicted Phase 3 gap, but it's more specific than the audit's original
  finding: `sound_bridge.dart`'s graceful `MissingPluginException` handling covers method channel
  calls (`probe`, `setEnabled`, etc.) but **not** the `sound_route` event channel's `.listen()` call,
  which throws uncaught. Worth a one-line guard fix independent of the larger Linux audio backend
  work, since it currently logs as FATAL on every desktop-Linux launch.

## 5. Accessing Windows music folders from WSL

Windows drives are mounted under `/mnt/<drive-letter>/`. For testing library intake/folder-watching
against a real music collection without duplicating it:

```
/mnt/c/Users/<you>/Music
/mnt/d/Music                # if on a separate drive
```

Two things to know:

- These are DrvFs-mounted paths, not native Linux filesystem — folder-watching (inotify) reliability
  and performance across the 9p/DrvFs boundary should not be treated as representative of how
  `folder_watcher.dart` behaves against a real native-Linux path (`~/Music`, `/media/...`). Use a
  native-Linux-filesystem test folder to validate `folder_watcher.dart` itself; use `/mnt/c/...` only
  for convenience access to an existing Windows-side library for UI/library-scan testing.
- `MusicFinder`'s current sweep logic (`lib/desktop/intake/music_finder.dart`) is Windows-only (drive
  letters, `USERPROFILE`) per the audit — it won't discover anything meaningful on Linux, including
  under `/mnt/c`, until its Phase 5 Linux implementation lands. Folder selection via the picker
  (`file_selector`, already Linux-capable per `pubspec.lock`) works today regardless.

## 6. Networking caveats

Checked on this machine — **default WSL2 networking is NAT, not mirrored**:

```bash
ip -brief addr
# eth0  172.22.145.40/20   <- WSL-internal NAT subnet, not the physical LAN
```

No `.wslconfig` was present enabling mirrored networking mode. This matters directly for Swayve's LAN
pairing/discovery (`lib/core/networking/discovery.dart`'s UDP broadcast): **a desktop role running
inside WSL under default NAT networking will not be visible to real phones/devices on the physical
LAN**, because its broadcast traffic stays inside the WSL virtual subnet. Two options if LAN
pairing needs to be exercised from WSL:

- Enable Windows 11's WSL2 mirrored networking mode (`[wsl2]` `networkingMode=mirrored` in
  `%UserProfile%\.wslconfig`, then `wsl --shutdown` to restart). Not yet enabled or tested on this
  machine — treat as unverified if adopted.
- Simpler and more representative: test LAN pairing on a real native Linux machine instead of WSL, per
  the "Important WSL Rule" below. This is exactly the kind of behavior WSL should not be trusted for.

## 7. Development limitations (what WSL is *for*)

Per the master plan's own rule, restated here because the launch test above concretely demonstrates
both sides of it:

**Use WSL to validate:** UI, layout, routing, database behavior (confirmed working above), basic
filesystem logic, plugin architecture, library scanning, general Flutter desktop behavior, and the
build/toolchain loop itself.

**Do NOT consider validated from WSL alone:** PipeWire/PulseAudio behavior, real audio output
switching, Bluetooth audio, USB DACs, hardware volume, desktop environment integration (WSLg is not
GNOME/KDE/XFCE), real package installation (`.deb`/`.rpm`/AppImage), real distro dependency
resolution, or native window-system quirks. Real Linux systems and CI must cover those (Phases 3, 8,
9, 11).

## 8. Audio limitations (WSLg specifically)

Confirmed on this machine: WSLg's audio path is a virtualized RDP-based sink
(`/mnt/wslg/PulseAudioRDPSink`), and `pactl`/`pulseaudio-utils` aren't installed by default. This is
not real ALSA/PipeWire/PulseAudio hardware — it's a remote-desktop audio redirection layer. Do not
use WSLg to validate anything about the Phase 3 GStreamer audio backend beyond "does the process not
crash when it tries to open an audio device." Real output-device detection, sample-rate reporting,
device-change detection, and the Bluetooth/USB/HDMI compatibility matrix all require real Linux
hardware (Phase 11).

## 9. Debugging

- `flutter run -d linux` gives the normal hot-reload dev loop under WSLg's real GTK window.
- VS Code's Remote - WSL extension lets you open the repo (native-Linux-filesystem clone recommended,
  see below) directly inside the WSL context, with full debugging/breakpoint support against the
  `linux-x64` target.
- The Dart VM service / DevTools URL is printed on launch (confirmed above:
  `http://127.0.0.1:39445/...`) and is reachable from the Windows host browser without extra port
  forwarding — WSL2 loopback forwarding handles this automatically.
- `flutter logs` and the app's own structured logger (visible in the launch test above — timestamped,
  leveled, tagged by subsystem) are the fastest way to see native-channel failures like the
  `sound_route` one found above.

### Driving the real UI without a human at the keyboard

Verified end-to-end on this machine (used to confirm real playback works, not just the native layer
underneath it — see `docs/linux-audio.md`):

```bash
sudo apt install -y xdotool imagemagick
```

- Launch the built bundle with `GDK_BACKEND=x11` forced (WSLg prefers Wayland by default when both are
  available, and `xdotool`/`import` are X11-only tools; forcing X11 avoids any question of whether they
  can see a Wayland-native window).
- `xdotool search --name "Swayve"` finds the window id once it's up.
- `import -window <id> screenshot.png` captures it — far more reliable than `import -window root` on a
  multi-window desktop, and works whether or not the window has real GPU-accelerated rendering (WSLg's
  software fallback, see the audio/limitations sections, doesn't affect screenshot capture at all).
- `xdotool mousemove --window <id> X Y click 1` clicks at a coordinate within the window's own space —
  the screenshot is the only reliable way to find the right X/Y, there's no accessibility-tree query
  available here.
- Two dev-only test helpers make this useful without a real paired library: `test/dev_seed_folder.dart`
  points a desktop instance's database at a real folder (bypassing the folder-picker UI), and
  `test/dev_inspect_library.dart` (new) reports what actually ended up in the database — settings and
  scanned track count — without needing a `sqlite3` CLI (not installed by default in a minimal WSL
  Ubuntu image either).

## 10. Clean builds

- `flutter clean` before a clean-build validation pass, same as any other platform.
- **Keeping Flutter versions aligned across Windows and WSL matters.** Even with matching version
  strings, `flutter create`'s regeneration path was observed to re-resolve several transitive
  dependencies differently than the committed lockfile (see gotcha #2 above) — periodically confirm
  `flutter --version` output matches between the two environments, and always diff `pubspec.lock`
  after any command that isn't a plain `flutter pub get`.
- Prefer developing against a native-Linux-filesystem clone of the repo (`~/dev/personalmusicsync`,
  `git clone` from inside WSL) rather than working directly against the `/mnt/c/...`-mounted Windows
  checkout for anything beyond quick validation — build times and file-watching are both meaningfully
  slower across the DrvFs boundary. This document's verification was run against the `/mnt/c` checkout
  for convenience/speed of validation; day-to-day development should use a native clone.

## Summary of verified state as of this doc

- Native Flutter 3.47.0 + Linux toolchain: working.
- WSLg GUI: working out of the box.
- `flutter build linux`: succeeds (expected — proves nothing about audio, per above).
- App launch: reaches a real GTK window, database opens, platform detection correct.
- Confirmed gap: `sound_route` event channel throws uncaught `MissingPluginException`, logged FATAL —
  narrower and more specific than the audit's general "no Linux audio implementation" finding.
- Confirmed gap: default WSL2 NAT networking hides the app from the physical LAN — real LAN pairing
  testing needs mirrored networking mode or (preferred) a real Linux machine.
