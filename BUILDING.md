# Building Music Sync

Three targets, three levels of effort.

| Target | Where it can be built | Status |
|---|---|---|
| `.exe` (Windows) | Windows | Verified — built and run |
| `.ipa` (iOS) | **macOS only** — use the GitHub Actions runner | Verified — built by CI, installed and run on a device |
| `.apk` (Android) | Windows / macOS / Linux | Needs the Android platform added first |

The IPA has been installed on a real iPhone and used: pairing, discovery and a
full 700-song transfer over the LAN all worked.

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

## iOS — `.ipa`

**You cannot build an IPA on Windows.** Apple's toolchain (Xcode, `xcodebuild`,
the iOS SDK) only runs on macOS. There is no flag, no cross-compiler, no
workaround — Flutter itself will refuse.

The way around it is to borrow a Mac. This repo does that with a **free GitHub
Actions macOS runner**.

### How it works

`.github/workflows/build-ios.yml` runs on every push to `main`, and on demand:

1. Checks out the repo on a `macos-15` runner
2. Installs Flutter 3.44.6
3. `flutter pub get` → `flutter analyze` → `flutter test`
4. `flutter build ios --release --no-codesign`
5. Wraps `Runner.app` into `Payload/` and zips it as `MusicSync-unsigned.ipa`
6. Uploads it as a downloadable build artifact

### Getting your IPA

1. Push to `main` (or open **Actions → Build iOS IPA → Run workflow**)
2. Wait for the run — roughly 8–15 minutes on a cold cache
3. Open the finished run, scroll to **Artifacts**
4. Download **`MusicSync-unsigned-ipa`**

Or with the CLI:

```powershell
gh workflow run "Build iOS IPA"
gh run watch                        # follow it live
gh run download --name MusicSync-unsigned-ipa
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
2. Live Activities are off in **Settings → Music Sync → Live Activities**, or
   globally under Face ID & Passcode for the Lock Screen.
3. The iPhone is older than iOS 16.2.
4. The sync was started while the app was in the background — iOS only lets a
   foreground app *start* an activity. Opening the app and syncing from there is
   enough.

And the honest limit, which no amount of signing changes: **a suspended app
cannot download and cannot refresh its activity.** iOS suspends a backgrounded
app within seconds unless it is playing audio. The sync is stopped deliberately
on the way out so nothing is lost, and the activity carries a stale date so it
falls back to "paused" rather than freezing mid-bar. Making transfers genuinely
continue in the background would mean moving them to a native background
`URLSession`, which is a different piece of work altogether.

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

After those two fixes the build went green. The resulting IPA contains
`Payload/Runner.app` with an ARM64 `Runner` binary, `Assets.car`, and four
bundled frameworks — `Flutter`, `App`, `objective_c` and **`sqlite3`**, which
confirms the native-asset compilation survives all the way into the shipped
app. `Info.plist` carries `UIBackgroundModes: audio`,
`NSLocalNetworkUsageDescription`, `NSCameraUsageDescription` and
`NSAllowsLocalNetworking`.

What remains unverified is **runtime behaviour on a real iPhone**. Install it
and the first things worth checking are the local-network permission prompt on
first sync, and lock-screen controls during playback.

---

## Android — `.apk`

Android was deliberately left out of the MVP (the brief asked for Windows +
iPhone), so **`android/` doesn't exist yet**. The app code is already
platform-agnostic — `AppRole` resolves Android to the same mobile experience as
iOS — but the platform folder and its manifest need creating.

> These steps have not been run. Treat them as a starting point.

### 1. Add the platform

```powershell
cd C:\dev\personalmusicsync
flutter create --platforms=android .
```

### 2. Finish the Android toolchain

`flutter doctor` currently reports two gaps:

```powershell
# Install "Android SDK Command-line Tools" via Android Studio's SDK Manager, then:
flutter doctor --android-licenses
```

### 3. Edit `android/app/src/main/AndroidManifest.xml`

Four things the app needs that the template doesn't provide:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
          xmlns:tools="http://schemas.android.com/tools">

    <!-- Release builds don't get INTERNET automatically; only debug does. -->
    <uses-permission android:name="android.permission.INTERNET"/>
    <uses-permission android:name="android.permission.CAMERA"/>
    <uses-permission android:name="android.permission.WAKE_LOCK"/>
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>

    <application
        android:label="Music Sync"
        android:icon="@mipmap/ic_launcher"
        <!-- The PC serves plain HTTP on a private address. -->
        android:usesCleartextTraffic="true">

        <!-- ... the template's <activity> stays as-is ... -->

        <!-- Background playback + lock-screen controls (just_audio_background). -->
        <service
            android:name="com.ryanheise.audioservice.AudioService"
            android:foregroundServiceType="mediaPlayback"
            android:exported="true"
            tools:ignore="Instantiatable">
            <intent-filter>
                <action android:name="android.media.browse.MediaBrowserService"/>
            </intent-filter>
        </service>

        <receiver
            android:name="com.ryanheise.audioservice.MediaButtonReceiver"
            android:exported="true"
            tools:ignore="Instantiatable">
            <intent-filter>
                <action android:name="android.intent.action.MEDIA_BUTTON"/>
            </intent-filter>
        </receiver>
    </application>
</manifest>
```

### 4. Make `MainActivity` an `AudioServiceActivity`

In `android/app/src/main/kotlin/.../MainActivity.kt`:

```kotlin
package dev.seanmusic.music_sync

import com.ryanheise.audioservice.AudioServiceActivity

class MainActivity : AudioServiceActivity()
```

### 5. Build

```powershell
flutter build apk --release --split-per-abi
```

Output lands in `build\app\outputs\flutter-apk\`. `--split-per-abi` produces a
smaller APK per CPU architecture; `app-arm64-v8a-release.apk` covers essentially
every modern phone. Drop it on the device and install it (you'll need "install
unknown apps" enabled).

Unlike iOS, **no signing service, developer account or expiry** is involved — a
debug-signed release APK installs and stays installed.

---

## Which should you actually use?

If the goal is "get this on my phone with the least friction", **Android is
dramatically easier** — one `flutter build apk`, no Mac, no account, no 7-day
expiry. The iOS path costs a CI round-trip plus a sideloading tool plus weekly
re-installs unless you pay Apple.
