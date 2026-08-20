# Swayve

Drop music into a folder on your PC. Open the app on your phone. The new songs
are there, stored locally, and they keep playing when the PC is asleep, off, or
out of range.

One Flutter codebase, two roles:

| | Windows and Linux | iPhone and Android |
|---|---|---|
| **Role** | Source of the library | Portable copy + player |
| **Owns** | The music folder, the index, a small LAN server | Downloaded audio, playback |
| **Needs the other?** | No | Only to receive new music |

Two roles, four platforms. The two desktops share a codebase and differ where
the operating systems genuinely differ — window chrome, the audio backend, how
a relay tunnel or an encoder binary is found. The phones do the same, most
visibly in what happens when you put the phone in your pocket mid-sync.

No cloud, no accounts, no streaming service. Nothing leaves the local network.

---

## Status

**Verified working** (real audio files, real network, real apps):

- Recursive scan of a music folder with MP3, M4A, AAC, FLAC and WAV
- Tag reading (title / artist / album artist / album / track / disc / duration)
  with a filename-and-folder fallback for untagged files
- Embedded cover art extracted, cached once per album, shown throughout
- SHA-256 per file, so a renamed file is never re-downloaded
- Live folder watching — new music appears without pressing anything
- LAN server, QR + code pairing, UDP discovery, token auth
- Transfer with progress, hash verification of every received file, resume
- Offline playback with the PC process killed
- Shuffle and repeat (off / queue / one), remembered between launches
- Queue you can edit — drag to reorder, swipe to drop, tap to jump — shuffled
  or not, with the album's real order restored when shuffle goes off
- Sleep timer, including "end of this song"
- Now Playing tinted with the cover's own colour, read out of the image — and
  the interface's one accent taken from the same place, so the play button, the
  progress line, the current row and the selected destination are all the colour
  of whatever is on, and travel to the next record's colour when it changes
- Search with recent searches and per-type filters
- Mini player with progress, swipe sideways to change track
- A desktop window composed as a page rather than as a dashboard: a sidebar of
  destinations and recent albums sitting on the canvas, the content raised as a
  panel beside it, an optional now playing panel down the right-hand side, and a
  transport strip across the foot. Home is composed differently there than on
  the phone — a greeting and the library's counts, a shelf of what you were
  listening to with the newest record enlarged, and what has just arrived as a
  table with a column per field rather than as forty two-line rows
- iOS conventions on iOS: back-swipe, action sheets, sheet presentation,
  rubber-band scrolling, collapsing large titles — with Liquid Glass on
  iOS 26+ and the flat blur on older releases
- Windows: dark title bar, and rounded corners plus a Mica backdrop requested
  on Windows 11 (Windows 7/8 can't run Flutter at all)
- Linux: GTK window chrome (native title bar, a 640×520 minimum size, correct
  HiDPI scaling on multi-monitor setups), Material conventions the same as
  Android, and native playback through a vendored GStreamer pipeline — same
  DSP chain, same crossfade behaviour as Windows. Packaged three ways —
  AppImage, `.deb`, `.rpm`
- Android conventions on Android: Material 3 throughout, drawing behind the
  system bars, predictive back, and an ongoing notification carrying the sync —
  which, unlike the iPhone, keeps counting while the app is away
- Metadata editing on the computer, with corrections stored beside the scanned
  data rather than written into the audio files, so a fix reaches every paired
  phone without moving a byte of music. Verified end to end against a real
  server. An album, a single song, or an artist can each be corrected on their
  own, and optional lookups fill in what the tags never had — MusicBrainz for
  releases and recordings, Wikipedia and Wikimedia Commons for an artist's
  biography and photograph, both off until asked for. See
  [Fixing what a library says about itself](#fixing-what-a-library-says-about-itself)
- Download quality profiles — a phone can ask for AAC at 128 / 192 / 256 kbps
  instead of the originals, converted on the computer and cached by source
  hash. Verified against real ffmpeg: a lossless album converts to roughly a
  fifth of its size, the phone checks the converted file's own hash, and it
  then describes what it holds rather than what the computer holds. See
  [Fitting a library onto a phone](#fitting-a-library-onto-a-phone)
- A storage ceiling on the phone, with least-recently-played eviction that
  shows what it will remove before removing it
- A sync that can be stopped and picked up. Stop reaches the transfer that is
  in flight rather than waiting for it to finish, the queue is written down
  after every song, and closing the app pauses the run instead of losing it —
  so reopening continues at "431 of 700" and the half-received song resumes
  from the byte it stopped at. See [Stopping and resuming](#stopping-and-resuming)
- Pairing that says so the moment it works, followed by one sheet asking how
  this phone should sync — quality, a storage limit, and whether to keep itself
  up to date — with the real size of the real library in front of you
- Quality read from each file's own headers — FLAC `STREAMINFO`, WAV `fmt `,
  and an MP4 box walk that tells ALAC from AAC, so "Lossless" means the bits
  say so rather than the extension implying it
- Windows reports the real output device and its mix rate through Core Audio,
  Android does the same through `AudioManager`, and Linux through
  `GstDeviceMonitor` — all three follow it when you plug something else in
- A whole signal chain — level, ten bands, headphone crossfeed, safety limiter —
  designed in Dart and run natively, per output device, and a short listening
  test that sets it up by ear rather than by asking you to read a graph

**Partly verified**: the sound engine. On Windows it is confirmed working
against real hardware — playback, queue advancement, device detection, and the
chain measured at +6.000 dB where it should be with crossfeed and the limiter
behaving as designed. Linux runs the same chain over a vendored GStreamer
pipeline and has been validated end to end through the real app UI — track
load, playback, position advancement, no crashes — but only under WSLg, whose
audio path is a virtualised RDP sink rather than real ALSA/PipeWire/PulseAudio
hardware; a real Linux machine with real speakers hasn't confirmed it yet.
**Neither phone has run the chain on a device**: the iOS audio tap and
Android's ExoPlayer audio processor both build, and nothing more has been
checked. The listening test has not been taken on real hardware either. See
[Sound](#sound).

**Runs on a real iPhone**: the IPA has now been installed and used. Pairing,
discovery and a full 700-song transfer over the LAN all worked. That first run
is also what prompted the quality profiles above — the whole library arrived at
full size, which is more of a phone than a music library should ask for.

**Android has only run on an emulator.** The APK builds in CI, installs, and
draws itself correctly; the sync notification and its foreground service were
watched doing their job, and the output device and sample rate come back right.
What no emulator can tell you is whether a real transfer over real Wi-Fi behaves
— so pairing and a full library run are still unproven there.

Automated coverage: `flutter test` runs 292 tests, including a full
scan → serve → pair → transfer → verify → restart → play-offline pass over
genuine tagged audio files, colour extraction checked against real generated
covers, the accent swept around the whole hue circle for contrast on the canvas
and then followed from a seed through the theme to the widget that paints it,
the whole signal chain checked against an executable reference — flat
mono through crossfeed bit for bit, nothing past the limiter's ceiling, a
bypassed chain returning the samples untouched — the encoder exercised against
real ffmpeg over generated audio, a
metadata correction followed from the computer to the phone over a real HTTP
server, an artist's biography and photograph followed the same way with their
attribution intact, a transfer interrupted mid-file against a deliberately slow
server and then resumed by byte range, and the database upgrade checked for
losing nothing.

---

## Quick start

Producing installable builds — `.exe`, AppImage/`.deb`/`.rpm`, `.ipa`, `.apk` —
is covered separately in **[BUILDING.md](BUILDING.md)**. The short version: the
Windows build is a single command, Linux is a single command plus a system
GStreamer dependency, the IPA is built on a GitHub Actions macOS runner because
Apple's toolchain can't run on Windows, and the APK is one command with nothing
to sign and nothing that expires.

### Windows

```powershell
flutter run -d windows
```

Requires Visual Studio 2022 Build Tools with the "Desktop development with C++"
workload (Flutter's standard Windows requirement; SQLite is compiled from source
through Dart's native-assets hooks, so the toolchain is not optional).

1. Choose your music folder when prompted.
2. Go to **Sync → Pair phone**. A QR code and a 6-character code appear.

### Linux

```bash
sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  liblzma-dev libstdc++-12-dev build-essential \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-pulseaudio
flutter config --enable-linux-desktop   # once, if not already on
flutter run -d linux
```

The `apt` packages cover Flutter's own Linux desktop toolchain, a C++ compiler
for SQLite's native-assets build, and the GStreamer development headers the
sound engine links against — swap `apt install` for `dnf install` /
`pacman -S` with the equivalent package names on Fedora/Arch. Package names for
those distros aren't pinned here yet; see
[docs/linux-wsl-development.md](docs/linux-wsl-development.md) for exactly what
was verified and where.

1. Choose your music folder when prompted.
2. Go to **Sync → Pair phone**. A QR code and a 6-character code appear.

**Developing inside WSL2/WSLg** works and is documented in
[docs/linux-wsl-development.md](docs/linux-wsl-development.md) — but it's a
development convenience, not proof the app works on native Linux. Install
Flutter *inside* WSL rather than pointing at a Windows-side SDK (the SDK's
shell scripts have CRLF line endings and fail under `bash`), and don't trust
WSLg's virtualised audio sink or its default NAT networking (which hides the
app from your real LAN, breaking phone pairing) as validation of either. Build
and run the app itself the same way as any other Linux machine, per above; the
WSL doc only covers the differences worth knowing about.

### iPhone

```bash
flutter run -d <your-iphone>
```

1. Tap **Connect**, scan the QR code.
2. Sync starts automatically; after that, new music arrives whenever you open
   the app near your computer.

### Android

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
flutter run -d <your-android>
```

The `JAVA_HOME` line is not optional if the system Java is 8 — the Android
Gradle Plugin needs 17 or newer, and Android Studio ships one. `flutter doctor`
will complain about missing command-line tools; Gradle does not need them.

Then as above: **Connect**, scan the QR code. Android asks once for permission
to post notifications — that is the sync's progress display, and refusing it
costs nothing but the display.

---

## Architecture

```
lib/
├── main.dart                    Bootstrap: role detection, storage, DI, error screen
├── app/
│   ├── app.dart                 Provider graph + shell selection
│   ├── router.dart              Push helpers and page transitions
│   ├── shell/                   DesktopShell (sidebar, top bar, panel) /
│   │                            MobileShell (tabs)
│   └── theme/                   tokens.dart, app_theme.dart, responsive.dart,
│                                platform.dart (Cupertino / Fluent / Material)
├── design/                      The design system: tokens, theme, components.
│                                One barrel import; docs/DESIGN_SYSTEM.md
├── core/                        Shared by both roles
│   ├── models/                  Track, Album/Artist grouping, devices, sync status
│   ├── database/                SQLite schema + typed accessors
│   ├── networking/              Wire protocol, discovery, subnet scan, interfaces
│   ├── services/                Role, paths, identity, LibraryStore, PlayerController,
│   │                            queue ordering, artwork palette, AccentController
│   │                            (which colour the interface is wearing), sound +
│   │                            Live Activity / notification bridges, borrowed
│   │                            background time, secret_store.dart (Keystore)
│   ├── utils/                   Hashing, formatting, haptics, external_url.dart
│   │                            (hand over to a browser, or stay in the app)
│   └── widgets/                 What predates design/: adaptive.dart,
│                                in_app_browser.dart, and the buttons, inputs
│                                and cards unmigrated screens still use
├── desktop/                     Windows and Linux
│   ├── scanner/                 Isolate scan + metadata extraction
│   ├── watcher/                 Debounced folder watching
│   ├── server/                  shelf API + pairing
│   ├── metadata/                Corrections + MusicBrainz / Cover Art Archive
│   ├── transcode/               ffmpeg lookup, encoding, cache
│   └── desktop_controller.dart
├── mobile/                      Phones only (iOS + Android)
│   ├── connection/              HTTP client with typed failures
│   ├── sync/                    Diff by hash, download, verify
│   ├── storage/                 Size ceiling + least-recently-played eviction
│   └── mobile_controller.dart
└── features/                    home, library, albums, artists, search,
                                 player, metadata, sync, pairing, settings
```

Adding a platform is `flutter create --platforms=...` plus however much of the
platform edge doesn't already exist: the role split itself is behavioural
(`AppRole`), not structural, and both Android and Linux proved that half of it.
`AppRole` resolved Android to the mobile experience and Linux to the desktop
one with no argument, and not one screen, model or wire format changed for
either — but the tree above did move, and the honest summary both times is
**the shared code was ready and the platform edges were not**:

* Android: `core/services/secret_store.dart` and
  `core/widgets/in_app_browser.dart` are new, and `device_identity.dart`,
  `external_url.dart`, `sound_bridge.dart`, `sound_controller.dart`,
  `background_time.dart`, `sync_activity.dart`, `tokens.dart` and `main.dart`
  all grew an Android branch. The native half is four Kotlin files in
  `android/` — a `dataSync` foreground service and a progress notification
  where iOS has borrowed background time and a Live Activity, an Android
  Keystore for the pairing token, and a `MainActivity` that has to extend
  `AudioServiceActivity` — plus, in `packages/sound_engine/android/`, a
  vendored ExoPlayer with the signal chain in its audio sink, where iOS reaches
  the same audio with a tap.
* Linux: almost nothing needed a new branch, because it is a second desktop
  rather than a third shape — `AppPaths`, the database, the sync server,
  discovery and the plugin runtime were already OS-agnostic `dart:io`/
  `path_provider` code with no Windows assumption baked in. What needed real
  work was native: `linux/runner/my_application.cc` (GTK window chrome — title,
  a 640×520 minimum size, an app icon set at startup), and
  `packages/sound_engine/linux/` — a vendored GStreamer player, the same "own
  the player" pattern Windows and Android use rather than iOS's cheaper tap,
  because neither platform's stock player exposes a filter seam. The relay
  tunnel (`cloudflared_binary.dart`) and the transcoder (`encoder.dart`) also
  grew a Linux branch alongside their existing Windows one, each fetched by a
  `.sh` sibling of the existing `.ps1` script — see
  [tool/fetch_ffmpeg.sh](tool/fetch_ffmpeg.sh) and
  [tool/fetch_cloudflared.sh](tool/fetch_cloudflared.sh).

See [BUILDING.md](BUILDING.md#what-android-does-differently) and
[docs/linux-port-audit.md](docs/linux-port-audit.md) for the full inventories
behind both summaries.

### The rule that makes it work offline

`PlayerController` resolves a track to its **local file whenever one exists**.
Streaming from the computer is a fallback for songs that haven't finished
syncing — never a requirement. Kill the PC and everything downloaded still
plays.

### The queue is ours, not the audio backend's

`PlayerController.queue` is the running order — literally the sequence handed
to `just_audio`, which is always told shuffle is off. Shuffling reorders that
list here and keeps the untouched sequence beside it, so turning shuffle off
brings the album back.

Delegating shuffle to the platform is the obvious alternative and it costs more
than it saves: the queue can't be reordered while shuffled (the order isn't
yours to rearrange), "Up next" has to interrogate the backend to find out what
actually plays next, and behaviour splits across backends that implement
shuffle differently — or, like a bare `just_audio` fallback, not at all. Owning
it makes the ordering rules plain Dart, which is also why they can be tested
(`core/services/queue_order.dart`) without an audio device.

---

## Platform conventions

The palette, type scale and spacing are the same everywhere — the app should
look like itself on all four. What changes is *behaviour*, because that is
what makes software feel imported from another platform when it's wrong.

`lib/app/theme/platform.dart` decides, and there are three answers, not four:
Cupertino on Apple, **Fluent on Windows**, Material for anything else — which
in practice means Android and Linux. `AppPlatform.isFluent` is the only gate
in the adaptive widgets (`core/widgets/adaptive.dart`), so a build that isn't
on Windows falls straight through to the same Material dialog, switch and
spinner Android already uses — Linux didn't need a fourth branch anywhere in
that file, only in the two places (window chrome, the audio engine) that reach
outside Flutter's own widget tree entirely.

| | iOS | Android | Windows | Linux |
|---|---|---|---|---|
| Navigation | tab bar | tab bar | WinUI `NavigationView` | same sidebar, Material-styled |
| Push | `CupertinoPageRoute` + edge back-swipe | fade & slide, predictive back | fade & slide | fade & slide |
| Present | `CupertinoSheetRoute`, drag to dismiss | bottom sheet | slide up | slide up |
| Menus | action sheet with its own Cancel | bottom sheet | bottom sheet | bottom sheet |
| Confirm | `CupertinoAlertDialog` | `AlertDialog` | `ContentDialog` | `AlertDialog` |
| Switches | `CupertinoSwitch` | `Switch` | `ToggleSwitch` | `Switch` |
| Messages | snackbar | snackbar | `InfoBar` | snackbar |
| Overscroll | rubber band | clamp + glow | clamp + glow | clamp + glow |
| Spinner | spokes | `CircularProgressIndicator` | `ProgressRing` | `CircularProgressIndicator` |
| Titles | large, collapsing on scroll | static | static | static |
| Chrome | translucent, content passes under | edge to edge, behind the system bars | opaque | opaque, native GTK title bar |
| Back | chevron | arrow | arrow | arrow |

Icons stay Material's *rounded* set on all four. It sits close enough to SF
Symbols to pass, and a half-converted mix of two icon families would look worse
than either one; only the back affordance is swapped, because iOS never uses a
left-pointing arrow for it.

### Material You, and where it stops

The accent is deliberately not the wallpaper's, and it used to be. Android 12
and later hand out a palette derived from whatever the phone has behind its
icons, `dynamic_color` reads it, and `AppColors.adoptSystemPalette` took the
accent out of it before the first frame. Both of those are gone.

They went because a brand colour that is different on every phone is not a
brand colour. Signal Blue is what makes a screenshot of the Android build
recognisably the same application as the Windows one, and Material You is an
interaction and platform foundation rather than this product's identity.
Android still gets its dynamic colour everywhere the *system* draws — the media
notification, the lock-screen controls — which is exactly where it belongs,
because those are the platform's surfaces and not the app's.

The idea the wallpaper accent was reaching for turned out to have a better
answer anyway: the interface takes its one colour from the **record playing**,
on all four platforms. See [Design system](#design-system).

The surfaces are untouched by any of this and stay the same near-black
everywhere, because they are what lets album artwork carry the colour of the
interface; a tinted background would compete with the one thing the screen
exists to show.

### The chrome never moves

Both shells follow the same rule, and it is the one that makes the player feel
like part of the app rather than a screen you visit: **opening something routes
*inside* the shell.** Each phone tab and each desktop sidebar destination owns a
[`Navigator`](lib/app/shell/) of its own, so walking into an album, an artist or
settings leaves the player and the navigation exactly where they were. Pushing
onto the root navigator instead would cover the whole window and take the player
with it.

Only two screens deliberately break out to the root navigator — Now Playing and
pairing — because covering everything is the point of a modal.

That splits navigation in two, which `AppNavigator` encodes directly: `_push`
for destinations that live inside the shell, the root navigator for the modal
pair. It also means a modal can send you *into* the shell — "Go to album" from
inside the player dismisses the sheet and lands on the album with the mini
player still docked, rather than stacking an album on top of a player that is
somehow still open behind it.

**Playing something raises the player, on the phone only.** Pressing play is a
request to listen to something, and every music app on the platform answers it
by showing you what is playing; starting audio silently behind a list reads as
a bug even though nothing went wrong. Swiping the player down leaves the song in
the bar above the tabs. The desktop does the opposite and deliberately so — its
transport strip is always visible, so it has already answered the question.

### iOS 26 and Liquid Glass

iOS 26 replaced the flat translucency of the previous decade with Liquid Glass.
Shipping one to the other's OS is wrong in both directions — glass on iOS 18
looks gaudy, flat blur on iOS 26 looks unmaintained — so the material is chosen
at **runtime** from the major OS version, parsed out of
`Platform.operatingSystemVersion` rather than by adding a plugin for one
integer. An unknown version falls back to the flat blur: the survivable
mistake.

Flutter 3.44 ships no Liquid Glass widget, so `core/widgets/liquid_glass.dart`
builds it from the four observable properties of the real material: blur,
**saturation of the backdrop** (glass amplifies colour rather than washing it
out — the biggest departure from iOS 18), a **specular rim** that is brightest
where light would strike and fades around the curve, and Apple's **continuous
corners** via `RSuperellipse`.

It does **not** refract. Real Liquid Glass bends what is behind its edges,
which needs a fragment shader sampling the backdrop. That is the one visible
gap, and the place to start if this is taken further — or to delete outright
once Flutter ships the material itself.

### Windows and WinUI

The Windows controls are the real ones, from `fluent_ui` — a navigation view,
toggle switches, content dialogs, info bars and progress rings — rather than
Material widgets painted to look like them. They arrive wearing this app's own
palette: `lib/app/theme/fluent.dart` builds the WinUI theme out of the same
tokens everything else uses, so a Fluent control sitting beside one of the app's
cards agrees with it instead of turning up in Microsoft's default blue.

Two decisions worth knowing about:

* **`FluentTheme` sits inside `MaterialApp`, not instead of it.** A `FluentApp`
  would leave every screen the two halves share without the `Material` ancestor
  those widgets require. The Fluent theme is inserted in the app's `builder`,
  which is enough for WinUI's controls and costs the shared screens nothing.
* **Every `fluent_ui` import is prefixed.** It and `material` both export
  `Colors`, `Card`, `Divider`, `IconButton`, `Slider`, `Tooltip` and
  `showDialog`; importing both unprefixed is a wall of ambiguity errors, and
  hiding names one at a time rots the moment the package adds another.

`--dart-define=MUSICSYNC_UI=cupertino` still forces the Apple layout on a
desktop, which is the only way the iOS interface gets looked at at all — and
`=fluent` or `=material` force the other two.

**Windows 7 and 8 cannot run this app.** Flutter's own version validator lists
majors `6`, `7` and `8` as unsupported, so styling for them would be code that
can never execute. The ladder starts at Windows 10.

Windows 11 still reports itself as `10.0`, so the *build number* is the only
thing that separates the two — 22000 is Windows 11, 22621 is 22H2 where Mica
became documented API rather than an undocumented attribute.

The native runner (`windows/runner/win32_window.cpp`) asks for what the running
Windows actually supports, and every call is allowed to fail so an older
release simply keeps its own window:

| | Windows 10 | Windows 11 21H2 | Windows 11 22H2+ |
|---|---|---|---|
| Title bar | follows the app's ground | follows the app's ground | follows the app's ground |
| Corners | square | rounded | rounded |
| Backdrop | none | Mica (legacy attribute) | Mica (`DWMWA_SYSTEMBACKDROP_TYPE`) |

The title bar follows **the app's** ground rather than the system's. Windows
takes a frame's brightness from `AppsUseLightTheme` and gives an application no
way to say it has chosen otherwise, so the choice arrives the other way: the
runner exposes `dev.seanmusic.music_sync/window`, and `WindowFrame` sends the
brightness down from below `MaterialApp` — which is the only place
`ThemeMode.system` has actually been resolved into one of the two grounds.

This used to be a flat "always dark", which was right while the product was
dark-only and wrong in both directions once it had a light ground.

One caveat, and it is Windows' rather than ours: with **Show accent colour on
title bars** switched on, DWM paints the caption in the accent colour and the
brightness attribute stops being visible. The app still sets it correctly; the
user has simply asked for something else.

Two things this does **not** achieve, stated plainly because the code looks
like it should:

* **Mica is barely visible.** Flutter's Windows surface is opaque, so a system
  backdrop can only show in the title bar. The attribute is set because it is
  correct and free, and it starts working if the client area ever becomes
  translucent.
* **The accent colour beats Mica.** With "Show accent colour on title bars"
  enabled, Windows paints the title bar with the accent and none of this shows
  there either.

There is no WinUI here in the literal sense — Flutter draws its own widgets and
cannot host native WinUI controls, exactly as it cannot host real UIKit ones.
What is native is the window itself: frame, corners, backdrop.

### Linux and GTK

`linux/runner/my_application.cc` matches the Windows runner's contract rather
than reinventing it: a native title bar reading "Swayve", a default size of
1360×840, and the same 640×520 minimum floor — set through
`gtk_widget_set_size_request` where Windows uses `WM_GETMINMAXINFO`. HiDPI and
multi-monitor scaling needed **no runner code at all**: GTK/GDK already
rescale per monitor using the compositor's own integer scale factor, where
Win32 needs the runner to handle `WM_DPICHANGED` by hand.

`WindowFrame` and the Mica/DWM brightness bridge are already gated to
`TargetPlatform.windows` and simply no-op everywhere else, so nothing needed
replicating for Linux there — GTK theming (light/dark via
`gtk-application-prefer-dark-theme` and the desktop environment's own theme)
is a different model entirely, not a port target. The same is true of the
things Windows itself doesn't have yet: no tray icon, no OS notification
integration, no media-session/lock-screen controls exist on *either* desktop
platform today, so Linux isn't catching up on anything there — only Windows
and Linux would both need it built, if it ever is.

### Looking at any of it from one machine

Both Apple materials and both Windows generations can be forced, which for the
Apple half is the only way it gets checked before someone sideloads an IPA —
Android needs none of this, since running the real thing is one command:

```powershell
# iOS 26, Liquid Glass
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile `
  --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=26

# iOS 18, flat blur
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile `
  --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=18

# Pretend to be Windows 10
flutter run -d windows --dart-define=MUSICSYNC_WINBUILD=19045

# The Material layout Android really uses
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile `
  --dart-define=MUSICSYNC_UI=material
```

The Windows *build* override only affects what the Dart side draws. The window
frame is set by the native runner from the real OS and cannot be faked. Nor is
`MUSICSYNC_UI=material` the same as running on Android: it gets you the layout
and the conventions, but not the system bars, the notification or the
equaliser, all of which need the real platform.

The same overrides work unchanged from Linux — swap `-d windows` for
`-d linux` and the backtick line-continuation for bash's `\`:

```bash
flutter run -d linux --dart-define=MUSICSYNC_ROLE=mobile \
  --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=26
```

`MUSICSYNC_UI=material` needs no override at all there — Linux already draws
the Material layout by default, since it isn't Windows and `AppPlatform.isFluent`
is the only thing that would say otherwise.

---

## Fixing what a library says about itself

A personal collection is full of `Trak 1`, `Unknown Artist`, and albums split in
two because half the files spell the band differently. The computer owns the
library, so the computer is where that gets corrected — and every paired phone
picks the correction up on its next sync.

### Where corrections live

**Not in your audio files.** They go into a `track_edits` table beside the
scanned data, and reads join the two so the correction wins. Three reasons, in
order of how much they'd hurt:

- **A tag rewrite changes the file's hash**, and the hash is how a phone knows
  it already has a song. Fixing one album's name would otherwise cost a
  re-download of that album on every paired device — for a change that alters
  no audio at all.
- **A mistake can't damage anything.** The files are the only copy of the music;
  the index is the app's own record of it, and it can be rebuilt from scratch.
- **Reverting is real.** "Use the files' tags" deletes a row, and the original
  is simply there again, because it was never overwritten.

The overlay is keyed by **content hash**, not by track id. That means a
correction survives renaming the file, moving it to another folder, a rescan
that rewrites every row, and the "Rebuild library" button that throws away every
id in the database. What it does *not* survive is the audio itself changing —
a different recording at the same path has no claim on a correction made about
the old one.

The catch, stated plainly: corrections are Swayve's, not the files'. Open
that folder in another player and it still shows the old tags.

### Where corrections come from

Typed in, or taken from **[MusicBrainz](https://musicbrainz.org)** — the open
music encyclopaedia that Picard, beets and Lidarr all read from, whose core data
is public domain. No key, no account, nothing to agree to.

Two obligations come with using a donated service, and both are honoured in the
client rather than left to the caller: **one request per second**, serialised so
concurrent callers queue rather than firing together, and a **User-Agent that
identifies this app** and how to reach whoever runs it. Ignoring either gets an
IP blocked, which would be this app's fault and its user's problem.

Nothing is applied without being shown first. A search returns every pressing —
the 1959 US CD, the 2004 DualDisc, the 2016 reissue with twenty-one tracks — and
the one whose track count matches yours is flagged, because that is the fastest
way to tell which record is actually on your shelf. Tracks are then paired **in
playing order**, not by title: the whole reason someone reaches for this is that
the titles are wrong.

Cover art comes from the **Cover Art Archive** for albums that have none.

**Fingerprinting is deliberately left out.** AcoustID and Chromaprint are the
natural companions here, and the ffmpeg this app already ships can generate the
fingerprints. But fingerprinting means uploading a description of your audio to
a third party, and it only helps files whose tags are too poor to search with —
a much smaller problem than the cost of turning this into an app that sends your
library away. Searching by tags a file already has needs no key and reveals
nothing a web search wouldn't.

Like the update check, the lookup is **off until you ask for it**, and the first
time you press the button it says exactly what it is about to send.

### One album, one song, one artist

Three editors, because the mistakes come in three sizes. An album arrives with
the band misspelt on every track and no year at all — that is the album editor,
one screen for the whole record so the fix is typed once rather than twelve
times. One file in the middle of it is called `trakc 03` — that is the song
editor, reached from the song's own menu, so fixing it does not mean opening a
screen offering to rewrite the eleven around it. Its lookup asks MusicBrainz for
*recordings* rather than releases, and takes only what a recording can honestly
speak for: the title, the performer, the release it was found on and that
release's year. Not the track number — a recording sits at a different position
on every record that carries it, so a number taken from there is a fact about
somebody else's pressing.

### Artists, and where their photographs come from

An artist had nothing behind their name: a heading, a count, and an album cover
standing in for a portrait. They now have a profile of their own — a name, a
biography and a photograph — stored in its own table, because artists are worked
out from the tracks every time the library is read and there is no artist row for
anything to hang off.

It can all be typed. It can also be filled in from **Wikipedia** for the text
and **Wikimedia Commons** for the picture, with Wikidata underneath deciding
which "Bush" is the band and which is the president. Candidate articles are
always shown before anything is applied, for exactly that reason, and a field
written by hand is left alone by any later lookup.

**The licence is not optional, and it shapes the design.** Wikipedia's text is
CC BY-SA: showing it obliges the app to say where it came from and to link the
article, so every profile stores a source label *and* a source URL, both travel
to the phone, and the attribution line is printed under the biography on both
halves of the app. A Commons photograph carries its own terms, individually —
one is CC BY-SA and needs its photographer named, the next is public domain and
needs nothing — so the credit and licence are read from the file's own metadata
when it is downloaded, stored beside the image, and shown wherever it is. Text
or a picture with the credit quietly dropped is not a tidier interface; it is a
licence breach, and the phone is where a person actually reads it.

Like every other lookup here, this one is off until asked for, and it is gated
separately from the MusicBrainz one — a different organisation receiving
different information deserves its own answer.

---

## Fitting a library onto a phone

Copied byte-for-byte onto a phone that also holds photos, apps and messages, a
library is most of the space someone has — and a library only grows while a
phone does not.

Every streaming service solves this the same way, and this app now does too:
store **one lossy copy per song, encoded once, at a rate the listener chose**.

| | Codec | Offline tiers | Default |
|---|---|---|---|
| Apple Music | AAC-LC | 256 kbps | 256 |
| Spotify | Ogg Vorbis | 24 / 96 / 160 / 320 | 160 |
| Here | AAC-LC | 128 / 192 / 256, or the originals | **256** |

**Why AAC and not Opus.** Opus is the better codec at these rates and Vorbis is
what Spotify ships, but iOS plays neither through AVFoundation — Opus only from
iOS 17 and only in MP4, Vorbis not at all. Spotify gets away with it by carrying
its own decoder. AAC is understood by AVPlayer, ExoPlayer and the Windows audio
graph without anyone shipping anything.

**The rule the services don't need.** Their catalogue is encoded from masters,
so they never re-compress something already compressed. A personal library is
full of MP3s that were lossy long before this app saw them, and re-encoding one
of those spends a second generation of loss. So the default converts **lossless
sources only** — FLAC, ALAC and WAV become AAC while MP3s and AACs travel
untouched. The lower two settings will re-encode lossy files, and say so on the
setting itself.

Measured against a real 724-song library — 626 MP3s, 46 WAVs, 34 FLACs, 18 AACs:

| Setting | On the phone | Saved | Files converted | Compressed twice |
|---|---|---|---|---|
| Original files | 6.70 GB | — | 0 | no |
| **High (AAC 256)** — default | **4.42 GB** | **34%** | 80 | **no** |
| Balanced (AAC 192) | 3.00 GB | 55% | 473 | yes |
| Space saver (AAC 128) | 2.30 GB | 66% | 484 | yes |

Two things in that table decided the design, and neither was obvious from
first principles:

- **80 files out of 724 hold 41% of the bytes.** The WAVs and FLACs are 11% of
  the songs. That is why the default can return a third of the space without
  touching a single already-lossy file — and it is a typical library shape, not
  a quirk of this one.
- **A 256 kbps target leaves ordinary MP3s alone.** Almost nobody's are above
  320, so nothing clears the "is it worth a generation of loss" margin. A
  lossless-only tier at 192 therefore saved 36% against High's 34% — a rounding
  error for a whole extra setting. That is why the middle tier converts
  everything at 192 instead, where it is worth a real 55%.

### Where the conversion happens

On the computer, once, into a cache keyed by **source hash + profile**. Keying
on the hash rather than the path means retagging or renaming a file never throws
away its encode, and changing its audio always does. The second phone, and the
re-download after a wipe, are then instant rather than another evening.

Encoding is far slower than the LAN it feeds — several seconds a song against
well under one to transfer it — so the phone asks about the next few songs while
the current one is still coming over. The computer runs up to four encoders at
once (never more; it is still someone's computer), and the two costs overlap
instead of adding up.

Cover art is deliberately **not** embedded in converted files. The phone already
caches one image per album and shows it everywhere, so a copy inside each of an
album's twelve tracks would be the same picture stored twelve times.

Output is bit-exact — no encoder name, no timestamp — so clearing the cache
rebuilds identical files rather than changing every hash and making every phone
re-download a library it already has.

### Storage limits

The other half of Apple's answer is **Optimize Storage**: it removes downloads
you haven't played when space runs short. The shape here is deliberately the
other way up. Apple's is a *floor* — "keep at least 4 GB" — measured against
free space, so the same setting behaves differently on a full phone than an
empty one and nobody can predict when it will act. This is a *ceiling*: music
may use this much, and when a sync would exceed it the songs played longest ago
go until it fits.

One number, one meaning, and a screen that shows exactly what would be removed
before removing it. Off by default, and automatic removal is a separate switch —
deleting someone's music to make room for other music is a reasonable thing to
want and an unreasonable thing to assume.

### Staying honest about it

The app already counts how many times your music gets compressed on the way to
your ears, and a converted download is a new place that count can go up. So the
phone stores what *it* is holding — codec, bitrate, and which profile produced
it — separately from what the computer has:

- Now Playing and the quality card describe the local file. A phone showing
  "Lossless" over something it converted would be the one lie this app has gone
  out of its way not to tell.
- The same card also says what the computer still has, because that is the
  reassuring half.
- The signal-path row goes to three stages, not two: a file can be compressed
  when it was made, again when it was converted to fit, and once more by a
  Bluetooth link.
- Storage totals add up local sizes. Counting the computer's would show a figure
  no amount of deleting could ever make true.
- Bitrates are **measured from the finished file**, not copied from the request.
  A 192 kbps target is a ceiling the encoder is free to come in under, and it
  often does.

### Stopping and resuming

A 700-song library is tens of minutes of transferring, and in tens of minutes a
phone gets locked, put in a pocket, or has the app killed outright to reclaim
memory. Two things follow from that, and both were wrong.

**Stop has to reach the transfer.** A flag checked between songs cannot
interrupt the song — and the song is the part that takes the time. Worse, at a
converting quality the phone spends much of its wait on a request the computer
answers only once it has finished encoding, with nothing on the wire to
interrupt at all. So the request is now torn down where it stands: the socket is
aborted, whatever arrived is flushed to the partial file, and the button says
"Stopping…" rather than looking ignored. The interrupted song goes back to *not
here yet*, never to *failed* — nobody did anything wrong.

**Closing the app pauses a run; it does not lose it.** The queue is written to
the database after every song, so a relaunch continues the same run with the
same count rather than working out what is missing from scratch and starting at
one. The partial file is resumed by byte range, so continuing costs the rest of
one song instead of the whole of it.

**Leaving the foreground is where the two phones stop agreeing**, and the app
does not pretend otherwise. The Dart side asks one question — *may I keep
going?* — and believes the answer.

On **iOS** the answer is "for about thirty seconds". `beginBackgroundTask`
borrows that much and no more; the sync carries on inside it and stops cleanly
when iOS calls the loan in. Stopping is deliberate, and it is the opposite of
what it looks like: iOS suspends a backgrounded app within seconds, a transfer
suspended mid-socket comes back as a broken connection, and the app would
report the computer as unreachable and then start again. Stopping on the way
out keeps everything. (While music *is* playing none of this applies — the app
stays alive under the audio background mode and the sync is left alone.)

On **Android** the answer is simply yes. A `dataSync` foreground service has no
clock on it, so the transfer genuinely continues and the count keeps climbing
while the phone is in a pocket. Nothing is ever paused for backgrounding, and
`backgroundTimeExpiring` is never sent, because there is no time to expire.

That difference is not cosmetic, and getting it wrong cost a bug: the app used
to mark the run "paused by backgrounding" on the way *out*, before it knew
whether it had actually paused. On Android — where it never pauses — coming
back therefore asked it to resume a run that had never stopped, and started a
second one alongside the first. iOS could reach the same fault by returning
inside the borrowed half-minute. The flag now moves at the moment the run
really stops, which on Android is never.

Both phones show it without the app being open, and each says only what its
platform can honestly claim:

* **iPhone** — a Live Activity puts the count, the current song and a progress
  bar on the Lock Screen and in the Dynamic Island. It reports one of three
  true things: songs are arriving, the run is paused and waiting to be opened
  again, or it finished. It cannot claim more, because a suspended app cannot
  download and cannot refresh; the activity carries a stale date so that even a
  force quit leaves it saying "paused" rather than a frozen bar implying work
  that is not happening.
* **Android** — an ongoing notification carrying the same seven fields, on the
  same channel, from a bridge that answers the same methods. It has no "paused
  by backgrounding" state to fall back to, because the work really is still
  happening. The channel is silent by design: a sync that runs for an hour
  should never interrupt anything.

---

## Sound

One brain in Dart, one small dumb runner per platform.

`lib/core/audio/equalizer.dart` designs the filters — ten bands, shelves at the
ends, peaking bells between, coefficients from the Audio EQ Cookbook.
`lib/core/audio/dsp_chain.dart` describes the rest of the path and freezes the
whole thing into a `ChainProgram`: a list of numbers with no decisions left in
it. Four stages, and the order is an argument rather than a preference:

1. **Level** — one multiply, combining the equaliser's headroom with any trim.
   In front of everything, because a filter that clips its input has already
   lost the argument.
2. **Equaliser** — ten biquads per channel, cascaded.
3. **Crossfeed** — after the equaliser, because it corrects for headphones
   rather than shaping tone, and should act on the sound the listener chose.
4. **Limiter** — last, where it can see the finished signal. It should never
   engage; it exists so that the one time it would have clipped, it doesn't.

The native side designs nothing and decides nothing. It receives that program
and performs the same arithmetic in the same order at 64-bit precision, which
is what stops four platforms from slowly growing four different opinions
about how the app should sound, and what lets the maths be tested on a machine
with no audio hardware at all: the curve drawn in settings is the frequency
response of the filters themselves, evaluated on the unit circle, not a spline
through the slider positions.

That also makes "bit perfect" a checkable claim rather than a marketing one.
When every stage is at unity the program says so — `ChainProgram.isBypassed` —
and each runner hands the buffer back untouched rather than multiplying it by
one. Sound settings reads the same flag the runner reads, so the row and the
audio cannot disagree.

**The listening test.** Most people cannot answer "what should the 250 Hz band
do", and an app that asks is really asking them to guess. So the app asks by
ear instead: a few blind A/B comparisons, played through whatever is connected,
labelled A and B rather than by name — somebody told they are hearing "Bass"
hears bass. It is offered once, on the first launch where there is actually
music to play it with, and never again unasked. Nothing is kept until the end,
and closing it at any point leaves the previous settings exactly where they
were. `lib/features/sound/sound_tuner_screen.dart`, reachable again from Sound
settings.

On the desktop, sound is **a destination of its own** in the sidebar — "Sound
engineer", with a New pill that retires the first time the listening test is
finished — rather than a card buried inside Settings. Ten bands, a crossfeed, a
limiter and a test you take by ear are not a preference; they are somewhere you
go. Settings still carries a Sound section that opens the same screen, and the
transport strip has a button that goes straight to it.

**The argument the app actually makes.** Not "lossless to your AirPods" — no
one can deliver that, because every Bluetooth link re-encodes whatever it
carries. The honest claim is one of *fewer lossy generations*:

| | Streaming app | Here |
|---|---|---|
| Wired headphones | 1 (their file) | **0** |
| AirPods / Bluetooth | 2 (their file, then the link) | **1** (the link) |

Starting from your own FLAC removes the first compression. On a wire it removes
both. That is checkable, it survives scrutiny, and the "path to your ears" card
prints it rather than asserting it.

**What each platform really does:**

| | iOS | Android | Windows | Linux |
|---|---|---|---|---|
| Which device, by name | ✅ `AVAudioSession` | ✅ `AudioManager` devices | ✅ Core Audio endpoint | ✅ `GstDeviceMonitor` |
| Output sample rate | ✅ | ✅ `PROPERTY_OUTPUT_SAMPLE_RATE` | ✅ (shared mix format) | ✅ negotiated caps |
| Match rate to the file | ✅ `setPreferredSampleRate` | ❌ no public API | ❌ shared mixer owns it | ✅ `matchSampleRate` implemented |
| Runs the whole chain | ⚠️ audio tap, untested on device | ⚠️ ExoPlayer processor, untested on device | ✅ measured working | ⚠️ validated through WSLg, no real hardware yet |
| Depth reaching the chain | float | 16-bit (see below) | float | float |

The four platforms get there very differently, because the audio has to be
reached in whatever way each one allows — and how much trouble that is turns
out to be the thing that separates them.

**iOS** keeps `just_audio` and its AVQueuePlayer. The player object is private
to that plugin, so there is nothing to ask for an effect slot — but the *item*
being played is announced on a notification, and an `AVAudioMix` carrying an
`MTAudioProcessingTap` can be attached to it. All public API, nothing forked.
The cost is that discovery is opportunistic, so the tap is re-attached whenever
Dart touches the engine.

**Windows and Android both had to take playback over**, because on neither
platform can the decoded audio be reached from outside the plugin that owns it.

`just_audio_windows` wraps the WinRT `MediaPlayer`, which has no effect slot at
all; Microsoft's own answer is to write and register a WinRT component, which
is a poor fit for an unpackaged desktop app. So Windows playback moved into
`packages/sound_engine` on an `AudioGraph`, where a frame output node hands over
the decoded audio and a frame input node takes it back filtered — no component,
no registration. It answers just_audio's *own* channel names, so nothing above
it knows the engine changed and no Dart-side change was needed at all.

Android used to sidestep the problem with `DynamicsProcessing`, the platform's
own multiband equaliser, attached to ExoPlayer's audio session. That worked for
an equaliser and stops working the moment the goal is *the same chain
everywhere*: it takes frequencies and gains, not our coefficients, and it has no
notion of crossfeed or of our limiter. So Android now vendors just_audio's
Android player into this package (`android/VENDORING.md` explains the fork) for
one substitution: `DefaultRenderersFactory.buildAudioSink` is protected, so the
only way to put a stage in front of the `AudioTrack` is to be the class that
owns it. Unlike Windows it could not impersonate the channel — the app still
depends on `just_audio`, whose real Android plugin still registers, and two
plugins cannot own one channel — so it takes its own channel and the app
installs `SoundEnginePlatform` as the `JustAudioPlatform` on Android alone.
`attachSession`, the sixth method that existed only to find someone else's audio
session, is gone.

One honest limitation follows from that. In media3, float output and audio
processing are mutually exclusive: `DefaultAudioSink` appends the configured
processors on the integer branch only, so `setEnableFloatOutput(true)` would
silently drop our chain from the pipeline — every slider would still move and
nothing would sound different. With float output off, `ToInt16PcmAudioProcessor`
runs *before* the chain, so on Android a 24-bit source is reduced to CD depth
before the filters see it. For 16-bit material that stage is a passthrough and
nothing is lost; the arithmetic in between is genuinely 64-bit either way. iOS
and Windows are unaffected. Getting true float end-to-end on Android means
wrapping the whole `AudioSink` rather than adding a processor to it, which is a
larger change than it sounds.

**Linux also had to take playback over**, for the same reason as Windows and
Android — but the *how* looks closer to Windows, because Linux has something
Windows never did: a de facto standard media pipeline already on the machine.
GStreamer's `playbin` owns a player per just_audio player id, on the exact same
channel names just_audio's own Linux client would use — the same impersonation
Windows relies on, confirmed safe because no separate `just_audio_linux`
companion package is present to compete for those names. The DSP itself isn't
a custom `GstAudioFilter` element as first planned; it's a small
`audioconvert ! capsfilter(F32LE) ! audioconvert` bin wired into `playbin`'s
own `audio-filter` property, with a pad probe running the same biquad/
crossfeed/limiter math as Windows in place, per buffer, at float precision
throughout — no 16-bit floor the way Android has one. `crossfadeTo` is a
known, deliberate gap on Linux: it performs an ordinary track change rather
than an overlapping fade for now, the same way it would if this were a fresh
Windows or Android implementation with the mixing step not yet built. See
[docs/linux-audio.md](docs/linux-audio.md) for the full decision record,
including why `media_kit`/libmpv was considered and rejected first.

The DSP has its own test, which is the one that matters most: it feeds the C++
runner the exact coefficients Dart produces and measures the result.

```
cd packages/sound_engine/windows/test
cl /std:c++17 /EHsc /I.. dsp_chain_test.cpp ..\dsp_chain.cpp
dsp_chain_test.exe
```

Dart predicts +6.00000000000001 dB at 1 kHz and +0.03299 dB at 100 Hz for a
one-band boost; the C++ measures +6.000 and +0.033 on a real signal, puts a
hard-panned bass note 4.58 dB down in the far ear, and lets nothing past the
limiter's ceiling. That agreement is the point of designing the chain once.
`test/dsp_chain_test.dart` checks the same properties against an executable
reference implementation, and all four runners — Dart, Swift, C++, Kotlin —
are written against it. Linux's runner
(`packages/sound_engine/linux/dsp_chain.cc`) is a line-for-line port of
Windows' — same coefficients, no GStreamer dependency of its own — but doesn't
yet have a standalone harness like the one above; it was instead validated by
feeding a real WAV file through the actual pipeline and checking every sample
crossed the DSP pad probe. See [docs/linux-audio.md](docs/linux-audio.md).

**Adding a platform** means implementing the same five method calls —
`probe`, `setEnabled`, `setChain`, `matchSampleRate`, `currentRoute` — in
`packages/sound_engine/`, and adding one line to its `pubspec.yaml`. Nothing in
the app changes: it probes at startup and believes what it is told. Answering
`available: false` is a perfectly good answer, and a platform that only reports
its output route still improves the app while the chain stays honestly off.

What that list does not say is how much work getting into the signal path will
be. iOS is the easy case and Windows, Android and Linux are the hard one — all
three ended up owning the player rather than tapping someone else's, each for
its own reason (no effect slot, an inaccessible ExoPlayer, no DSP hook in the
community Linux backend); a new platform should be assumed to be the iOS case
until it is proven otherwise, and Linux is proof that "de facto standard media
pipeline already installed" is the one thing that makes owning the player
cheap rather than an 891-line rewrite.

---

## Design system

`lib/design/` is where every colour, spacing value, radius, font size,
breakpoint and duration is defined, and one barrel import reaches all of it —
the Tailwind idea expressed as Dart constants rather than as classes in markup.
It has a document of its own, **[docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md)**,
which is the thing to read before changing how anything looks.

```dart
import '../../design/design.dart';
```

Dark-first, one accent used sparingly so album artwork carries the colour.

Literally so, and now in two ways. `ArtworkPalette` decodes each cover at 32×32
and picks the hue a person would name if you asked them what colour the sleeve
is — frequency weighted by saturation, because averaging returns mud and the
most common pixel is usually the black of a border. That colour art-directs the
poster screens: Now Playing, the album and artist headers, the phone's feature
release. It is clamped to a narrow saturation and lightness band, so a neon
cover can't produce a field that its own type disappears into, and records with
no artwork fall back to a hash-derived colour.

The same reading is also **the interface's accent**. `AccentPalette` normalises
it for a different job — a small saturated mark on a near-black canvas rather
than a field to set black type on — floors the saturation, walks the lightness
up until it clears 4.6:1 against the canvas, and computes the ink that goes on
top as black or white by measured contrast rather than assuming white. So the
play button, the progress line, the current row and the selected sidebar
destination are the colour of whatever is playing, and cross-fade to the next
record's colour when it changes. Signal Blue is what remains: the brand colour,
worn with nothing playing, on a genuinely black-and-white sleeve, or by anyone
who would rather pick one colour in Settings and keep it. `AppColors.accent` is
therefore only the *default* — the live value is `context.music.accent`, and a
widget reading the constant is a widget frozen on blue.

Screens not yet migrated still compose from `core/widgets/` against the older
`lib/app/theme/tokens.dart`; that palette has been repointed at the same Signal
Blue, so the two systems agree on colour.

---

## Sync protocol

Plain HTTP on the LAN. Every route except `status` and `pair` requires a bearer
token issued during pairing.

```
GET  /api/status              Public, never version-gated. Device name, id,
                              library version, track count, protocol + minimum.
POST /api/pair                Exchanges a 5-minute pairing code for a device token.
GET  /api/library/version     Cheap "has anything changed?" check.
GET  /api/library             Full metadata for every track.
GET  /api/tracks/:id          One track's metadata.
GET  /api/tracks/:id/variant  What would be sent at ?profile=, and how big it
                              is. Produces it, so this is where the waiting
                              happens rather than mid-transfer.
GET  /api/tracks/:id/audio    Audio bytes, at ?profile=. Supports Range, so
                              transfers resume.
GET  /api/tracks/:id/artwork  Cover image.
```

`?profile=` is optional on both audio routes. Omitting it means "the file as
you have it", which is what a build predating quality profiles asks for and
still the right answer for a phone with room to spare.

An audio response carries `x-variant-hash` — **the hash of the bytes actually
being sent**, which for a converted file is not the track's own hash. The phone
verifies against that one. Checking a converted file against its source's hash
would fail every single time; checking against nothing would let a truncated
one through.

### Versions, and making an old build stop working

Every request from the phone carries `x-musicsync-protocol`. The desktop turns
away anything below its `kMinCompatibleProtocol` with **426 Upgrade Required**
and a sentence naming its own version. `/api/status` is never gated — it is how
a stale phone finds out *why* it was refused, and gating it would leave the old
build unable to learn anything except that the computer stopped answering.

Both constants live in `core/networking/protocol.dart`:

```dart
const int kProtocolVersion = 1;      // what this build speaks
const int kMinCompatibleProtocol = 1; // the oldest peer it will talk to
```

**To force everyone onto a new build**, raise `kMinCompatibleProtocol` to the
new `kProtocolVersion` and cut a release. Older copies stop syncing and say so,
naming which of the two devices is behind and linking to the download.
Downloaded music keeps playing throughout — this blocks syncing, never the
player.

Leaving the minimum behind the current version is the polite default: new
fields negotiate, old copies keep working. Raise it only when an old peer
genuinely cannot function, because everyone on the old build has to go and
install a new one before they can sync again.

Nothing can silently push code onto a sideloaded iPhone, an installed APK or an
installed `.exe`. What this buys is the other half of the problem: a mismatch
fails *loudly and correctly*, instead of looking like a network fault.

### Releases

Tag, push, then run the release workflow — it lives in
[`swayve-ci`](https://github.com/dazacode/swayve-ci), a separate public repo,
because this one is private and Actions minutes there are billed:

```bash
git tag v1.1.0 && git push origin v1.1.0
gh workflow run Release --repo dazacode/swayve-ci -f version=v1.1.0
```

It builds all four platforms, injects the tag as `MUSICSYNC_VERSION` so the
app and the release can't disagree about what version it is, and attaches the
IPA, the three APKs (one per CPU architecture — `arm64-v8a` covers essentially
every phone still in use), the Windows zip, and Linux's AppImage/`.deb`/`.rpm`
trio to a GitHub Release — created on *this* repo, since that's where the
app's own update check looks.

`build-android.yml`, `build-ios.yml`, `build-windows.yml` and a Linux
equivalent, also in `swayve-ci`, build the same things — run manually, since a
push here doesn't reach across to a different repo's workflows on its own. See
`BUILDING.md` and `swayve-ci`'s README for the full mechanism.

Settings can check that release feed. It is **off by default** and sends no
identifiers — an anonymous GET for a public repository's latest release, the
same request a browser makes. It is the only thing in the app that touches the
internet, which is why it asks first rather than assuming.

Discovery is a UDP broadcast on port 45778 (`MUSICSYNC-DISCOVER/1` →
`MUSICSYNC-HERE/1` + status JSON), with a subnet sweep as a fallback. mDNS was
deliberately not used: a plain datagram needs no plugin and behaves the same
everywhere.

**Sync is by content hash, not by path.** Renaming `Song.mp3` to
`01 - Song Name.mp3` on the PC leaves the phone untouched.

---

## Testing

```bash
flutter test                    # 292 tests
flutter analyze                 # clean
```

Same two commands from PowerShell on Windows, no flags change.

The end-to-end test needs real audio, generated once. **Windows-only for
now** — `tool/make_test_music.ps1` has no Linux port yet, so on Linux (native
or WSL) generate `.testmusic/` on a Windows machine first and copy the folder
over, or point ffmpeg at your own tagged test files by hand:

```powershell
powershell -ExecutionPolicy Bypass -File tool\make_test_music.ps1
```

This writes `.testmusic/` — tagged MP3/FLAC/M4A files with embedded cover art,
plus a deliberately untagged WAV — using ffmpeg.

### Running both roles on one machine

The role is normally chosen by platform, but it can be forced. Two instances
with separate storage let you exercise the whole sync flow without a phone —
on Windows:

```powershell
# Terminal 1 — the "computer"
flutter run -d windows

# Terminal 2 — the "phone"
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile --dart-define=MUSICSYNC_INSTANCE=phone
```

or identically on Linux, including inside WSL2/WSLg (see
[docs/linux-wsl-development.md](docs/linux-wsl-development.md) for what that
does and doesn't prove):

```bash
# Terminal 1 — the "computer"
flutter run -d linux

# Terminal 2 — the "phone"
flutter run -d linux --dart-define=MUSICSYNC_ROLE=mobile --dart-define=MUSICSYNC_INSTANCE=phone
```

`MUSICSYNC_INSTANCE` namespaces the database and downloads so the two don't
share state.

`tool/` also holds `screenshot.ps1` and `ui_automation.ps1` for driving and
capturing real Windows windows during development, and `xdotool`/`import` fill
the same role on Linux — see
[docs/linux-wsl-development.md](docs/linux-wsl-development.md#9-debugging) for
the exact commands used to drive a real build without a human at the keyboard.

---

## iOS setup

`ios/Runner/Info.plist` already declares what the app needs:

- `UIBackgroundModes: audio` — playback continues when backgrounded or locked,
  and the lock-screen controls work (via `just_audio_background`)
- `NSAppTransportSecurity → NSAllowsLocalNetworking` — the PC serves plain HTTP
  on a private address; this permits that without weakening ATS generally
- `NSLocalNetworkUsageDescription` — required to talk to the computer at all
- `NSBonjourServices: _musicsync._tcp` — the service type discovery advertises
- `NSCameraUsageDescription` — scanning the pairing QR
- `NSSupportsLiveActivities` — which, with the widget extension, is the whole
  of what a Live Activity needs; there is no entitlement to add, and this
  project carries no `.entitlements` file at all

One thing to know before shipping to a device:

> **UDP broadcast on iOS needs Apple's multicast entitlement**, which requires
> an application to Apple. Without it, broadcast discovery finds nothing on an
> iPhone. This does **not** affect pairing or syncing — QR pairing carries the
> address directly, and all transfers are ordinary unicast HTTP. To keep
> "re-find my PC after its IP changed" working without the entitlement, the app
> falls back to `SubnetScanner`, which probes the local `/24` with normal
> requests. Discovery is therefore best-effort and never on the critical path.

---

## Android setup

`android/app/src/main/AndroidManifest.xml` is the counterpart, and every entry
in it answers something the `Info.plist` above also answers — except the last
two, which have no iOS equivalent at all. The full table, with the reasoning,
is in [BUILDING.md](BUILDING.md#the-permissions-and-why); the short version:

- `usesCleartextTraffic="true"` stands in for `NSAllowsLocalNetworking`. It
  cannot be narrowed to the LAN — Android's network security config matches
  domains and has no notion of an IP range — which is the one place Apple's
  key is the better instrument.
- `CHANGE_WIFI_MULTICAST_STATE` + `ACCESS_WIFI_STATE` are what the discovery
  beacon needs. Android asks the manifest rather than the user, and grants no
  entitlement application is required — the opposite of the iOS story above.
- `FOREGROUND_SERVICE_MEDIA_PLAYBACK` stands in for `UIBackgroundModes: audio`.
- `FOREGROUND_SERVICE_DATA_SYNC` has no iOS counterpart. It is what lets a
  transfer genuinely continue in the background.
- `POST_NOTIFICATIONS` likewise: a Live Activity needs no permission, an
  Android notification does. Refusing it costs the progress display and
  nothing else — the sync is unaffected, and settings says which it is.

The native half lives in `android/app/src/main/kotlin/dev/seanmusic/music_sync/`
— `MainActivity.kt` (which must extend `AudioServiceActivity`, or the
lock-screen controls quietly stop working), `SyncActivityBridge.kt`,
`SyncForegroundService.kt` and `SecretsBridge.kt` — plus the sound engine and
the player it now owns in `packages/sound_engine/android/`.

The sound engine no longer has an API floor of its own. It used to need API 28,
because it borrowed the platform's `DynamicsProcessing`; it runs our own biquads
now, and arithmetic has no API level. One thing still degrades rather than
fails: a pairing made by an older build has its token migrated into the Keystore
the first time it is read, so nothing needs re-pairing.

---

## Linux setup

Linux carries no manifest or `Info.plist` equivalent — no permission system to
declare against, because everything it needs (a socket, a folder, a filesystem
watch) is ordinary process access on a desktop OS, the same as Windows. What it
does need, beyond the `flutter run -d linux` in [Quick start](#quick-start), is
a small system dependency list, because unlike Windows this platform expects
its media stack to already be on the machine rather than shipped inside the
app:

```bash
sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  liblzma-dev libstdc++-12-dev build-essential \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-pulseaudio
```

The first line is Flutter's own Linux desktop toolchain (`flutter doctor -v`
names exactly these as missing until they're installed); `build-essential` is
for `sqlite3`'s native-assets C++ build; the `gstreamer1.0-*`/
`libgstreamer*-dev` packages are what the sound engine links against and plays
through. A packaged install (`.deb`/`.rpm`) declares the runtime GStreamer
plugins as a dependency so an end user never sees this list — it's a
build-time and dev-machine requirement, not something every install carries.

The native half lives in `linux/runner/` (window chrome — `my_application.cc`
sets the title, minimum size and app icon) and
`packages/sound_engine/linux/` (`gst_player.cc`, the `playbin` wrapper that
owns playback and the DSP pad probe; `audio_output.cc`, device/route
detection; `dsp_chain.cc`, the same coefficients as Windows'). Neither has a
Kotlin- or Swift-sized list of platform differences the way Android does,
because Linux is a second desktop rather than a third shape — see
[Architecture](#architecture) above.

**Packaging** produces three formats from one release build —
`tool/package_linux_appimage.sh`, `tool/package_linux_deb.sh` and
`tool/package_linux_rpm.sh`, sharing common staging logic in
`tool/linux_package_common.sh`. All three install a `swayve` launcher on
`PATH`, a freedesktop `.desktop` entry, and a full `hicolor` icon theme tree
(16px through 512px, plus the scalable master SVG) so the app shows up
correctly-iconed in an application menu rather than as a generic binary. See
[BUILDING.md](BUILDING.md#linux--appimage--deb--rpm) for the packaging
commands themselves.

**Developing under WSL2/WSLg** is documented separately, in
[docs/linux-wsl-development.md](docs/linux-wsl-development.md), including
which parts of that environment can and can't stand in for a real Linux
machine — summarised in [Quick start](#quick-start) above.

---

## Error handling

Failure modes are surfaced as sentences, not stack traces:

| Situation | Behaviour |
|---|---|
| PC asleep / off / different Wi-Fi | Chip reads "Offline". Downloaded music plays normally. |
| Connection drops mid-sync | Run stops, progress kept, retry offered. The partial file is kept and resumed by byte range. |
| Transferred bytes don't match the hash | File rejected, track marked failed, never played. |
| Source file deleted on the PC | 410 from the server; that track is skipped, the rest continue. |
| Phone storage full | Detected and reported as such. |
| Unreadable or untagged file | Imported using its filename rather than dropped. |
| Corrupt audio | Playback error shown on the Now Playing screen. |
| Port already in use | The server walks the next 14 ports. |
| Pairing code expired | Rejected with a "get a fresh code" message. |
| One app too old for the other | Sync stops with 426; the phone names which device is behind and links to the download. Playback is unaffected. |
| Notifications refused (Android 13+) | The sync runs exactly as before; only its progress display is missing. Settings says so, and offers the way to turn it back on. |
| No sound engine on this platform | Reported as unavailable rather than shown as sliders that move nothing, and the listening test is not offered. The output device and sample rate still work. |

---

## Deliberately not built

Cloud storage, accounts, sign-in, subscriptions, payments, social features,
recommendations, streaming-service integrations, public servers, multi-user
support, DRM, ads.

This is a library you already own, on the devices you already have.

### Dependencies that were taken out again

Twice now, the obvious package has been the wrong answer, and in both cases the
symptom was a platform that had nothing to do with the feature:

* **`device_info_plus`** was removed rather than version-chased. 13.2.0 calls
  `NSProcessInfo.isiOSAppOnVision` and would not compile for iOS; the one
  integer it was wanted for is parsed out of `Platform.operatingSystemVersion`
  instead.
* **`flutter_secure_storage`** was never adopted, though it does exactly what
  the pairing token needs. Its Windows implementation `#include`s `<atlstr.h>`,
  and ATL is not part of the "Desktop development with C++" workload this
  project asks for — so taking it on broke `flutter build windows` on a machine
  that had been building it fine, in order to serve a platform that never calls
  any of it. The fifty lines of Kotlin it was replaced by are in
  `SecretsBridge.kt`, beside the two other bridges this app already keeps for
  the same reason.

The rule both of them landed on: a dependency that only one platform uses must
not be able to break the other two. `packages/sound_engine` exists for exactly
that reason, and it is usually cheaper than it looks.
