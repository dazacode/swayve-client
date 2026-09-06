# macOS Port Plan

Swayve on the Mac, planned before any `macos/` runner exists. Written on the
machine it is planned for: a 13" MacBook Air, Apple M5, 4 performance cores and
6 efficiency cores, 16 GB, 2560×1664 built-in display, macOS 27, Xcode 26.6,
Swift 6.3.3, Flutter 3.47.1.

The same buckets `linux-port-audit.md` uses, so the two documents can be read
against each other:

- **Already portable** — no OS assumption; works on macOS as-is.
- **Needs macOS implementation** — a real gap that needs new code.
- **Needs testing only** — plausibly portable, unverified on a real Mac.
- **Potential blocker** — architecturally risky; needs a decision before work starts.
- **Not relevant on macOS** — iOS/Android-only, or otherwise out of scope.

---

## 0. Four decisions that gate everything else

Nothing below can be sequenced until these are settled. Recommendations are
given; three of the four have an obvious answer and are recorded here as
assumptions rather than as questions.

### 0.1 macOS is the *desktop* half

`AppRole`'s own doc comment already says so — "Windows (and later macOS/Linux):
library source + LAN server" — and `detectAppRole()` already returns
`AppRole.desktop` for anything that is not iOS or Android, which today includes
macOS by accident and will include it on purpose. So the Mac owns a music
folder, runs the LAN server, scans, tags, transcodes and relays. It is the
Windows/Linux side of the product, not a big iPhone.

**Assumed, no change needed.** `--dart-define=MUSICSYNC_ROLE=mobile` still
drives the phone experience on the Mac for testing, exactly as it does on
Windows.

### 0.2 AppKit, not UIKit — and what that does and does not cost

This needs saying plainly because it changes what can be reused. **UIKit does
not exist on macOS.** The only way to run UIKit on a Mac is Mac Catalyst or
"Designed for iPad", and Flutter supports neither: Flutter's macOS embedder is
AppKit, `FlutterViewController` is an `NSViewController`, and there is no
Catalyst target in the tool at all. Anything in `ios/Runner/` that touches
`UIView`, `UIViewController`, `UITabBar` or `UIKit` is a rewrite, not a move.

What *does* carry over is most of the interesting half, because the frameworks
underneath UIKit are shared:

| Framework | On macOS | What it means here |
|---|---|---|
| AVFoundation | Identical | `AVPlayer`/`AVPlayerItem`/`AVAudioMix` behave the same |
| MediaToolbox (`MTAudioProcessingTap`) | Available since 10.9 | `EqualizerTap.swift` ports close to unchanged |
| MediaPlayer (`MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`) | Available since 10.12.2 | Control Centre's Now Playing tile, media keys, AirPods controls |
| Accelerate / vDSP | Identical | The DSP chain's maths |
| CoreAudio (`AudioObjectGetPropertyData`) | Richer than iOS | Output route *and* settable device sample rate |
| Network.framework, Foundation, UniformTypeIdentifiers, CoreImage | Identical | Everything else |
| `NSHapticFeedbackManager` | Force Touch trackpad only | A weak but real analogue of `HapticsBridge` |
| **AVAudioSession** | **Does not exist** | The single biggest gap in `sound_engine` |
| **UIKit** | **Does not exist** | `SceneDelegate`, `ChromeCoordinator`, `NativeTabBarBridge` do not port |
| **ActivityKit** | **Does not exist** | No Live Activity; `ios/SyncActivity` has no Mac counterpart |

Where a native view is genuinely wanted, write it in SwiftUI and host it in an
`NSHostingView`. macOS 26 brought Liquid Glass to the Mac, so a SwiftUI view
written for the iOS 26 material renders correctly here — which is the reason
`AppPlatform.material` already answers `liquidGlass` on this machine and is
right to.

**Recommended, and the plan below assumes it.**

### 0.3 Sandbox: off, in both configurations

This is the decision with the most consequences, and Flutter's own template
gets it wrong for this app in a way that will not show up until Release.

`flutter create --platforms=macos` generates `Runner/Release.entitlements`
containing exactly one key — `com.apple.security.app-sandbox = true` — and
nothing else. `DebugProfile.entitlements` additionally grants
`com.apple.security.network.server`. So a Debug build serves the library fine
and **the Release build silently cannot open a listening socket at all**. Add
to that: a sandboxed app cannot read `~/Music` without the user picking it
through `NSOpenPanel` and the app holding a security-scoped bookmark, and it
cannot sweep `/Volumes` for a music folder under any circumstances — which is
the entire premise of `music_finder.dart`.

Two coherent answers:

- **Unsandboxed** (recommended). Delete `com.apple.security.app-sandbox` from
  both entitlement files. The app then behaves like the Windows and Linux
  builds: it reads the folder it is pointed at, sweeps volumes, and binds a
  port. Distribution is GitHub releases, not the App Store, so nothing is lost.
  Leave the **hardened runtime off** as well — it is a prerequisite for
  notarization, which §0.4 rules out, and turning it on without notarizing buys
  nothing while adding a way for a Debug build's JIT to be refused.
- **Sandboxed + security-scoped bookmarks.** Required only if this ever goes to
  the App Store. Costs a bookmark store, a re-prompt flow when a bookmark goes
  stale, `com.apple.security.files.user-selected.read-write`,
  `.network.server`, `.network.client`, and the deletion of the volume sweep.
  Perhaps a week of work that buys nothing this product wants.

**Decided: unsandboxed.** §4 and §5 are written for that answer. Concretely,
this means deleting `com.apple.security.app-sandbox` from *both* generated
entitlement files rather than only the Release one — the Debug file grants the
sandbox too, and a sandboxed Debug build cannot read `~/Music` either, which
would make every development run behave unlike the shipped app.

### 0.4 Signing: there is no Apple Developer account, and macOS survives that

**Decided: no paid account.** This is a real constraint but a mild one, and it
lands far more softly on macOS than it does on iOS.

The important asymmetry: **iOS refuses to run unsigned code at all**, which is
why `BUILDING.md` has three pages on sideloading an unsigned IPA through
AltStore. **macOS runs it fine.** Xcode's "Sign to Run Locally" ad-hoc signature
needs no account, no team and no certificate, and a `flutter run -d macos` or a
locally built `.app` launches on this machine with nothing configured. Verified:
the Phase 0 spike in §3 was built and run on this Air with no signing identity
in the keychain.

So the cost falls entirely on **handing the app to the second person this syncs
with**, and it is one paragraph of instructions rather than a blocker:

| Step | Without an account |
|---|---|
| Build locally, run here | Works today. Ad-hoc signature, nothing to set up |
| CI builds a `.app` / `.dmg` | Works. `swayve-ci` needs no secrets for an ad-hoc build |
| Recipient downloads and opens it | **Gatekeeper blocks it once**, because the download is quarantined |
| Recipient gets past that | System Settings → Privacy & Security → scroll to the blocked app → **Open Anyway** |

One thing to get right in the release notes, because the old advice is now
wrong: **Control-click → Open no longer works.** macOS 15 removed that bypass
for unnotarized apps, and macOS 27 certainly has. The only routes are the
Privacy & Security panel above, or clearing the quarantine flag by hand:

```bash
xattr -dr com.apple.quarantine /Applications/Swayve.app
```

Ship a `.zip` rather than a `.dmg`, incidentally — a DMG buys disk-image
prettiness and an extra quarantine surface, and neither is worth anything here.

If an account ever appears, the upgrade is small and self-contained: a
Developer ID certificate, `codesign --options runtime`, `xcrun notarytool
submit --wait`, `xcrun stapler staple`, and the Gatekeeper row above disappears.
Nothing in Phases 1–5 needs rewriting for it.

## 1. What already works — which is more than expected

Before listing gaps, the encouraging part. Three separate things were checked
and all three came back clean.

**Nearly every pub dependency already ships a macOS implementation.** Checked
against the resolved versions in the local pub cache:

| Already macOS | Notes |
|---|---|
| `path_provider`, `shared_preferences`, `file_selector`, `url_launcher`, `image_picker` | Federated, `macos` endorsed |
| `webview_flutter` + `webview_flutter_wkwebview` | `sharedDarwinSource` — same WKWebView code as iOS |
| `flutter_inappwebview` 6.1.5 | Declares macos; this is the one the plugin host uses |
| `audio_session`, `audioplayers`, `video_player`, `mobile_scanner` | All declare macos |
| `sqlite3`, `archive`, `provider`, `fluent_ui`, `material_ui`, `cupertino_ui`, `qr_flutter`, `audio_metadata_reader`, `flutter_staggered_grid_view`, `pinyin`, `shelf`, `watcher` | Pure Dart, or system-library only |

Exactly two do not: **`android_id`** (Android-only by definition, and already
guarded behind `Platform.isAndroid` in `device_identity.dart`) and
**`sound_engine`** (§3, the real work).

**The `just_audio` fork is already Darwin-universal.** `packages/just_audio_fork`
uses a `darwin/` folder, not `ios/`, and its podspec already carries
`s.osx.dependency 'FlutterMacOS'` and `s.osx.deployment_target = '10.14'`. It
needs nothing.

**`AppPlatform` already answers correctly for macOS.** `conventions` returns
`cupertino` on `Platform.isMacOS`; `isAppleDevice` includes it; `_readMajorVersion`
explicitly handles `Platform.isMacOS` and reads 27 from this machine, which puts
`material` on `liquidGlass` — the right answer on macOS 26 and later. Whoever
wrote that file was already thinking about this port. §6 argues one part of it
should now change, but it is a refinement, not a repair.

| Item | Bucket |
|---|---|
| `lib/core/database/`, `lib/core/models/`, `lib/core/metadata/`, `lib/core/search/` | Already portable |
| `lib/core/networking/protocol.dart`, `discovery.dart`, `subnet_scanner.dart` | Already portable (but see §5 on permission) |
| `lib/desktop/server/` (shelf, WebDAV, ranged responses, pairing) | Already portable |
| `lib/desktop/metadata/`, `lib/desktop/cleanup/`, `lib/desktop/scanner/` | Already portable |
| `lib/core/audio/*.dart` (Dart-side DSP maths) | Already portable — the canonical spec §3 must match |
| `lib/design/`, `lib/features/` | Already portable; `TargetPlatform.macOS` already gets Cupertino transitions and bouncing physics in `app_theme.dart` |
| `test/` (1726 tests) | Already portable; already run on this machine |

---

## 2. The runner: creating `macos/`

`flutter create --platforms=macos .` in the repo root generates
`macos/Runner.xcodeproj`, `Runner/AppDelegate.swift`,
`Runner/MainFlutterWindow.swift`, `Base.lproj/MainMenu.xib`, the two
entitlements files and a `Podfile`. It leaves everything else alone. Then:

### The app is called Swayve, and this has to be right on the first launch

Every other platform already separates the two names, and macOS must follow the
same split rather than inventing a third answer:

| | Displayed | Internal |
|---|---|---|
| iOS | `CFBundleDisplayName` / `CFBundleName` = **Swayve** | bundle id `dev.seanmusic.musicSync` |
| Android | `android:label` = **Swayve** | `applicationId dev.seanmusic.music_sync` |
| Windows | window title, `ProductName`, `FileDescription` = **Swayve** | `InternalName`/`OriginalFilename` `music_sync.exe` |
| Linux | GTK title and `.desktop` `Name=` = **Swayve** | `BINARY_NAME`/`APPLICATION_ID` `music_sync` |

**The two identifiers are not the same string, and an earlier draft of this
document got that wrong.** Android and Linux use the underscored
`dev.seanmusic.music_sync`; **iOS uses `dev.seanmusic.musicSync`**, camel-cased,
because that is what `flutter create` derives on an Apple platform. macOS
follows iOS — it is the Apple side's answer, and it is also what
`flutter create --org dev.seanmusic` generates, so it is the spelling that
needs no correcting. Note that neither identifier has anything to do with the
method-channel names, which are all `dev.seanmusic.music_sync/<something>` on
every platform including this one.

Left alone, `flutter create` gets the *display* name wrong in a way that is
visible everywhere on a Mac. The template sets `PRODUCT_NAME = {{projectName}}`, and the
project name here is `music_sync`, and `CFBundleName` is `$(PRODUCT_NAME)`. So
the generated app is `music_sync.app` in Finder, with a menu bar reading
*music_sync*, *About music_sync*, *Hide music_sync*, *Quit music_sync* — the
`MainMenu.xib` substitutes its `APP_NAME` placeholders from the same source.

The fix is three lines, but it belongs in Phase 1 and not in Phase 6, for two
reasons. The menu bar is the most conspicuous piece of Mac chrome there is, so
every screenshot taken between now and shipping would carry the wrong name. And
**the bundle identifier is not freely changeable later**: macOS keys the Local
Network permission (§5), every other TCC grant, and the
`~/Library/Application Support/` path that `AppPaths` resolves to off the
identifier. Change it after the first run and the app forgets where the library
lives and re-asks for every permission.

Unlike Windows, the `.app` bundle itself is user-visible — it sits in
`/Applications` and is what gets double-clicked — so it takes the display name
rather than the internal one. That matches Linux's `.desktop` entry, which is
the closest analogue.

| Naming task | Value |
|---|---|
| `PRODUCT_NAME` (AppInfo.xcconfig) | `Swayve` → `Swayve.app` |
| `PRODUCT_BUNDLE_IDENTIFIER` | `dev.seanmusic.musicSync` — **set before the first launch** |
| `CFBundleDisplayName` | Add it; the template omits it and only sets `CFBundleName` |
| `MainMenu.xib` `APP_NAME` placeholders | Substituted from the project name — verify they read Swayve, and rewrite them if not |
| `PRODUCT_COPYRIGHT` | Template fills in the org string; check it says something sensible |

### The rest of the runner

| Task | Bucket | Notes |
|---|---|---|
| Generate `macos/` | Needs macOS implementation | One command. Review the diff before committing — it also rewrites `.metadata`'s platform list |
| `MACOSX_DEPLOYMENT_TARGET` | Needs a decision | Template says **12.0**. Raise it: the design language this app targets is macOS 26 Liquid Glass, and 26 is what `AppPlatform.material` keys off. **Recommend 14.0** as the floor (still runs on 2017 Intel Macs via Rosetta-free arm64+x86_64, gives modern SwiftUI), with the glass path gated at runtime by `AppPlatform.majorVersion` exactly as iOS does it |
| Entitlements | Potential blocker | See §0.3. The template's Release file has no `network.server` — fix before the first Release build, not after |
| `Info.plist` | Needs macOS implementation | Add `NSLocalNetworkUsageDescription` (§5), `NSMicrophoneUsageDescription`/`NSCameraUsageDescription` only if `mobile_scanner` is actually built in, and `LSApplicationCategoryType = public.app-category.music` |
| App icon | Needs macOS implementation | `Assets.xcassets/AppIcon.appiconset`. `ios/Runner/AppIcon.icon` is an Icon Composer document — Xcode 26 can export the macOS sizes from the same source |
| `arm64` only vs universal | Needs a decision | `flutter config --enable-macos-arm64-only` exists. Recommend **universal** for release, **arm64-only locally** — it halves the AOT compile, which §9 cares about |
| CocoaPods vs SPM | Needs testing only | The iOS side already runs the hybrid: 14 of 16 plugins via SPM, `flutter_inappwebview_ios` and `sound_engine` as pods. macOS resolves the same way. `tool/setup_macos.sh` will need a `pod install` in `macos/` too |
| `RunnerTests` | Needs testing only | Generated; keep it, it costs nothing and gives the Swift side of §3 somewhere to be tested |
| `MainMenu.xib` | Needs macOS implementation | See §6 — this is where the Mac menu bar lives, and the default one is Xcode's boilerplate |

---

## 3. Audio — `sound_engine` on macOS

The hardest self-contained piece, and the one with the best news-to-work ratio,
because the iOS implementation is *almost* portable.

> ### Phase 0 spike: **PASS** — run on this machine, 2026-09-05
>
> The one assumption this whole section rested on has been tested rather than
> argued. A throwaway macOS app was built in a scratch worktree: `just_audio`
> (the vendored fork) playing a bundled WAV, with `sound_engine`'s real
> `EqualizerTap` armed before playback and `DspChain` behind it. Measured:
>
> ```
> route  = {name: Sean's AirPods, transport: bluetooth, deviceSampleRate: 48000.0}
> t=200ms   pos=225ms   attachedItems: 1  tapSampleRate: 44100.0  processCalls: 0
> t=600ms   pos=631ms   attachedItems: 1  tapSampleRate: 44100.0  processCalls: 4
> t=2400ms  pos=2200ms  attachedItems: 1  tapSampleRate: 44100.0  processCalls: 93
>
> audioMix attached to items : 1
> tapPrepare ran (rate)      : 44100.0
> tapProcess calls           : 93
> frames through the chain   : 83514
> ```
>
> Four things are now facts rather than hopes:
>
> 1. **The tap attaches.** `AVPlayerItem.timeJumpedNotification` finds
>    `just_audio`'s `AVQueuePlayer` item on macOS exactly as it does on iOS,
>    and `item.audioMix` takes the mix.
> 2. **The tap runs.** 93 `tapProcess` callbacks, 83,514 frames through the
>    real `DspChain.process`. macOS is the iOS case, as the package's own
>    pubspec comment predicted. **`sound_engine` does not have to own playback
>    on macOS.**
> 3. **`DspChain.swift` compiled byte-identical** to the iOS copy — verified
>    with `diff -q`. `EqualizerTap.swift` needed 9 added lines, all of them
>    spike counters; the shipping port needs zero.
> 4. **CoreAudio answers what AVAudioSession answers.** The route probe
>    returned the connected AirPods by name, transport and device rate, with no
>    AVAudioSession anywhere. §0.2's replacement plan works.
>
> Two observations worth carrying forward, neither a blocker:
>
> - **The device rate and the tap rate differ** — 48000 on the AirPods, 44100
>   at the tap. AVFoundation hands the tap the *item's* rate, which is why
>   `onFormatChanged` exists and why `matchSampleRate` is worth implementing:
>   without it the OS resamples 44.1 to 48 behind the app's back.
> - **The first callbacks arrive around 500 ms in.** `tapPrepare` had already
>   run by 200 ms, but no audio reached the chain until between 400 and 600 ms,
>   so the opening moment of a track plays untreated. This is a property of
>   attaching a mix to an item already playing, so iOS very likely does the
>   same thing today and nobody has noticed. Worth measuring on iOS before
>   deciding whether it needs fixing.
>
> The spike worktree and app were deleted afterwards; nothing from them is in
> this repository.

`packages/sound_engine/ios/Classes/` is four files. Read against the macOS SDK:

| File | Ports? | Why |
|---|---|---|
| `DspChain.swift` (18 KB) | **Yes, unchanged** | `import AVFoundation`, `Foundation`, `os` — nothing iOS-only. Pure coefficient-running |
| `EqualizerTap.swift` (7.5 KB) | **Yes, essentially unchanged** | `MTAudioProcessingTap` and `AVAudioMix` are macOS 10.9+. Even the iOS 26 SDK audit note about `MTAudioProcessingTapCreate` returning a managed optional applies identically on macOS 26 |
| `AudioFixup.swift` (2.6 KB) | Needs checking | `import AVFoundation` only, so probably |
| `SoundEnginePlugin.swift` (10.7 KB) | **No** | `import UIKit`, and three separate `AVAudioSession.sharedInstance()` call sites. This is the file that gets rewritten |

So the shape of the work is: **turn `ios/` into `darwin/` the way `just_audio_fork`
already did**, share `DspChain`, `EqualizerTap` and `AudioFixup` verbatim, and
write a macOS `SoundEnginePlugin` against CoreAudio instead of AVAudioSession.

The plugin's own pubspec says adding a platform is "adding a folder and an
entry", and its comment predicts the outcome correctly: *"A new platform should
be assumed to be the iOS case until it is proven to be the other one."* macOS is
the iOS case. `just_audio`'s macOS implementation plays through `AVPlayer`
exactly as iOS does, so the tap has an `AVPlayerItem` to attach to and
`sound_engine` never has to own playback the way it does on Windows and Android.

The five-method contract, mapped to macOS:

| Method | iOS today | macOS |
|---|---|---|
| `probe` | Static | Same |
| `setEnabled`, `setChain` | `EqualizerTap` + `DspChain` | Unchanged |
| `matchSampleRate` | `AVAudioSession.setPreferredSampleRate` | `AudioObjectSetPropertyData` on `kAudioDevicePropertyNominalSampleRate` of `kAudioHardwarePropertyDefaultOutputDevice`. **Better than iOS** — this is genuine bit-perfect output-device rate switching, the thing audiophile Mac players are bought for |
| `currentRoute` | `AVAudioSession.currentRoute.outputs` | `kAudioDevicePropertyTransportType` (`kAudioDeviceTransportTypeBuiltIn` / `Bluetooth` / `USB` / `HDMI` / `AirPlay`) plus `kAudioDevicePropertyDataSource` to tell built-in speakers from the headphone jack |
| Route-change events | `AVAudioSession.routeChangeNotification` | `AudioObjectAddPropertyListenerBlock` on `kAudioHardwarePropertyDefaultOutputDevice` |

| Task | Bucket |
|---|---|
| `packages/sound_engine/darwin/` restructure + `s.osx` podspec + `macos:` pubspec entry | Needs macOS implementation |
| CoreAudio `SoundEnginePlugin` (route, sample rate, listener) | Needs macOS implementation |
| Verify the tap attaches to `just_audio`'s macOS `AVPlayerItem` | **Done — verified, see the box above** |
| Crossfade | Needs testing only | `main.dart` already installs `JustAudioChannelCrossfade` for `isWindows \|\| isLinux \|\| isIOS`; macOS joins that list and gets the iOS behaviour |
| `lib/core/audio/sound_bridge.dart` | Already portable | Already treats `MissingPluginException` as valid, so a Mac with no plugin yet degrades instead of crashing |
| `launch_sting.dart` / `audioplayers` | Needs testing only | `audioplayers` supports macOS |

---

## 4. Filesystem, paths, and finding the music

| Item | Bucket | Notes |
|---|---|---|
| `lib/core/services/app_paths.dart` | Already portable | `getApplicationSupportDirectory()` → `~/Library/Application Support/dev.seanmusic.musicSync/`. Correct on macOS with no change |
| `lib/core/database/app_database.dart` | Already portable | `sqlite3` finds the system `libsqlite3.dylib` |
| `lib/desktop/watcher/folder_watcher.dart` | Needs testing only | `package:watcher`'s `DirectoryWatcher` uses FSEvents on macOS through `dart:io`. FSEvents coalesces differently from inotify and reports at directory granularity — test against a large library and against a rename of a whole album folder |
| **`lib/desktop/intake/music_finder.dart` `_buildRoots()`** | **Potential blocker** | Still entirely Windows: `USERPROFILE` only, `OneDrive`/`OneDriveConsumer`, iTunes-under-Music, and a `C:`–`Z:` drive-letter probe. The Linux audit flagged this and it has not been fixed. macOS needs its own sweep |
| `lib/desktop/intake/vault_layout.dart` | Already portable | Enforces Windows' stricter filename rules as a superset. One macOS wrinkle worth a test: HFS+/APFS normalise Unicode to NFD, so a filename written as NFC reads back decomposed — the dedupe and the "already in library" check must compare normalised |
| `lib/desktop/relay/relay_manager.dart` `_cloudflaredHome` | Already portable | Already `USERPROFILE ?? HOME ?? ''` |
| `intake_service.dart` `freeSpaceOn` | Needs testing only | Already has a POSIX `df -Pk` branch; verify against an APFS volume, where `df` reports shared free space across a container |
| `cleanup_service.dart` symlink resolution | Already portable | Its doc comment already calls out that macOS puts `/var` behind a link |

The macOS `_buildRoots()` wants roughly:

- `$HOME` + `Music`, `Downloads`, `Desktop`, `Documents` — the same
  `_knownFolderNames` list, keyed off `HOME` instead of `USERPROFILE`.
- `~/Music/Music/Media.localized` and `~/Music/iTunes/iTunes Media` — the Music
  app and the old iTunes layout. The direct analogue of the existing iTunes line.
- **`/Volumes/*`** in place of the drive-letter probe, and it is strictly
  better: `Directory('/Volumes').listSync()` enumerates every mounted volume by
  name with no probing and no hardware to spin up. Skip the boot volume's own
  symlink (`/Volumes/Macintosh HD`) since `$HOME` already covers it.
- Skip-list the macOS equivalents of the Windows system-folder list:
  `~/Library`, `/System`, `/private`, and anything inside a `.app` bundle.
- Under §0.3's unsandboxed answer, all of this just works. Under a sandbox,
  only the user-picked folder is reachable and this whole feature collapses to
  an `NSOpenPanel`.

---

## 5. Networking: the LAN server, discovery, and the permission prompt

| Item | Bucket | Notes |
|---|---|---|
| `lib/desktop/server/library_server.dart` (shelf) | Already portable | Binds and serves; needs the entitlement in §0.3 |
| `lib/core/networking/discovery.dart` (UDP beacon) | Needs macOS implementation | Not the code — the *permission*. See below |
| `lib/core/networking/network_info.dart` `broadcastTargets()` | Needs testing only | Uses `NetworkInterface.list()`; macOS reports `en0`, `en1`, plus `awdl0`, `utun*` and `bridge100`. The last three will happily accept a broadcast that goes nowhere. Worth filtering or at least tolerating |
| `subnet_scanner.dart` | Already portable | Written for iOS's broadcast restriction; harmless and useful on macOS |
| `relay_manager.dart` / cloudflared | Needs macOS implementation | §7 |

**The local network prompt is the thing to plan for.** macOS 15 brought iOS's
local-network privacy model to the Mac, and macOS 27 has it. The first time the
app sends to `255.255.255.255` or scans the subnet, the system shows a consent
alert; if the user declines, the beacon and the sweep both silently fail and the
phone never finds the Mac.

Concretely:

- `Info.plist` must carry `NSLocalNetworkUsageDescription`, written in the
  product's voice — something like *"Swayve looks for your phone on this
  network so your library can sync without leaving the house."* An app with no
  string gets denied without a prompt.
- Unlike iOS, macOS needs **no multicast entitlement** — consent is the whole
  mechanism. `subnet_scanner.dart`'s comment about Apple's multicast entitlement
  is an iOS fact and should not be extended to the Mac.
- The denial path needs to be a real state in the UI, not a hang. There is
  already a vocabulary for this — `PRODUCT.md`'s rule that "status is never
  colour-only" — so: a named state, a sentence, and a button that opens
  System Settings → Privacy & Security → Local Network. That deep link is
  `x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork`.
- Test the denial path deliberately: `tccutil reset LocalNetwork <bundle-id>`
  resets the decision so the prompt can be seen again.

---

## 6. The Mac interface: mostly already there

**The correction this section needed.** An earlier draft proposed adding a
fourth `UiConventions` value, `mac`, and triaging all 35 `AppPlatform.isCupertino`
call sites. That was wrong, and reading the code rather than the plan shows why:
**it would make things worse, not better.** Almost every one of those sites is
shaped `if (AppPlatform.isCupertino) { Apple } else { Material }`. A new enum
value that macOS answered to would send all 35 down the *Material* branch —
precisely the opposite of an app that should look like it belongs on a Mac.

What is actually true is better than the plan gave it credit for:

- `AppPlatform.conventions` **already** returns `cupertino` for
  `Platform.isMacOS`, and has done since before this port was considered.
- `app_theme.dart` **already** gives `TargetPlatform.macOS` Cupertino page
  transitions and bouncing scroll physics.
- `AppPlatform.material` **already** resolves to `liquidGlass` on this machine,
  because `_readMajorVersion` handles macOS explicitly and reads 27.
- So `adaptive.dart`'s icon and control choices — `CupertinoIcons.back` over
  `Icons.arrow_back_rounded`, the Cupertino share and overflow glyphs, the
  Cupertino field and button flavours — are **already correct on macOS with no
  change at all**.

The shell picks itself in one line, `app.dart:471`:
`role.isDesktop ? const DesktopShell() : const MobileShell()`. macOS is the
desktop role (§0.1), so it gets `DesktopShell` — the sidebar, the top bar, the
transport, the chrome that never moves — **rendering Apple controls inside it**,
because the widgets underneath are already keyed to `isCupertino`. That is the
"iOS look, desktop layout" combination, and it is the default rather than
something to be built.

Evidence that this was anticipated: `desktop_top_bar.dart:176` already reads

```dart
final label = AppPlatform.isCupertino ? '⌘K' : 'Ctrl K';
```

A Cupertino *desktop* is the only configuration in which that ternary can pick
its first branch. Somebody wrote that line for the Mac.

### The pattern to follow instead: `isMacDevice`

The codebase already solved this exact problem once, for Windows.
`AppPlatform.isFluent` answers "should this look like Windows"; `isWindowsDevice`
sits beside it as a narrow escape hatch for the handful of places that need the
real OS rather than the styling. macOS wants the same shape:

- **`isCupertino` keeps answering "should this look like Apple"** — unchanged,
  all 35 sites keep working, macOS keeps the Apple look for free.
- **A new `AppPlatform.isMacDevice` answers "is this a Mac, where iPhone
  *behaviour* would be wrong"** — for the small number of places where it is.

That is an additive change of one getter plus a few call sites, not a
35-site triage.

### Three things found while doing the above, and not fixed

1. **`CupertinoPageRoute` carries a left-edge back-drag on macOS.** §5.2 of the
   design document says a Mac has no back-swipe, and `_slideRouteFor` hands
   every ordinary push a `CupertinoPageRoute`, which brings the gesture with the
   transition. The transition itself is right and the plan says so. Whether the
   drag is wrong is genuinely arguable — a two-finger trackpad swipe *is* how a
   Mac goes back in Safari and Finder — so this is left as a question rather
   than answered by an agent in passing. Sending macOS to `_fadeSlideRoute`
   instead would lose the Apple curve to fix the gesture, which is the wrong
   trade.
2. **There are no router tests anywhere in `test/`.** Nothing imports
   `app/router.dart`. Every `_sheetRoute` entry point builds a real screen
   wanting `SoundController` plus `PlayerController`, or a controller with a
   one-second ticker, so the harness costs more than the assertion is worth
   today. The cheapest seam, if it is ever wanted, is a `@visibleForTesting`
   accessor on the route decision rather than a fixture for four screens.
3. **`_SegmentPill` in `adaptive.dart` sits in the `excludeSemantics` trap**
   the design system documents twice elsewhere: a `Semantics(button: true,
   excludeSemantics: true)` whose tap lives on an inner `GestureDetector` and
   which carries no `onTap:` of its own, so a screen reader finds a button with
   nothing to press. It is on the Fluent branch, so fixing it changes Windows
   and belongs in its own commit rather than in a macOS one.

### The keyboard and pointer model — the gap running it exposed

Phase 1 put the app on screen, and the first thing it showed was something no
amount of reading the source had surfaced: **the onboarding flow is a phone
layout stretched across a 1600 pt window.** A full-bleed colour panel, three
status dots, a Next button in the bottom-right corner and a Skip in the
top-right. Every one of those is a tap target, and not one of them answers a
key.

That is not an onboarding bug. It is the app's whole interaction model, and a
survey confirms it:

| | Finding |
|---|---|
| `lib/features/onboarding/` and `lib/features/setup/` | **Zero** occurrences of `Shortcuts`, `SingleActivator`, `FocusNode`, `Actions` or `autofocus` — and these are the first two screens a Mac user ever sees |
| Whole app | Only **two** files define a `SingleActivator` at all: `desktop_shell.dart` (the global nav chords) and `sound_tuner_screen.dart` |
| `autofocus` | Five files, all of them text inputs |
| `FocusNode` | Five files, all search or input |

So outside of text fields and nine global nav chords, the app has no keyboard
model. On Windows and Linux that is a shortcoming nobody has complained about.
On macOS it is more exposed, for three reasons that are specific to the
platform rather than matters of taste:

- **Return and Escape are guaranteed on a Mac.** Apple's HIG treats the default
  button responding to Return, and Escape cancelling, as a floor rather than a
  refinement. A dialog that ignores both reads as broken, not as minimal.
- **Full Keyboard Access is a system setting.** System Settings → Keyboard →
  Keyboard navigation makes every control Tab-reachable and draws a focus ring
  around it. An app whose controls are not focusable does not merely lack a
  feature with that switched on — it visibly fails to participate.
- **VoiceOver navigates by focus.** `PRODUCT.md` already commits to respecting
  VoiceOver. Controls that cannot take focus cannot be reached.

**The house rule to adopt once and apply everywhere**, rather than screen by
screen:

1. **Return activates the primary action; Escape dismisses or skips.** Every
   screen with a "continue" and every sheet with a "cancel".
2. **Tab traverses, and the focused control shows it.** A visible focus ring,
   not an invisible focus.
3. **Arrow keys move within a set** — pages, list rows, segmented controls,
   the equaliser bands.
4. **An indicator that maps to a destination is a control.** The three
   onboarding dots should be clickable and Tab-reachable. On a phone they are
   status; on a Mac, anything that shows you where you are should also take you
   there.
5. **Everything clickable has a hover state**, and the pointer says so.
   `hover_tip.dart` and `pressable.dart` already exist for this; the flows
   built for touch simply never used them.
6. **Content has a maximum measure — and the mechanism already exists.**
   `Layout.maxContentWidth(breakpoint)` is defined in
   `design/tokens/app_breakpoints.dart` and already applied by
   `desktop_shell.dart`, the three metadata editors and the now-playing screen.
   The onboarding stretches edge to edge because it renders *outside* the
   shell — it runs before setup, so nothing has wrapped it in the constraint
   the rest of the app gets. So this item is "apply the existing token to the
   pre-shell flows", not "invent a measure". Smaller than it looked from the
   screenshot.

**The first application is cheap, which is the encouraging part.**
`intro_flow.dart` already exposes exactly the right handles — `_next`,
`_leave`, `_index`, `_pageCount`, and a `PageController`. Wrapping the flow in
`CallbackShortcuts` with Return → `_next`, Escape → `_leave`, ← / → →
`_go(_index ± 1)`, and turning `_Dots` into a row of buttons, is on the order of
thirty lines against code that was already shaped for it. Most screens will be
similar: the actions exist and are named, they are simply only reachable by
mouse.

This is the largest genuinely-new piece of work the port has turned up, and it
is worth being clear that it is **not a macOS feature** — it improves the
Windows and Linux builds by exactly as much. macOS is only where the omission
became impossible to miss.

### What actually needs doing

| Task | Bucket | Notes |
|---|---|---|
| **The ⌘ shortcut bug** | Needs macOS implementation | **Verified defect, present today.** `desktop_top_bar.dart:176` advertises `⌘K`, while `desktop_shell.dart:118–125` binds `SingleActivator(..., control: true)` for ⌘K, ⌘, and the nine digits. On a Mac the hint says ⌘K and the chord that works is Ctrl+K. The fix is `meta: AppPlatform.isCupertino` / `control: !AppPlatform.isCupertino` at the three binding sites |
| Bottom-anchored modals | **Done, and smaller than predicted** | Triaged rather than assumed, and the prediction here was wrong in a useful direction. Of ten `isCupertino` sites in `adaptive.dart`, **nine are "Apple look" and correctly need nothing** — the spinner, the switch, the segmented control, the four icons, and, unexpectedly, `showAdaptiveConfirm` and `showAdaptivePrompt`, both of which were **already centred `CupertinoAlertDialog`s** rather than sheets. Only `showAdaptiveMenu` was a genuine bottom-anchored action sheet, and it now raises a centred dialog on a Mac. `router.dart`'s `_sheetRouteFor` was the second: `CupertinoSheetRoute` is the iOS 13 card — parent shrinks, drag down to dismiss — so macOS takes `_slideUpRoute`, the presentation Windows and Linux already ship |
| **Menu bar** | Needs macOS implementation | The one genuinely new surface, because no other platform has one. `PlatformMenuBar` drives `NSMenu` from Dart with no Swift at all. Swayve → About/Settings ⌘,/Quit ⌘Q; Playback → Play-Pause, Next ⌘→, Previous ⌘←; View → the nine destinations. Most of it re-points intents `_shortcuts` already defines |
| **Media keys and Control Centre** | Needs macOS implementation | `MPRemoteCommandCenter` + `MPNowPlayingInfoCenter` in the runner. `NativeNowPlayingBridge.swift` is the precedent — its UIKit half does not port, but the MediaPlayer half is the same framework on both |
| Window chrome | Needs macOS implementation | `NSWindow.titlebarAppearsTransparent` + `.fullSizeContentView`, so the sidebar runs to the top the way Music.app's does. Plus a fixed inset so it clears the traffic lights |
| Minimum window size + frame restore | Needs macOS implementation | `contentMinSize` and `setFrameAutosaveName` in `MainFlutterWindow.swift` |
| `window_frame.dart` | Already portable | Windows-only by design and stays a no-op; the Mac follows the system appearance for free |
| Hover, cursors, tooltips | Already portable | Built for Windows/Linux already, and `isWindowsDevice` correctly keeps the tooltip-crash workaround off the Mac |
| `ios/Runner/`'s UIKit chrome — `SceneDelegate`, `ChromeCoordinator`, `NativeTabBarBridge`, `NowPlayingAccessoryView` (≈90 KB) | Not relevant on macOS | UIKit does not exist here, so none of it ports — **and none of it is missed.** All of it exists to drive a native *tab bar* and the accessory bar above it, which is `MobileShell` chrome. `DesktopShell` never used any of it, so the Windows and Linux builds already run without it. `ChromePolicy` and `ChromeBridge` no-op with no listener attached, which is what they already do on every desktop |
| `ios/SyncActivity` (Live Activity) | Not relevant on macOS | No ActivityKit. Windows and Linux have no equivalent either |
| Haptics | Not relevant on macOS | `haptics.dart` already gates on `isIOS \|\| isAndroid` |
| `motion_backdrop.dart` | Needs a decision | Already excludes macOS. Right default for a fanless laptop (§9); revisit after measurements |

The honest summary of this section: **there is no macOS interface to invent.**
There is a desktop shell that already exists, already draws Apple controls on an
Apple platform, and needs a menu bar, media keys, a titlebar tweak, one
shortcut-modifier fix and a few sheets re-pointed.

## 7. The vendored binaries

### cloudflared — a small, well-defined fix

`tool/cloudflared.lock.json` has `windows` and `linux` entries and no `macos`.
Cloudflare does publish a Mac build at the version already pinned — verified
against the live release:

```
https://github.com/cloudflare/cloudflared/releases/download/2025.2.1/cloudflared-darwin-arm64.tgz  → 200
```

One wrinkle: the Darwin asset is a `.tgz`, where Windows and Linux are bare
executables. `tool/fetch_cloudflared.sh` assumes a bare binary, so a macOS
branch needs one `tar -xzf` step. Beyond that: a `macos` entry in the lock, and
`cloudflared_binary.dart`'s `_candidates()` — which hardcodes
`Platform.isWindows ? 'windows' : 'linux'` for the vendor folder — needs a third
answer. Perhaps an hour of work.

### ffmpeg — the interesting one, and §9's biggest lever

`tool/ffmpeg.lock.json` pins BtbN autobuilds, and **BtbN publishes win64 and
linux64 only. There is no macOS asset to point at.** So the Windows approach
does not extend.

That turns out to be a gift, because bundling a generic ffmpeg is the wrong
answer for this machine anyway. Three options, worst to best:

1. **A third-party static macOS build** (evermeet.cx, osxexperts). Works, but
   the release URLs are less stable than BtbN's and the checksum-pinning story
   is weaker. It also bundles ~80 MB to do one job.
2. **System ffmpeg on `PATH`** — which is what Linux does today.
   `encoder.dart` already yields a bare `'ffmpeg'` as its last candidate, so
   this needs *no code at all*: `brew install ffmpeg` and the Mac transcodes.
   **This is the right Phase 1.**
3. **Encode natively with AudioToolbox.** macOS ships Apple's own AAC encoder —
   the one Music.app uses. Two ways in: pass `-c:a aac_at` to a system ffmpeg
   (it builds the AudioToolbox encoder in on macOS), or drop ffmpeg from the
   transcode path entirely and do it with `AVAudioConverter` in a small plugin.
   Either is meaningfully cheaper per second of audio than libavcodec's
   software `aac`, and the second removes a vendored binary and a subprocess.
   **This is the right Phase 4**, and it is measured, not assumed — see §9.

> **Done.** `tool/cloudflared.lock.json` has a `macos` entry at the same
> 2025.2.1 pin; `tool/fetch_cloudflared.sh` picks its entry and vendor
> directory from `uname` and extracts the Darwin `.tgz`, checksumming the
> archive *before* unpacking; `cloudflared_binary.dart`'s `_candidates()` no
> longer sends a Mac to `linux/vendor/`. `.gitignore` gained
> `/macos/vendor/cloudflared/`.
>
> **And it turned up a pre-existing bug that is not macOS's.** Nothing copies
> either vendored binary next to a built app *except on Windows*, which has
> install rules in `windows/CMakeLists.txt` for both. `linux/` has no vendor
> rule anywhere, and neither does `macos/Runner.xcodeproj`. So on both of those
> the fetched binary is reachable only through the in-checkout candidate — it
> works from `flutter run` and not from an installed app. The script had
> claimed otherwise since before this port. macOS needs an Xcode Copy Files
> phase and Linux needs a CMake `install()`; both are small, and neither is
> done.

| Task | Bucket |
|---|---|
| ~~`macos` entry in `cloudflared.lock.json` + `.tgz` extraction + third vendor-folder branch~~ | **Done** |
| Copy the vendored binary into the built `.app` (Xcode Copy Files phase) | Needs macOS implementation |
| The same gap on Linux (`install()` in `linux/CMakeLists.txt`) | Pre-existing, not macOS's — but found here |
| ffmpeg on `PATH` (Phase 1) | Already portable — verify `encoder.dart`'s probe finds a Homebrew ffmpeg at `/opt/homebrew/bin` |
| `encoder.dart:62`'s "run `tool/fetch_ffmpeg.ps1` or `.sh`" message | Needs macOS implementation | Both scripts are wrong advice on a Mac; the message should say `brew install ffmpeg` |
| AudioToolbox encode path (Phase 4) | Needs macOS implementation |

---

## 8. Updates and distribution

`detectInstallKind()` returns `InstallKind.unknown` for macOS, and
`update_artifact.dart`'s comment says so explicitly. `canSelfInstall` is false,
so today a Mac would see an update and be unable to apply it.

Given §0.4 — no developer account, so no notarization — the honest shape of
this is: **CI builds an ad-hoc-signed `.app`, zipped; the app tells you an
update exists and opens the release page; you replace it by hand.** That is one
step worse than Windows and exactly as good as the iOS sideload path already
documented in `BUILDING.md`.

| Task | Bucket | Notes |
|---|---|---|
| `InstallKind.macApp` | Needs macOS implementation | Detected by `Platform.resolvedExecutable` sitting inside a `.app/Contents/MacOS/` |
| `canSelfInstall` | Needs a decision | **Recommend false to begin with.** A `.app` *can* replace itself — unzip to a temp dir, `ditto` over the old bundle, relaunch — but a botched swap leaves no app at all, and the quarantine flag on the download has to be cleared before the new bundle will launch. Not the first thing to build |
| Update notice copy | Needs macOS implementation | The Mac branch says "a new version is ready" and opens the release page, the way the `.deb`/`.rpm` branch already does. `update_applier.dart` already has a "somebody else installs it" path to join |
| Release artifact naming | Needs macOS implementation | `pickArtifact` matches on filename. Emit `Swayve-<version>-macos-universal.zip` — a zip, not a DMG (§0.4) |
| CI | Needs macOS implementation | `swayve-ci` already runs macOS runners for the IPA and needs **no secrets** for an ad-hoc macOS build. `flutter build macos --release`, `ditto -c -k --keepParent` the `.app`, upload. Free runner minutes, and it keeps the hottest command off this Air (§9) |
| Gatekeeper instructions in the release notes | Needs macOS implementation | Privacy & Security → Open Anyway, or `xattr -dr com.apple.quarantine`. **Not** Control-click → Open, which macOS 15 removed |
| Sparkle, notarization, delta updates | Not relevant yet | All of it presupposes the account §0.4 says does not exist |

## 9. Not heating up the Air

The stated priority, and it deserves its own design rather than a list of
micro-optimisations.

### The constraint

Every MacBook Air, M1 through M5, is fanless. `AGENTS.md` already states the
consequence for the build loop and it holds just as strongly for the app: the
machine cannot shed heat, so its only response to sustained load is to lower
clocks and *stay* lowered. **The metric that matters is not how fast anything
runs, it is how much of the day is spent at full tilt.** A task that takes 90
seconds on three cores is better for this machine than one that takes 40 on ten.

This M5: 4 performance cores, 6 efficiency cores, 8 GPU cores, 2560×1664 at
60 Hz. The E-cores are the whole point — work placed on them costs a fraction of
the power of the same work on a P-core, and macOS will place it there if the
work asks to be background.

### The three heat sources, in order

**1. Transcoding. By a wide margin.** Converting a lossless album to AAC is the
only thing in Swayve that will saturate every core for minutes.

`TranscodeService.maxParallelEncodes` computes `Platform.numberOfProcessors ~/ 2`
clamped to 4. On this machine `numberOfProcessors` is **10**, so it launches
**four** ffmpeg processes — and there are only four P-cores. The heuristic was
written for a symmetric desktop CPU and it is wrong on Apple silicon, because
`numberOfProcessors` counts E-cores that should not be included in that sum.

The fix, and it is small:

```
sysctl hw.perflevel0.logicalcpu   →  4   (performance)
sysctl hw.perflevel1.logicalcpu   →  6   (efficiency)
sysctl hw.nperflevels             →  2
```

On macOS, derive the cap from `hw.perflevel0.logicalcpu` and subtract one:
**3 encoders on this machine, not 4**, and on a base M1 Air (4P/4E, reporting 8)
**3 instead of 4** as well. Leaving a performance core free is what keeps the
interface responsive while a sync runs, which is the doc comment's own stated
intent — *"the computer is someone's computer"* — just measured against the
right number.

Second, and larger: **run the encoders at background QoS**. macOS will schedule
a `QOS_CLASS_BACKGROUND` process onto E-cores and hold it there. For a
subprocess this is one word — launch ffmpeg through `taskpolicy -b`, or set
`POSIX_SPAWN_PROC_TYPE_APP_DEFAULT`/`posix_spawnattr_set_qos_class_np` if the
spawn moves into Swift. A transcode that finishes in five minutes on E-cores
instead of two on P-cores is unambiguously the right trade on a fanless
machine: it never throttles, the fans that do not exist never need to, and the
user is not typing into a stuttering window while it happens.

Third: **use Apple's AAC encoder** (§7). Fewer joules per track than
libavcodec's software `aac`, on the same silicon.

Fourth, and free: **do not transcode what does not need transcoding.** Verify
the sync path skips the encode entirely when the phone will accept the original
file — this is a correctness question with a thermal payoff.

**2. The library scan.** `LibraryScanner._workerCountFor` uses
`Platform.numberOfProcessors.clamp(1, 16)` — ten isolates on this machine, every
core busy. Same fix and same reasoning: cap by performance-core count on macOS,
and let the scan isolates run at `.utility` QoS. A scan is not something anyone
is watching a progress bar for.

Also macOS-specific: an initial scan and Spotlight's own indexer will fight over
the same files. Nothing can be done about Spotlight, but it is worth knowing
when a first-run scan is measured and looks worse than it should.

And prefer FSEvents-driven incremental rescans over full walks. `FolderWatcher`
already exists; the question is whether the desktop controller ever falls back
to a full rescan on a schedule. If it does, that is an all-day background cost
on a laptop.

**3. The idle interface — the one that is easy to miss.** This is a desktop app
someone leaves open. Anything that animates continuously when nothing is
playing costs power all day, and at 60 Hz on a 4.3-megapixel display that is not
nothing.

- `VinylDisc` runs a 12-second rotation on a `SingleTickerProviderStateMixin`.
  Confirm it stops when playback stops and when it is off-screen — a `Ticker`
  that is still running behind an `IndexedStack` page nobody is looking at
  renders a frame every 16 ms forever.
- Same audit for `ScrollingText`, `LevelMeter`, `Confetti` and the poster
  backdrop work.
- **Pause everything when the window is not visible.** Flutter's macOS embedder
  maps window state to `AppLifecycleState`, but *occlusion* — the window is
  open, on screen, and completely covered by another app — is the case worth
  handling explicitly, because it is how a music app spends most of its life.
  `NSWindow.occlusionState` and `NSApplication.didResignActiveNotification`,
  through a small channel, into whatever already gates the tickers. Verify what
  the embedder gives for free before writing any of it.
- Keep `motion_backdrop` off on macOS, as it already is. A continuously decoding
  video behind the player is precisely the wrong thing on this machine.

### Development-loop heat

`AGENTS.md`'s existing rules all still apply, and the macOS runner adds one hot
command to the list:

| Command | Cost on this machine |
|---|---|
| `flutter run -d macos` (debug) | Cheap. One JIT VM, incremental. **This is how to check whether something works** |
| `flutter build macos --release` | Minutes of every core, AOT + Xcode Release, nothing reused between runs. The Mac equivalent of `flutter build ipa`, and the same rule applies: **do not build one to answer a question `flutter run` answers** |
| `flutter analyze --no-pub` | 2–7 s warm, about one core |
| `flutter test --no-pub` | ~46 s, five VMs |
| `flutter clean` | Still the thing not to reach for |

Locally, `flutter config --enable-macos-arm64-only` roughly halves the AOT
compile by skipping the x86_64 slice. Keep universal builds for release, and let
`swayve-ci`'s free macOS runners produce them (§8) — the same argument that
already keeps IPA builds off this machine.

### Measuring rather than guessing

The section above is a set of hypotheses. These are the commands that settle them:

```bash
# Whole-machine power, one line per second — CPU, GPU, and package watts
sudo powermetrics --samplers cpu_power,gpu_power -i 1000

# Per-process energy impact — attributes watts to Swayve specifically
sudo powermetrics --samplers tasks --show-process-energy -i 1000

# Has the machine actually throttled, or does it only feel like it
pmset -g therm

# Which cores the work landed on (P vs E) — the QoS question, answered
sudo powermetrics --samplers cpu_power --show-process-coalition -i 1000
```

Plus Instruments' **Energy Log** and **Time Profiler** templates against a
Profile build, and Flutter DevTools' frame chart for the idle-UI audit — an
idle window should be producing **no frames at all**, not cheap ones.

A useful acceptance bar, to be set properly once there are numbers: idle with
nothing playing draws under a watt of package power and produces zero frames;
playing a track stays on E-cores; a full library sync never sends `pmset -g therm`
past its first warning level.

---

## 10. Testing

`flutter test` runs the whole suite on any platform and already passes here —
1726 tests, 148 files, about 46 seconds. That is the safety net for everything
in §4 and §5 that is pure Dart.

| Task | Bucket |
|---|---|
| Existing suite on macOS | Already portable — already runs |
| `music_finder` macOS root tests | Needs macOS implementation — `_buildRoots` takes `knownOverrides`/`volumeOverrides`, so the sweep is already testable without touching a real disk |
| `sound_engine` macOS unit tests in `macos/RunnerTests` | Needs macOS implementation — the DSP coefficients have a Dart-side canonical spec to check against |
| `integration_test/` on `-d macos` | Needs testing only |
| Two-instance sync test on one machine | Needs testing only — `--dart-define=MUSICSYNC_ROLE=mobile --dart-define=MUSICSYNC_INSTANCE=b` already supports exactly this, and it is how the LAN protocol gets exercised without a second device |
| `flutter analyze` clean | Non-negotiable, as everywhere else in this repo |

---

## 11. Sequence

Each phase ends somewhere it is worth stopping.

**Phase 0 — the spike. Done, and it passed.** See the box in §3. The tap
attaches to `just_audio`'s macOS `AVPlayerItem`, runs, and carries the real
`DspChain` — which is what puts Phase 3 at days rather than weeks, and is why
the phases below are sequenced the way they are.

**Phase 1 — it launches, and it is called Swayve.** `flutter create
--platforms=macos`. The naming and bundle identity of §2 *first*, then
deployment target, entitlements (§0.3), `Info.plist`, icon,
`tool/setup_macos.sh`. No `sound_engine`, so `sound_bridge` degrades through
`MissingPluginException` as designed. Ends with: the app opens, the shell draws,
the database opens, `flutter analyze` and `flutter test` are clean.

**Phase 2 — it is a library.** `music_finder` macOS roots, `/Volumes`, FSEvents
watching, `NSLocalNetworkUsageDescription` and the denial state, the LAN server
serving, ffmpeg from `PATH`, cloudflared vendored. Ends with: a real music
folder scanned, tagged, and a phone paired to this Mac over Wi-Fi.

**Phase 3 — it sounds right.** `sound_engine/darwin/`, the CoreAudio plugin,
crossfade, output-route reporting, device sample-rate matching. Ends with: the
equaliser moves something, and the route label is correct through a headphone
plug and a Bluetooth connect.

**Phase 4 — it is a Mac app.** The ⌘ modifier fix, the menu bar, media keys and
`MPNowPlayingInfoCenter`, transparent titlebar and traffic-light inset,
`isMacDevice` and the few sheets that should not come from the bottom. The
Apple *look* is already inherited (§6), so this phase adds Mac surfaces rather
than restyling anything.

**Phase 4b — it answers the keyboard.** The house rule in §6: Return and Escape
everywhere, Tab traversal with a visible focus ring, arrow keys within a set,
indicators that are controls, hover states on the touch-built flows, and a
maximum content measure. Split out from Phase 4 because it is the one piece of
work here that is not macOS-specific at all — Windows and Linux get the same
improvement — and because it is now the largest new item on the list.
`intro_flow.dart` and `setup_screen.dart` first: they are what a new user meets
before anything else.

**Phase 5 — it is cool.** §9 in full: perf-level core caps, background QoS for
encoders and scan isolates, the idle-frame audit, the AudioToolbox encoder, and
the measurements that prove each of them. Deliberately last, because optimising
before there is something to measure is how the wrong thing gets optimised.

**Phase 6 — it ships.** `InstallKind.macApp`, DMG, the `swayve-ci` workflow,
signing and notarization (§0.4).

---

## 12. What is still open

The four questions this document opened with have three answers and one
finding. Recorded here so the next reader does not re-ask them.

| Was open | Answer |
|---|---|
| §0.4 — Apple Developer account | **No account.** Local development is unaffected; distribution costs one Gatekeeper paragraph in the release notes. §8 is written for it |
| §0.3 — sandbox | **Off**, in both Debug and Release. §4 and §5 assume it |
| §0.1 — which role macOS plays | **Desktop**, as `AppRole`'s doc comment already intended |
| §3 — does the tap attach on macOS | **Yes — measured, not assumed.** 93 process callbacks, 83,514 frames, `DspChain.swift` byte-identical to the iOS copy |

Genuinely still open, and each is a small decision rather than a risk:

1. **The minimum macOS version.** Recommended 14.0. The template's default is
   12.0; 26.0 would be the "Liquid Glass or nothing" answer. Nothing depends on
   this until Phase 1 writes the pbxproj.
2. **Self-updating (§8).** Recommended off at first — the app announces the
   update and opens the release page. Revisit only if replacing the bundle by
   hand becomes annoying in practice.
3. **The untreated first half-second (§3).** Observed on macOS; probably true
   on iOS today as well. Measure iOS before deciding it is a macOS problem.
4. **`motion_backdrop` on macOS (§6).** Off today and recommended to stay off
   for §9's reasons, but `video_player` does support macOS, so this could
   become a setting once there are power measurements to argue from.
