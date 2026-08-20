# Linux Port Audit

Phase 1 of the Swayve Linux port. This document inventories every area of the client with
platform-specific behavior, before any Linux implementation work begins.

Buckets used throughout:

- **Already portable** — no OS assumption, works on Linux as-is.
- **Needs Linux implementation** — a real gap that needs new code.
- **Needs testing only** — plausibly portable, unverified on real Linux.
- **Potential blocker** — architecturally risky; needs a design decision before implementation starts.
- **Not relevant on Linux** — mobile-only or otherwise out of scope.

No `.github/` workflows exist in this repo (`swayve-client`) at all — CI is dispatched from the
separate `swayve-ci` repo. No `linux/` platform folder exists anywhere yet: not at the repo root,
not in `packages/sound_engine`, not in `packages/just_audio_fork`.

---

## 1. Audio / Sound Engine

`packages/sound_engine` is a federated plugin using method + event channels
(`dev.seanmusic.music_sync/sound`), consumed via `lib/core/audio/sound_bridge.dart`. It declares
`android`, `ios`, `windows` platforms — no `linux` entry. On Windows and Android it doesn't just
add DSP, it **owns playback outright** (WinRT `AudioGraph` on Windows, a vendored ExoPlayer fork on
Android) because neither platform's stock player exposes an effect tap. On iOS it only taps
`AVPlayerItem`; stock `just_audio` still plays audio there.

| Item | Bucket | Notes |
|---|---|---|
| `lib/core/audio/dsp_chain.dart`, `equalizer.dart`, `sync_profile.dart`, `audio_quality.dart` | Already portable | Pure Dart filter/coefficient math, the canonical spec native runners must match. |
| `lib/core/audio/output_route.dart`, `sound_bridge.dart` | Already portable | `sound_bridge.dart` already treats `MissingPluginException` as valid — exactly what a Linux no-op/stub needs. |
| `test/dsp_chain_test.dart`, `sound_engine_test.dart`, `sound_tuner_test.dart` | Needs testing only | Pure math / stubbed-bridge tests; already platform-agnostic, just need to be run on Linux. |
| `packages/sound_engine/linux/` (missing) | Needs Linux implementation | No native Linux implementation of the 5-method contract (`probe`, `setEnabled`, `setChain`, `matchSampleRate`, `currentRoute` + route-change events) exists. Package doc comment recommends checking for a `just_audio_linux` (GStreamer) tap seam first (cheap, iOS-style) before vendoring a full player (expensive, Windows/Android-style). |
| `packages/sound_engine/windows/dsp_chain.cpp/h` | Needs Linux implementation | Self-contained coefficient-running C++, no Win32 dependency — directly portable as a reference for a Linux DSP runner. |
| `just_audio_fork` (no `linux/`, pubspec platforms only `android/ios/macos/web`) | Potential blocker | Whatever plays audio on Linux (stock GStreamer-based `just_audio_linux`, or a vendored player) is undecided. This decision gates the DSP/crossfade work. |
| `packages/sound_engine/windows/audio_graph_player.cpp` (891 lines, WinRT `AudioGraph`, STA-threaded) | Potential blocker | Not portable at all — a Linux equivalent (GStreamer/PipeWire) is a ground-up rewrite, not a port. Largest and most novel native file in the plugin. |
| Crossfade mechanism | Potential blocker | Implemented differently per platform (owned `AudioGraph` mix on Windows, second untreated `ExoPlayer` on Android, forked `AVPlayer` on iOS). Design is downstream of the Linux playback-backend choice. |
| ALSA/PulseAudio/PipeWire/DirectSound/WASAPI usage | Needs Linux implementation | None found anywhere — Linux audio backend selection is fully unstarted. |

**Extensibility verdict:** the plugin's own doc comment says "adding a platform is adding a folder
and a pubspec entry." The 5-method channel contract is narrow and needs no restructuring. The real
work is entirely in the playback-ownership decision (tap vs. vendored player), not plugin
architecture.

---

## 2. Filesystem / Database / Paths

| Item | Bucket | Notes |
|---|---|---|
| `lib/core/database/app_database.dart` | Already portable | Takes a plain path string, pure SQL schema/migrations. |
| `lib/core/services/app_paths.dart` | Already portable | Built entirely on `path_provider`'s `getApplicationSupportDirectory()` + `package:path` joins. `path_provider_linux` resolves transitively and already follows XDG conventions — no explicit pubspec entry needed. |
| `lib/desktop/watcher/folder_watcher.dart` | Needs testing only | Uses `package:watcher`'s `DirectoryWatcher`, which uses inotify on Linux via `dart:io`. Event coalescing, symlink handling, and `fs.inotify.max_user_watches` exhaustion on large libraries need real-world verification. |
| `lib/desktop/intake/music_finder.dart` `_buildRoots()` (lines 208-271) | Potential blocker | Deeply Windows-specific: resolves known folders only via `USERPROFILE`/OneDrive env vars, enumerates drive letters `C:`–`Z:`, and skip-lists Windows system folder names. Needs a from-scratch Linux sweep strategy (`$HOME`, XDG user-dirs `~/Music`, `/media/$USER/*`, `/mnt/*`). |
| `lib/desktop/intake/vault_layout.dart` | Already portable | Filename sanitization enforces Windows' *stricter* rules as a superset — always valid on Linux too, just needlessly conservative there. |
| `lib/desktop/cleanup/cleanup_service.dart` | Already portable | Paths via `package:path`; symlink resolution already accounts for non-Windows behavior. |
| `lib/desktop/relay/relay_manager.dart:310` (`_cloudflaredHome`) | Needs Linux implementation | Hardcodes `USERPROFILE` only, no `HOME` fallback. Small, bounded fix. |
| `lib/features/setup/setup_controller.dart:482` | Already portable | Already falls back `USERPROFILE ?? HOME ?? '.'`. |
| `lib/desktop/intake/intake_service.dart:1573` (case-folding), `:1805` (`freeSpaceOn`) | Already portable / Needs testing only | Case-folding correctly gated to Windows only. `freeSpaceOn` already has a POSIX `df -Pk` branch, needs verification against unusual Linux mount layouts. |
| `lib/desktop/transcode/encoder.dart:118-141` | Needs testing only | ffmpeg exe-name lookup already branches correctly; candidate 2 hardcodes a `windows/vendor/ffmpeg/` path with no Linux equivalent yet, falls through to PATH lookup. |
| `lib/core/plugins/plugin_host_context.dart`, `plugin_bundle.dart` | Already portable | Already have explicit `Platform.isLinux → SwayvePlatform.linux` branches. |

**Summary:** core storage is clean and XDG-ready. The one real blocker is `MusicFinder`'s
Windows-only discovery heuristics.

---

## 3. Networking / Discovery / Pairing / LAN Sync / Relay

| Item | Bucket | Notes |
|---|---|---|
| `lib/core/networking/` (discovery.dart, network_info.dart, protocol.dart, subnet_scanner.dart) | Already portable | Pure `dart:io` (`RawDatagramSocket`, `HttpClient`, `NetworkInterface`). UDP broadcast discovery is deliberately used instead of mDNS/Bonjour specifically so it "behaves identically on every platform." Subnet scanner exists as an iOS-broadcast-restriction fallback. |
| Same, firewall/broadcast behavior | Needs testing only | UDP broadcast semantics and default firewall posture (ufw/firewalld) differ across Linux distros — needs validation on a real network, no code change expected. |
| `lib/desktop/server/library_server.dart`, `pairing_manager.dart`, `invite_manager.dart` | Already portable | Built on `shelf`/`shelf_router`, binds `InternetAddress.anyIPv4`, no `Platform.is*` checks anywhere. `test/invite_test.dart` exercises this end-to-end over a real socket already. |
| QR pairing (`qr_flutter` render, `mobile_scanner` scan) | Already portable / Not relevant | `qr_flutter` (display, desktop-relevant) is pure-Dart and portable. `mobile_scanner` (camera scan) is mobile-only, not a desktop/Linux concern. |
| `lib/desktop/relay/cloudflared_binary.dart` | Needs Linux implementation | Hardcodes `cloudflared.exe` and a `windows\vendor\cloudflared\` path with zero `Platform.is*` branching. |
| `tool/fetch_cloudflared.ps1` + `tool/cloudflared.lock.json` | Needs Linux implementation | Fetches only `cloudflared-windows-amd64.exe`, pinned by tag (SHA256 currently empty/unpinned even for Windows). Cloudflare publishes `cloudflared-linux-amd64`/`arm64` through the identical GitHub Releases mechanism — this is a same-format lockfile addition, not new tooling design. `lib/desktop/transcode/encoder.dart`'s `Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg'` pattern is a direct precedent to copy for `cloudflared_binary.dart`. |

**Summary:** the sync/discovery/pairing stack is essentially Linux-ready as shipped. The relay is the
one concrete, bounded gap.

---

## 4. Plugin System

| Item | Bucket | Notes |
|---|---|---|
| Plugin runtime (`lib/core/plugins/plugin_manager.dart`, `compiled_plugins.dart`) | Already portable | `runtime: compiled` plugins — the only kind actually instantiable today — are plain Dart code linked in at build time via `swayve_plugin_registry`. No FFI, no isolates, no dynamic loading exists in this codebase (`runtime: bundled` is a schema concept with no loader implementation yet). |
| SDK contracts (`swayve-plugins/lib`, `schema/swayve-plugin.schema.json`) | Already portable | Pure JSON Schema + Dart validation. `linux` is already listed in the `platforms` enum alongside android/ios/windows/macos. |
| `swayve-plugins/tools` (package/validate/verify) | Already portable | Thin Dart CLI wrappers, no shell/PowerShell scripts. |
| Plugin storage/permissions (`plugin_host_context.dart`) | Already portable | Storage resolves through the same `AppPaths`/`path_provider` logic as the rest of the app; permission enforcement is pure Dart. |
| Webview (`webview_flutter` + Android/WKWebView backends only) | Not relevant on Linux | Used in `video_view.dart` (embedded video) and `in_app_browser.dart` (explicitly "Android only" per its own doc comment) — both already gated to mobile only. The plugin SDK's `webView.presentForResult` (external-login) is **already stubbed** as `_UnsupportedWebViewController`, throwing on every platform including Windows/macOS desktop today. Nothing works on desktop currently, so Linux isn't uniquely behind. |
| Future desktop webview support | Potential blocker | Only relevant *if* the team later decides to add desktop webview (e.g. for plugin OAuth login). `webview_flutter` has no official Linux backend; community alternatives (`webview_cef`) are comparatively immature. Forward-looking, not a current regression. |
| Plugin failure isolation | Needs testing only | Architecturally platform-agnostic (pure Dart), but not explicitly tested per-platform. |

**Summary:** the plugin system is the most Linux-ready subsystem in the app — it was apparently
designed with Linux as a target from the start.

---

## 5. Desktop UX / Window Chrome / Tray / Notifications / Media Controls

| Item | Bucket | Notes |
|---|---|---|
| `lib/desktop/desktop_controller.dart` | Already portable | Zero `Platform.is*` branches; uses `file_selector`'s `getDirectoryPath()`. |
| `windows/runner/*` (main.cpp, win32_window.cpp, flutter_window.cpp) | Done (Phase 4) | Standard Win32 shell: native title bar, `WM_GETMINMAXINFO` min-size floor (640x520), DPI scaling. `linux/runner/my_application.cc` now matches: title "Swayve", default size 1360x840, and a 640x520 floor via `gtk_widget_set_size_request`. HiDPI/multi-monitor scaling needed no runner code — GTK/GDK already rescale per-monitor using the compositor's own integer scale factor, unlike Win32's manual `WM_DPICHANGED` handling. |
| Dark-mode/Mica/DWM chrome (`window_frame.dart`, `WindowFrame`) | Not relevant on Linux | Already gated to `TargetPlatform.windows` only; safely no-ops elsewhere, nothing to replicate (GTK theming is a different model entirely). |
| Keyboard shortcuts (`desktop_shell.dart`, `sound_tuner_screen.dart`) | Already portable | Flutter's `Shortcuts`/`Actions`/`CallbackShortcuts` framework widgets, no native key hooks. |
| Tray icon | Not relevant on Linux | No `system_tray`/`tray_manager` package exists; there is no tray feature on Windows today to port. |
| Notifications | Not relevant on Linux | No notification package (`local_notifier` etc.) in pubspec; `just_audio_background` is explicitly gated to mobile only, with a comment stating desktop has no implementation. |
| Media controls / SMTC / lock-screen integration | Not relevant on Linux | Confirmed absent on Windows too — no `SystemMediaTransportControls` anywhere. An MPRIS implementation would be new scope for all desktop platforms, not Linux-specific catch-up. |
| Drag and drop | Not relevant on Linux | No `desktop_drop` package or `DropTarget` usage anywhere — feature doesn't exist yet on any platform. |
| File pickers (`file_selector`) | Needs testing only | `file_selector_linux` already resolves in `pubspec.lock`; GTK dialog behavior (e.g. `confirmButtonText` support) is unverified in this app. |

**Summary:** no real blockers. Most "expected" desktop integrations (tray, notifications,
media-session, drag-and-drop) simply don't exist yet on any desktop platform, so Linux needs no
porting there — only a conscious decision if/when those features are built. The one concrete item is
the native window min-size/DPI floor.

---

## 6. Build Scripts / FFmpeg / Existing CI

| Item | Bucket | Notes |
|---|---|---|
| CI | Needs Linux implementation | No `.github/` in this repo at all; IPA/APK builds are dispatched from the separate `swayve-ci` repo (`gh workflow run "Build iOS IPA" --repo dazacode/swayve-ci -f ref=main`; also a `build-android.yml`). A `build-linux.yml` needs to be added there from scratch — see Phase 9 plan. |
| `tool/fetch_ffmpeg.ps1` + `tool/ffmpeg.lock.json` | Done, Phase 6 | `tool/fetch_ffmpeg.sh` fetches the `linux64-lgpl` autobuild from the same BtbN release tag as the Windows entry; `ffmpeg.lock.json` is now keyed by platform (`windows`/`linux`) with both entries pinned by checksum. Vendoring is opt-in — see the FFmpeg bundling decision row below. |
| `tool/fetch_cloudflared.ps1` + `tool/cloudflared.lock.json` | Needs Linux implementation | See §3. `sha256` is currently empty even for the Windows entry — worth pinning while adding the Linux entry. |
| `tool/make_icons.ps1` | Not relevant on Linux | Dev-convenience only, depends on Edge/Chrome + ImageMagick on Windows; no Linux icon target needed at this stage. |
| `tool/make_test_music.ps1` | Needs Linux implementation (low priority) | Pure wrapper around the `ffmpeg` CLI; trivially portable to bash, useful for Linux dev/test but not build-critical. |
| `tool/screenshot.ps1`, `tool/ui_automation.ps1` | Not relevant on Linux | Raw Win32 P/Invoke for dev QA; a Linux equivalent (`grim`/`scrot`, X11/Wayland automation) would be a different tool, not a port, and isn't required for the beta. |
| `tool/make_launch_sound.dart` | Already portable | Pure Dart, writes bytes directly. |
| `lib/desktop/transcode/transcode_service.dart` | Already portable | Pure `Process.start`/`Process.run` invocation, no OS-specific logic beyond the exe name (already handled in `encoder.dart`). |
| FFmpeg bundling decision | Decided, Phase 6 | `encoder.dart`'s `_candidates()` now checks an override path, a path beside the executable, `linux/vendor/ffmpeg/ffmpeg` inside the checkout, then bare PATH lookup — same shape as Windows. **The default for Linux is system `ffmpeg` via PATH**; nothing bundles it into `flutter build linux`'s output. A vendored `linux/vendor/ffmpeg/` populated by `tool/fetch_ffmpeg.sh` is supported and checksum-pinned, but remains optional future work (a CMake install step to copy it beside the built binary, matching `windows/CMakeLists.txt`, has not been added) — not required for private beta, since the app already treats "no encoder found" as a supported state and falls back to sending original files. |
| `windows/vendor` (ffmpeg, cloudflared) | Not relevant on Linux (as bundled binaries) | Both are bundled binaries, not system libraries — no apt/dnf/pacman documentation needed for these two specifically, the Linux answer is "bundle a linux-x64 static build the same way," per above. |
| `sqlite3` native-assets build (per `BUILDING.md`) | Potential blocker | Compiled from source via Dart native-assets hooks, requiring a C++ toolchain. On Linux this needs `build-essential`/`gcc` documented as a system dependency for both dev machines and CI/packaging — genuinely new documentation, not vendoring. |
| `pubspec.yaml` SDK constraints | Already portable | `sdk: ^3.12.2`, Flutter 3.44.6 pinned for iOS CI. No version constraint blocks `flutter config --enable-linux-desktop` (stable since Flutter 3.x). |
| `fluent_ui` dependency | Not relevant on Linux (resolved, Phase 4) | Turned out to be a non-issue on inspection: `lib/app/theme/platform.dart`'s `AppPlatform.conventions` already switches on `Platform.isWindows`/`isIOS`/`isMacOS` and falls through to `UiConventions.material` for everything else, including Linux, with zero code changes needed. `fluent_ui` itself is pure Dart (no native plugin), so it's not a build blocker either — it's just dead weight on Linux's dependency tree, not active code. The app is built on `MaterialApp` throughout (`fluent_ui`/`cupertino_ui` are used as adaptive per-widget "look" only, never as an alternate `FluentApp` shell), so there was never a structural risk here. |

---

## Cross-Cutting Summary

**Real blockers requiring a design decision before implementation:**

1. **Linux audio backend — decided.** See `docs/linux-audio.md`: Swayve will vendor a GStreamer-based
   player in `packages/sound_engine/linux/` (own-the-player pattern, like Windows/Android), not tap
   into `just_audio`'s Linux backend (which is community-maintained, has no DSP injection hook, and
   doesn't bundle libmpv on Linux). This unblocks Phase 3 implementation.
2. ~~`fluent_ui` usage~~ — resolved on inspection during Phase 4, see §5. Already falls through to
   Material on Linux with no code changes needed.
3. **`sqlite3` native-assets build** needs a documented Linux toolchain dependency
   (`build-essential`), affecting both WSL dev setup (Phase 2) and CI/packaging (Phase 9).

**Bounded, well-understood gaps (no design decision needed, just implementation):**

- `MusicFinder`'s Windows-only folder discovery heuristics (drive letters, `USERPROFILE`-only env
  lookups) — needs a Linux-native sweep strategy.
- Cloudflared relay: hardcoded `.exe` name/path, `USERPROFILE`-only home dir, Windows-only fetch
  script/lockfile — Linux binaries exist upstream through the identical mechanism.
- ~~FFmpeg~~ — resolved, Phase 6. See §6: system `ffmpeg` on PATH by default, `tool/fetch_ffmpeg.sh` +
  a keyed `ffmpeg.lock.json` entry for whoever wants the optional vendored copy.
- Native window min-size/DPI floor in the Win32 runner — needs a GTK equivalent once
  `linux/runner` is scaffolded.
- No CI exists in this repo; a Linux build workflow needs to be added to `swayve-ci` from scratch.

**Encouraging findings:**

- Core storage (database, `AppPaths`), networking/discovery/pairing/LAN sync, and the entire plugin
  runtime are already effectively platform-agnostic and Linux-ready as shipped. The plugin SDK
  already lists `linux` as a first-class platform in its schema.
- Several features one might expect to need porting (tray icon, OS notifications, media-session/lock
  screen integration, drag-and-drop) don't exist on **any** desktop platform yet, Windows included —
  so there's nothing Linux-specific to catch up on there, only a product decision if/when those
  features get built at all.
- The DSP math itself (`lib/core/audio/dsp_chain.dart` and friends) is pure Dart and already the
  single source of truth all native runners implement against — a Linux runner has a precise spec
  to match, including a directly portable C++ reference (`packages/sound_engine/windows/dsp_chain.cpp`)
  with no Win32 dependency.

## Suggested Next Step

Per the execution order, Phase 2 (WSL2/WSLg development setup) can proceed now — it only needs
`flutter config --enable-linux-desktop` to scaffold a `linux/` platform folder, which will surface
the `fluent_ui` and `sqlite3` toolchain questions concretely. The Linux audio backend decision
(item 1 above) should be made before Phase 3 begins, ideally informed by what a scaffolded
`just_audio_linux` actually exposes.
