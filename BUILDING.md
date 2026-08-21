# Building Swayve

Four targets, four levels of effort.

| Target | Where it can be built | Status |
|---|---|---|
| `.exe` (Windows) | Windows | Verified — built and run |
| AppImage / `.deb` / `.rpm` (Linux) | Linux (native or WSL2) | Built and packaged; playback validated end to end under WSLg, real hardware not yet confirmed |
| `.ipa` (iOS) | **macOS only** — use the GitHub Actions runner | Verified — built by CI, installed and run on a device |
| `.apk` (Android) | Windows / macOS / Linux | Built and run on an emulator; not yet on real hardware |

The IPA has been installed on a real iPhone and used: pairing, discovery and a
full 700-song transfer over the LAN all worked.

Commands below are shown in whichever shell that target actually builds in —
PowerShell for Windows, bash for Linux (including inside WSL2, which is a
development convenience covered in
[docs/linux-wsl-development.md](docs/linux-wsl-development.md) and is not a
substitute for testing on real Linux hardware).

---

## Windows — `.exe`

```powershell
cd C:\dev\personalmusicsync
./tool/fetch_ffmpeg.ps1        # once, after cloning
flutter build windows --release
```

### The ffmpeg step

The desktop converts lossless albums into something a phone has room for, and
ffmpeg is what does the converting. It is **fetched, not committed** — a 108 MB
binary does not belong in a git history — so a fresh clone has to run
`tool/fetch_ffmpeg.ps1` once.

Skipping it is allowed. The build succeeds either way; the app then reports
"Encoder: not available" in settings and sends phones original files, which is
what it did before quality profiles existed. It is a smaller product, not a
broken one.

What the script does:

1. Reads `tool/ffmpeg.lock.json` — the URL of a **dated, immutable** LGPL build
   from [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds/releases),
   plus its SHA-256
2. Downloads it, and refuses to continue if the checksum doesn't match
3. Puts `ffmpeg.exe` and its licence in `windows/vendor/ffmpeg/`

`windows/CMakeLists.txt` then copies both next to `music_sync.exe` at install
time. The pin is a *dated* tag rather than BtbN's rolling `latest` on purpose:
`latest` is republished nightly, so pinning it would mean the checksum stopped
matching within days and every build failed over a dependency nobody changed.

To move to a newer ffmpeg, put a new asset URL in the lock file, clear
`sha256`, and run `./tool/fetch_ffmpeg.ps1 -Force`. It records the new checksum
for everyone else.

**Licensing.** LGPL builds only — they carry ffmpeg's own AAC encoder and none
of the GPL-only components, so the binary can be redistributed alongside the
app provided its licence travels with it, which is why the script copies
`LICENSE-ffmpeg.txt` too. It is invoked as a separate process and never linked
into the app.

Output:

```
build\windows\x64\runner\Release\
├── music_sync.exe
├── flutter_windows.dll
├── ffmpeg.exe            (if it was fetched — converts music for phones)
├── LICENSE-ffmpeg.txt
├── *.dll                 (plugins)
└── data\                 (assets + the Dart runtime)
```

**Ship the whole `Release` folder**, not just the `.exe` — the app won't start
without the DLLs and `data\` beside it. Zip that folder to distribute it.

Requires Visual Studio 2022 Build Tools with the "Desktop development with C++"
workload. That's Flutter's standard Windows requirement, and this project also
compiles SQLite from source through Dart's native-assets hooks, so the C++
toolchain genuinely isn't optional.

---

## Linux — AppImage / `.deb` / `.rpm`

```bash
cd ~/dev/personalmusicsync           # a native-Linux filesystem clone — see the WSL note below
sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  liblzma-dev libstdc++-12-dev build-essential libsecret-1-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-pulseaudio
flutter config --enable-linux-desktop
flutter build linux --release
```

Fedora/Arch: swap the `apt install` line for `dnf install` / `pacman -S` with
the equivalent package names — GTK3 development headers, a C/C++ toolchain,
and the GStreamer 1.0 base/good plugin sets (`libsecret` is `libsecret-devel`
on Fedora, `libsecret` on Arch). Only the Ubuntu/Debian names have actually
been run and verified so far; see
[docs/linux-wsl-development.md](docs/linux-wsl-development.md).

`libsecret-1-dev` backs a plugin's credential storage (session cookies,
tokens) via the Secret Service API — GNOME Keyring, or KWallet's Secret
Service shim on KDE. It's a build-time header dependency only; at runtime, a
session with no keyring daemon running (headless, or a minimal window
manager with nothing providing Secret Service) simply fails that call, and
the app falls back to an unencrypted per-plugin file rather than refusing to
work.

Unlike Windows, ffmpeg is **not fetched by default** — Linux distributions
already package it, so `encoder.dart` looks for it on `PATH` first and just
works if it's installed (`sudo apt install ffmpeg`, or the equivalent). Run
`./tool/fetch_ffmpeg.sh` if you'd rather have Swayve carry its own pinned copy
the way Windows does; nothing installs it next to the built binary yet, so a
vendored copy is picked up when running from the checkout (`flutter run`) but
not from a packaged build. Skipping it entirely is fine either way — same
"Encoder: not available" fallback as Windows.

Output:

```
build/linux/x64/release/bundle/
├── music_sync              (the binary; packaging renames the launcher to `swayve`)
├── data/                   (assets + the Dart runtime)
└── lib/                    (bundled plugin .so files)
```

**This bundle alone is not what you distribute.** It has no app icon, no
`.desktop` entry, and depends on GStreamer/GTK already being on the target
system — which is exactly what packaging adds:

```bash
sudo apt install -y librsvg2-bin   # rsvg-convert, used to rasterise the app icon

./tool/package_linux_appimage.sh   # Swayve-<version>-x86_64.AppImage
./tool/package_linux_deb.sh        # swayve_<version>_amd64.deb   (needs dpkg-deb, fakeroot)
./tool/package_linux_rpm.sh        # swayve-<version>.x86_64.rpm  (needs rpmbuild)
```

All three read `linux_package_common.sh` for shared staging (icon rendering at
every size a desktop environment actually asks for, the freedesktop `.desktop`
entry, and the release bundle itself), then diverge on their format's own
rules:

- **AppImage** — the portable fallback. Bundles the whole release build into a
  self-contained `.AppDir`, run through `appimagetool`; nothing else installed
  system-wide, works on essentially any x86_64 distro that already has
  GTK/GStreamer (which the audit's Tier 1/2 targets do by default). Not signed
  or notarized by anything — it's a plain executable, `chmod +x` and run.
- **`.deb`** — installs the whole bundle under `/opt/swayve` (a self-contained
  Flutter/GTK tree doesn't fit `/usr/bin`+`/usr/lib` file-by-file the way a
  small package does), a `swayve` launcher on `PATH`, and declares
  `libgtk-3-0`, `libgstreamer1.0-0` and the base/good GStreamer plugin
  packages as dependencies rather than bundling them.
- **`.rpm`** — same shape, same dependency declarations, built via a generated
  spec file and `rpmbuild` rather than a from-source `%prep`/`%build` — it
  packages the release bundle that already exists.

All three read the version to package under from the built binary's own
`--version` output (`ensure_release_bundle` in `linux_package_common.sh`),
not from `pubspec.yaml` — the release workflow can override the version
per-build, and the packaged filename has to follow whatever version actually
got built.

### Developing via WSL2/WSLg

Building and running Swayve inside WSL2 works, and is covered in detail in
[docs/linux-wsl-development.md](docs/linux-wsl-development.md) — but it is a
**development convenience, not proof the app works on native Linux**. Three
things specifically not to trust from a WSL session alone:

- **Audio.** WSLg's audio path is a virtualised RDP sink, not real
  ALSA/PipeWire/PulseAudio hardware. It proves the GStreamer pipeline
  processes and reports on real audio data correctly; it says nothing about
  what actually reaches a speaker, a Bluetooth headset or a USB DAC.
- **LAN discovery.** Default WSL2 networking is NAT, not mirrored — a desktop
  role running inside WSL is invisible to real phones on the physical LAN
  unless mirrored networking is explicitly enabled. Real LAN pairing needs
  either that, or (more representative) a real Linux machine.
- **Packaging.** `.deb`/`.rpm` installation and real distro dependency
  resolution haven't been exercised from inside WSL at all — package there,
  test elsewhere.

Also install Flutter *inside* WSL rather than reusing a Windows-mounted SDK —
its shell scripts have CRLF line endings and fail immediately under `bash`,
and running any Flutter tooling off a `/mnt/c/...` DrvFs mount is meaningfully
slower than a native-Linux-filesystem clone for anything touching many small
files, which `flutter build` does constantly.

---

## iOS — `.ipa`

**You cannot build an IPA on Windows.** Apple's toolchain (Xcode, `xcodebuild`,
the iOS SDK) only runs on macOS. There is no flag, no cross-compiler, no
workaround — Flutter itself will refuse.

The way around it is to borrow a Mac. This repo does that with a **free GitHub
Actions macOS runner** — except the runner lives in a separate repository,
[`swayve-ci`](https://github.com/dazacode/swayve-ci), not here.

### Why a separate repo

This repo is private, and GitHub bills Actions minutes on private repos.
`swayve-ci` is public, where the same minutes are free — a macOS runner is the
most expensive kind there is. It checks this repo out with a token scoped to
read-only access here, builds exactly as described below, and uploads the
result as its own artifact. See `swayve-ci`'s README for the full mechanism.

### How it works

`build-ios.yml` in `swayve-ci`, run manually against this repo's `main` (or
any ref):

1. Checks out `swayve-client` on a `macos-26` runner — the app icon is an Icon
   Composer bundle (`ios/Runner/AppIcon.icon`), and only Xcode 26's asset
   catalog compiler reads that format. On anything older the Liquid Glass icon
   is skipped without complaint and the flat PNGs ship instead
   (see `docs/BRAND.md`)
2. Installs Flutter 3.44.6
3. `flutter pub get` → `flutter analyze` → `flutter test`
4. `flutter build ios --release --no-codesign`
5. Wraps `Runner.app` into `Payload/` and zips it as `Swayve-unsigned.ipa`
6. Uploads it as a downloadable build artifact

### Getting your IPA

Pushes to this repo no longer trigger a build on their own — trigger
`swayve-ci`'s workflow afterward, either from **Actions → Build iOS IPA → Run
workflow** on `dazacode/swayve-ci`, or with the CLI:

```powershell
gh workflow run "Build iOS IPA" --repo dazacode/swayve-ci -f ref=main
gh run watch --repo dazacode/swayve-ci      # follow it live
gh run download --repo dazacode/swayve-ci --name Swayve-unsigned-ipa
```

### Installing an unsigned IPA

The artifact is **unsigned**, which is what you want for sideloading — the tool
signs it with your own Apple ID:

- **[Sideloadly](https://sideloadly.io/)** (Windows/macOS) — plug in the iPhone,
  drag the IPA in, enter your Apple ID
- **[AltStore](https://altstore.io/)** — same idea, refreshes automatically

With a free Apple ID the app expires after **7 days** and must be re-installed.
A paid Apple Developer account ($99/yr) raises that to a year and removes the
3-app limit.

**Do not let the tool strip app extensions.** Sideloadly offers to remove
extensions (`PlugIns`), and the option exists for a real reason: with a free
Apple ID every extension needs its own App ID, out of an allowance of about ten
a week and three installed apps at once. Turning it on removes
`SyncActivity.appex`, and with it the Lock Screen and Dynamic Island progress —
silently, because the app keeps working perfectly in every other respect.
Settings → Lock Screen progress inside the app says which of these happened, so
check there before hunting for a bug.

### Live Activities on a sideloaded build

Worth writing down, because almost everything published about this is wrong in
one direction or the other.

**There is no ActivityKit entitlement to add.** People hit a code-signing
failure demanding `com.apple.developer.activitykit.allow-third-party-activity`,
go looking for the capability in the developer portal, and cannot find it. Apple
Developer Technical Support's answer is that
[it is not a real entitlement](https://developer.apple.com/forums/thread/808712);
the fix is to remove it. What actually enables a Live Activity is
`NSSupportsLiveActivities` in the app's `Info.plist` plus a widget extension
containing an `ActivityConfiguration` — both of which this project has, and it
carries **no `.entitlements` file at all**. That is deliberate, and it is why
the build signs cleanly with a free Apple ID.

**Local updates need no paid account.** Live Activities driven by the app itself
— which is all this app does — require neither Push Notifications nor App
Groups. That matters, because the popular Flutter package for this
([`live_activities`](https://pub.dev/packages/live_activities)) requires **both**,
and a free personal team can have **neither**. Its way of getting data into the
extension is a shared App Group container; this project instead passes the state
over a method channel straight into ActivityKit inside the app process, so
nothing needs sharing and no capability is needed to share it. A paid
certificate makes a sideload last a year instead of seven days, which is a real
convenience — but it is not what makes the Dynamic Island work.

So if the activity never appears, it is one of four things, in the order worth
checking:

1. The extension was stripped at install time (see above).
2. Live Activities are off in **Settings → Swayve → Live Activities**, or
   globally under Face ID & Passcode for the Lock Screen.
3. The iPhone is older than iOS 16.2.
4. The sync was started while the app was in the background — iOS only lets a
   foreground app *start* an activity. Opening the app and syncing from there is
   enough.

And the honest limit, which no amount of signing changes: **a suspended app
cannot download and cannot refresh its activity.** iOS suspends a backgrounded
app within seconds unless it is playing audio. `beginBackgroundTask` borrows
about thirty seconds of that back — the sync carries on inside the loan and
stops cleanly when iOS calls it in — and the activity carries a stale date so
it falls back to "paused" rather than freezing mid-bar. Making transfers
genuinely continue would mean moving them to a native background `URLSession`,
which is a different piece of work altogether.

This is the one place Android is simply better, rather than merely different:
a `dataSync` foreground service has no clock on it, so there the transfer does
continue. See [What Android does differently](#what-android-does-differently).

### If you want a *signed* IPA instead

You'd add an `exportOptions.plist` and store your certificate, provisioning
profile and their passwords as repository secrets, then swap the build step for
`flutter build ipa --export-options-plist=...`. That's only worth doing for
TestFlight or the App Store; for personal use, unsigned + Sideloadly is less
work.

### What the first run taught us

The first CI run got through Flutter setup, `pub get`, `analyze` and the whole
test suite on macOS, then failed in Xcode. Two things worth recording:

- **Native assets / SQLite were fine.** `package:sqlite3` compiles its C sources
  through Dart's build hooks, and that step passed on the runner — it had been
  the main worry.
- **`device_info_plus` didn't compile.** Version 13.2.0 calls
  `NSProcessInfo.isiOSAppOnVision`, which Apple declares `API_UNAVAILABLE(ios)`
  — it exists only when building for visionOS, so Xcode 16.4 rejects it for an
  iOS device. It was used for exactly one thing (a default device name, which
  already had a fallback), so **the dependency was removed** rather than
  version-chased. `Platform.localHostname` covers it with no plugin at all.

Adding Android later produced the same lesson from the other direction:
**`flutter_secure_storage` was rejected**, though it does exactly what the
pairing token needs. Its Windows target `#include`s `<atlstr.h>`, and ATL is an
optional Visual Studio component that the "Desktop development with C++"
workload above does not install — so a package taken on for Android's Keystore
broke `flutter build windows` on a machine that had been building it fine. It
was replaced with fifty lines of Kotlin (`SecretsBridge.kt`). The rule all
three landed on: **a dependency only one platform uses must not be able to
break the other two.**

After those two fixes the build went green. The resulting IPA contains
`Payload/Runner.app` with an ARM64 `Runner` binary, `Assets.car`, and four
bundled frameworks — `Flutter`, `App`, `objective_c` and **`sqlite3`**, which
confirms the native-asset compilation survives all the way into the shipped
app. `Info.plist` carries `UIBackgroundModes: audio`,
`NSLocalNetworkUsageDescription`, `NSCameraUsageDescription` and
`NSAllowsLocalNetworking`.

That has since been confirmed on a real iPhone: pairing, discovery and a full
700-song transfer over the LAN. What is still unverified there is the audio
tap — the chain builds and starts and has never actually been listened to.

---

## Android — `.apk`

One command, no account, no Mac, nothing that expires:

```powershell
flutter build apk --release --split-per-abi
```

Output lands in `build\app\outputs\flutter-apk\`. `--split-per-abi` produces a
smaller APK per CPU architecture; `app-arm64-v8a-release.apk` covers essentially
every modern phone. Drop it on the device and install it (you'll need "install
unknown apps" enabled).

Unlike iOS, **no signing service, developer account or expiry** is involved — a
debug-signed release APK installs and stays installed. `build-android.yml` in
[`swayve-ci`](https://github.com/dazacode/swayve-ci) builds the same thing —
run manually, same as the iOS workflow above — and the release workflow there
attaches all three ABIs to the GitHub Release on this repo.

### Where the native code lives

```
android/app/src/main/kotlin/dev/seanmusic/music_sync/
├── MainActivity.kt            must extend AudioServiceActivity, or the
│                              lock-screen controls quietly stop working
├── SyncActivityBridge.kt      the progress notification
├── SyncForegroundService.kt   the dataSync service carrying a transfer
└── SecretsBridge.kt           Keystore AES-GCM for the pairing token

packages/sound_engine/android/  the signal chain, the player that carries it,
                                the output device and the sample rate
```

`minSdk` follows `flutter.minSdkVersion` and the sound engine adds nothing to
it. It used to: `DynamicsProcessing` needs API 28, and below that the equaliser
reported itself unavailable. The chain is our own arithmetic now, and
arithmetic has no API level.

Android is also the one platform where this package vendors code it did not
write — just_audio's ExoPlayer player, forked for a single substitution. See
`packages/sound_engine/android/VENDORING.md` before touching anything under
`.../player/`, and re-read it before bumping `just_audio`.

### Toolchain

`flutter doctor` reports two gaps that do **not** stop a build: the
command-line tools component, and the licence check that needs it. Gradle reads
`$env:LOCALAPPDATA\Android\Sdk\licenses` directly and will install missing SDK
platforms itself. What it does need is a JDK 17 or newer — Android Studio ships
one at `C:\Program Files\Android\Android Studio\jbr`, and pointing `JAVA_HOME`
at it is enough:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
flutter build apk --release --split-per-abi
```

The system Java 8 will not do — the Android Gradle Plugin refuses it.

`android/build.gradle.kts` pins every plugin's `compileSdk` to 36. That is not
tidiness: the SDK manager now publishes platforms under a minor-versioned name
(`android-37.0`), and a plugin asking for the old spelling stops the build with
"Failed to find target with hash string 'android-37'". The override has to be
registered *before* the `evaluationDependsOn(":app")` block below it, or Gradle
refuses the hook for projects it has already evaluated.

### What Android does differently

The Dart code is one codebase and `AppRole` resolves Android to the same mobile
experience as iOS, but seven things genuinely differ, and each is a deliberate
choice rather than a gap:

* **A sync keeps running in the background.** iOS can only borrow about thirty
  seconds with `beginBackgroundTask`, so it stops the transfer on the way out
  and the Live Activity says "paused". Android runs a `dataSync` foreground
  service (`SyncForegroundService.kt`) and the count really does keep climbing.
  `SyncActivityBridge.kt` answers the same channel and the same five methods as
  the iOS bridge, so the seven fields describing a run reach both without the
  caller knowing which is listening. (It adds a sixth of its own,
  `openNotificationSettings`, because the page that silences it is a different
  page from the one iOS opens.)

  This difference is not cosmetic, and it caught a bug: the app used to mark a
  run "paused by backgrounding" before it knew whether it had paused, so on
  Android — where it never does — returning to the foreground started a second
  run alongside the first.
* **The Live Activity is an ongoing notification.** Same seven fields, same
  wording, drawn in the notification shade instead of the Dynamic Island. The
  copy is duplicated by hand in `SyncActivityBridge.kt` — a notification is
  drawn by the system and cannot read Dart's theme, exactly as with the iOS
  widget. If one changes, change the other.
* **Android owns its player; iOS borrows one.** Both run the identical chain
  Dart designed, and the difference is only in how they reach the audio. iOS
  attaches an `MTAudioProcessingTap` to the AVPlayerItem just_audio is already
  playing. Android cannot reach inside another plugin's ExoPlayer, so it vendors
  that player (`VENDORING.md`) and puts an `AudioProcessor` in its audio sink —
  which is also why `main.dart` installs `SoundEnginePlatform` as the
  `JustAudioPlatform` on Android and nowhere else, and why that line has to come
  *before* `JustAudioBackground.init`. Note that media3 makes float output and
  audio processing mutually exclusive, so the chain runs on the integer path and
  a 24-bit source is reduced to 16-bit before it. `DynamicsProcessing`,
  `setCurve`'s parametric half and `attachSession` are all gone.
* **Material You.** `AppColors.adoptSystemPalette` takes the wallpaper accent
  through `dynamic_color`'s `DynamicColorPlugin.getCorePalette()`, before the
  first frame on Android 12+, clamped into a saturation and lightness band that
  stays legible on the near-black canvas. Everything except the accent family
  stays fixed; the surfaces are what let artwork carry the colour of the
  interface.

  The price is worth knowing before editing `tokens.dart`: `accent`,
  `accentPressed`, `accentLight` and `accentWash` had to stop being `const`.
  `AppColors.brandAccent` is the new constant fallback, and it is what the
  notification and the iOS widget hard-code, since neither is drawn by Flutter.
* **The pairing token lives in the Keystore**, not a database column — see
  [The pairing token](#the-pairing-token) below.
* **The device identity is the system's.** Android's SSAID (via `android_id`)
  is preferred over a generated v4 UUID, so reinstalling the app rejoins the
  pairing the computer already has instead of arriving as a second phone. iOS
  keeps the UUID: `identifierForVendor` deliberately does not survive a
  reinstall, so there is nothing to gain by asking.
* **Links to read stay in the app.** An artist's biography and the CC BY-SA
  licence it carries open in a `webview_flutter` page rather than handing the
  reader to Chrome. The GitHub releases page deliberately still leaves, because
  it ends in a download and a WebView has nowhere to put one.

Also, quietly: the app draws edge to edge behind the system bars (Android 15
enforces this for anything targeting SDK 35, so the choice is between doing it
deliberately and having it done badly), and `enableOnBackInvokedCallback` turns
on predictive back.

### The permissions, and why

`android/app/src/main/AndroidManifest.xml` is the counterpart of the iOS
`Info.plist` keys:

| Android | iOS | For |
|---|---|---|
| `INTERNET`, `ACCESS_NETWORK_STATE` | implicit | talking to the computer |
| `usesCleartextTraffic="true"` | `NSAllowsLocalNetworking` | the computer serves plain HTTP on a private address |
| `ACCESS_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE` | `NSBonjourServices` + `NSLocalNetworkUsageDescription` | the UDP discovery beacon |
| `CAMERA` | `NSCameraUsageDescription` | scanning the pairing code |
| `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `WAKE_LOCK` | `UIBackgroundModes: audio` | playback and lock-screen controls |
| `FOREGROUND_SERVICE_DATA_SYNC` | — | keeping a transfer alive; iOS has no equivalent |
| `POST_NOTIFICATIONS` | — | the sync notification; iOS needs nothing for a Live Activity |
| `<queries>` for `VIEW` on http/https | — | without it `url_launcher` reports every link unlaunchable on Android 11+ |
| `<uses-feature camera … required="false">` | — | a phone with no camera can still type the address in, so this must not filter the app out |

`usesCleartextTraffic` cannot be narrowed to the LAN. Android's network
security config matches domains and has no notion of an IP range, so there is
no way to write "private addresses only" — which is the one place iOS's
`NSAllowsLocalNetworking` is the better instrument.

The two `<queries>` entries are easy to forget and fail silently: the releases
page is the one link that still hands over to a real browser, and without them
it would look broken rather than absent.

### The pairing token

On Android it lives in the Keystore rather than a database column
(`lib/core/services/secret_store.dart` in Dart, `SecretsBridge.kt` natively —
an AES-GCM key generated inside the Keystore, with only the ciphertext stored).
A pairing made by an older build is migrated the first time it is read, so
nothing needs re-pairing. iOS deliberately does **not** do this: Keychain
access would be the first
entitlement in a project that carries none, and carrying none is what lets it
sign with a free Apple ID. The desktop keeps its copies in SQLite because the
server has to look tokens *up* by value to authenticate the phones talking to
it.

---

## Which should you actually use?

If the goal is "get this on my phone with the least friction", **Android is
dramatically easier** — one `flutter build apk`, no Mac, no account, no 7-day
expiry. The iOS path costs a CI round-trip plus a sideloading tool plus weekly
re-installs unless you pay Apple.

Two things to know before leaning on it:

- **Take `arm64-v8a`.** It covers essentially every phone still in use.
  `armeabi-v7a` is for genuinely old hardware and `x86_64` is for emulators.
- **The release APK is signed with the debug key.** That is what makes it
  install with no account and never expire, and the cost is that a build signed
  with a *different* key cannot upgrade it in place — you would have to
  uninstall first, which takes the downloaded music with it. Keep using the
  same machine's debug keystore, or generate a real one and put it in
  `key.properties` (already git-ignored) before you have a library worth
  losing. Nothing here can go to Play as-is.

The iPhone remains the more thoroughly proven of the two: it has done a full
700-song transfer on real hardware, and Android has so far only run on an
emulator.
