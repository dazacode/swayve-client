# Music Sync

Drop music into a folder on your PC. Open the app on your phone. The new songs
are there, stored locally, and they keep playing when the PC is asleep, off, or
out of range.

One Flutter codebase, two roles:

| | Windows | iPhone |
|---|---|---|
| **Role** | Source of the library | Portable copy + player |
| **Owns** | The music folder, the index, a small LAN server | Downloaded audio, playback |
| **Needs the other?** | No | Only to receive new music |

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
- Now Playing tinted with the cover's own colour, read out of the image
- Search with recent searches and per-type filters
- Mini player with progress, swipe sideways to change track
- iOS conventions on iOS: back-swipe, action sheets, sheet presentation,
  rubber-band scrolling, collapsing large titles — with Liquid Glass on
  iOS 26+ and the flat blur on older releases
- Windows: dark title bar, and rounded corners plus a Mica backdrop requested
  on Windows 11 (Windows 7/8 can't run Flutter at all)

**Builds, but never installed**: iOS. CI on a macOS runner produces a working
8.3 MB unsigned IPA — it compiles, links, bundles its frameworks (including the
natively-compiled SQLite) and carries the right `Info.plist`. Nobody here has an
iPhone, so **its runtime behaviour on a device is unconfirmed**. See
[BUILDING.md](BUILDING.md) to get the IPA and [iOS setup](#ios-setup) for the
one platform caveat.

Automated coverage: `flutter test` runs 78 tests, including a full
scan → serve → pair → transfer → verify → restart → play-offline pass over
genuine tagged audio files, and colour extraction checked against real
generated covers.

---

## Quick start

Producing installable builds — `.exe`, `.ipa`, `.apk` — is covered separately in
**[BUILDING.md](BUILDING.md)**. The short version: the Windows build is a single
command, the IPA is built on a GitHub Actions macOS runner because Apple's
toolchain can't run on Windows, and Android needs its platform folder adding
first.

### Windows

```powershell
flutter run -d windows
```

Requires Visual Studio 2022 Build Tools with the "Desktop development with C++"
workload (Flutter's standard Windows requirement; SQLite is compiled from source
through Dart's native-assets hooks, so the toolchain is not optional).

1. Choose your music folder when prompted.
2. Go to **Sync → Pair phone**. A QR code and a 6-character code appear.

### iPhone

```bash
flutter run -d <your-iphone>
```

1. Tap **Connect**, scan the QR code.
2. Sync starts automatically; after that, new music arrives whenever you open
   the app near your computer.

---

## Architecture

```
lib/
├── main.dart                    Bootstrap: role detection, storage, DI, error screen
├── app/
│   ├── app.dart                 Provider graph + shell selection
│   ├── router.dart              Push helpers and page transitions
│   ├── shell/                   DesktopShell (sidebar) / MobileShell (tabs)
│   └── theme/                   tokens.dart, app_theme.dart, responsive.dart,
│                                platform.dart (iOS vs Material conventions)
├── core/                        Shared by both roles
│   ├── models/                  Track, Album/Artist grouping, devices, sync status
│   ├── database/                SQLite schema + typed accessors
│   ├── networking/              Wire protocol, discovery, subnet scan, interfaces
│   ├── services/                Role, paths, identity, LibraryStore, PlayerController,
│   │                            queue ordering, artwork palette
│   ├── utils/                   Hashing, formatting, haptics
│   └── widgets/                 The component library (buttons, cards, tiles, artwork,
│                                ambient backdrop, adaptive, liquid glass)
├── desktop/                     Windows only
│   ├── scanner/                 Isolate scan + metadata extraction
│   ├── watcher/                 Debounced folder watching
│   ├── server/                  shelf API + pairing
│   └── desktop_controller.dart
├── mobile/                      iPhone only
│   ├── connection/              HTTP client with typed failures
│   ├── sync/                    Diff by hash, download, verify
│   └── mobile_controller.dart
└── features/                    home, library, albums, artists, search,
                                 player, sync, pairing, settings
```

Adding macOS, Linux or Android is `flutter create --platforms=...` plus nothing:
the role split is behavioural (`AppRole`), not structural.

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
look like itself on both halves. What changes is *behaviour*, because that is
what makes software feel imported from another platform when it's wrong.

On Apple platforms (`lib/app/theme/platform.dart` decides):

| | iOS | Windows |
|---|---|---|
| Push | `CupertinoPageRoute` + edge back-swipe | fade & slide |
| Present | `CupertinoSheetRoute`, drag to dismiss | slide up |
| Menus | action sheet with its own Cancel | bottom sheet |
| Confirm | `CupertinoAlertDialog` | `AlertDialog` |
| Overscroll | rubber band | clamp + glow |
| Spinner | spokes | arc |
| Titles | large, collapsing on scroll | static |
| Chrome | translucent, content passes under | opaque |
| Back | chevron | arrow |

Icons stay Material's *rounded* set on both. It sits close enough to SF
Symbols to pass, and a half-converted mix of two icon families would look worse
than either one; only the back affordance is swapped, because iOS never uses a
left-pointing arrow for it.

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

### Windows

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
| Title bar | dark | dark | dark |
| Corners | square | rounded | rounded |
| Backdrop | none | Mica (legacy attribute) | Mica (`DWMWA_SYSTEMBACKDROP_TYPE`) |

The title bar is forced dark rather than following the system preference,
because the app has no light theme to switch to and the stock runner welds a
white frame onto a near-black window for anyone running Windows in light mode.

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

### Looking at any of it from one machine

Both Apple materials and both Windows generations can be forced, which is the
only way this gets checked before someone sideloads an IPA:

```powershell
# iOS 26, Liquid Glass
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile `
  --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=26

# iOS 18, flat blur
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile `
  --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=18

# Pretend to be Windows 10
flutter run -d windows --dart-define=MUSICSYNC_WINBUILD=19045
```

The Windows *build* override only affects what the Dart side draws. The window
frame is set by the native runner from the real OS and cannot be faked.

---

## Design system

`lib/app/theme/tokens.dart` is the only place a colour, spacing value, radius,
shadow, font size, breakpoint or duration is defined — the Tailwind idea
expressed as Dart constants rather than as classes in markup.

```dart
Container(
  padding: const EdgeInsets.all(AppSpacing.lg),
  decoration: BoxDecoration(
    color: AppColors.surface,
    borderRadius: AppRadius.allLg,
    boxShadow: AppShadows.card,
  ),
  child: Text('Aurora', style: AppText.titleMd),
)
```

Screens compose from `core/widgets/` (`AppButton`, `AppCard`, `AppTextField`,
`Artwork`, `TrackTile`, `AlbumCard`, `SectionHeader`, `EmptyState`, …). If a
screen needs a value that isn't a token, the value belongs in `tokens.dart`
first.

Dark-first, one accent used sparingly so album artwork carries the colour.

Literally so: `ArtworkPalette` decodes each cover at 32×32 and picks the hue a
person would name if you asked them what colour the sleeve is — frequency
weighted by saturation, because averaging returns mud and the most common pixel
is usually the black of a border. `AmbientBackdrop` washes Now Playing and the
album and artist headers in it. The result is clamped to a narrow saturation and
lightness band, so a neon cover can't produce a background that white text
disappears into. Records with no artwork fall back to a hash-derived colour.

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
GET  /api/tracks/:id/audio    Audio bytes. Supports Range, so transfers resume.
GET  /api/tracks/:id/artwork  Cover image.
```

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

Nothing can silently push code onto a sideloaded iPhone or an installed `.exe`.
What this buys is the other half of the problem: a mismatch fails *loudly and
correctly*, instead of looking like a network fault.

### Releases

`.github/workflows/release.yml` publishes on a tag:

```bash
git tag v1.1.0 && git push origin v1.1.0
```

It builds both halves, injects the tag as `MUSICSYNC_VERSION` so the app and
the release can't disagree about what version it is, and attaches the IPA and
the Windows zip to a GitHub Release.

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

```powershell
flutter test                    # 78 tests
flutter analyze                 # clean
```

The end-to-end test needs real audio, generated once:

```powershell
powershell -ExecutionPolicy Bypass -File tool\make_test_music.ps1
```

This writes `.testmusic/` — tagged MP3/FLAC/M4A files with embedded cover art,
plus a deliberately untagged WAV — using ffmpeg.

### Running both roles on one PC

The role is normally chosen by platform, but it can be forced. Two instances
with separate storage let you exercise the whole sync flow without a phone:

```powershell
# Terminal 1 — the "computer"
flutter run -d windows

# Terminal 2 — the "phone"
flutter run -d windows --dart-define=MUSICSYNC_ROLE=mobile --dart-define=MUSICSYNC_INSTANCE=phone
```

`MUSICSYNC_INSTANCE` namespaces the database and downloads so the two don't
share state.

`tool/` also holds `screenshot.ps1` and `ui_automation.ps1`, used to drive and
capture the real windows during development.

---

## iOS setup

`ios/Runner/Info.plist` already declares what the app needs:

- `UIBackgroundModes: audio` — playback continues when backgrounded or locked,
  and the lock-screen controls work (via `just_audio_background`)
- `NSAppTransportSecurity → NSAllowsLocalNetworking` — the PC serves plain HTTP
  on a private address; this permits that without weakening ATS generally
- `NSLocalNetworkUsageDescription` — required to talk to the computer at all
- `NSCameraUsageDescription` — scanning the pairing QR

One thing to know before shipping to a device:

> **UDP broadcast on iOS needs Apple's multicast entitlement**, which requires
> an application to Apple. Without it, broadcast discovery finds nothing on an
> iPhone. This does **not** affect pairing or syncing — QR pairing carries the
> address directly, and all transfers are ordinary unicast HTTP. To keep
> "re-find my PC after its IP changed" working without the entitlement, the app
> falls back to `SubnetScanner`, which probes the local `/24` with normal
> requests. Discovery is therefore best-effort and never on the critical path.

---

## Error handling

Failure modes are surfaced as sentences, not stack traces:

| Situation | Behaviour |
|---|---|
| PC asleep / off / different Wi-Fi | Chip reads "Offline". Downloaded music plays normally. |
| Connection drops mid-sync | Run stops, partial file discarded, progress kept, retry offered. |
| Transferred bytes don't match the hash | File rejected, track marked failed, never played. |
| Source file deleted on the PC | 410 from the server; that track is skipped, the rest continue. |
| Phone storage full | Detected and reported as such. |
| Unreadable or untagged file | Imported using its filename rather than dropped. |
| Corrupt audio | Playback error shown on the Now Playing screen. |
| Port already in use | The server walks the next 14 ports. |
| Pairing code expired | Rejected with a "get a fresh code" message. |
| One app too old for the other | Sync stops with 426; the phone names which device is behind and links to the download. Playback is unaffected. |

---

## Deliberately not built

Cloud storage, accounts, sign-in, subscriptions, payments, social features,
recommendations, streaming-service integrations, public servers, multi-user
support, DRM, ads.

This is a library you already own, on the devices you already have.
