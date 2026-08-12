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
- Search, queue, mini player, full Now Playing screen

**Builds, but never installed**: iOS. CI on a macOS runner produces a working
8.3 MB unsigned IPA — it compiles, links, bundles its frameworks (including the
natively-compiled SQLite) and carries the right `Info.plist`. Nobody here has an
iPhone, so **its runtime behaviour on a device is unconfirmed**. See
[BUILDING.md](BUILDING.md) to get the IPA and [iOS setup](#ios-setup) for the
one platform caveat.

Automated coverage: `flutter test` runs 17 tests, including a full
scan → serve → pair → transfer → verify → restart → play-offline pass over
genuine tagged audio files.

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
│   └── theme/                   tokens.dart, app_theme.dart, responsive.dart
├── core/                        Shared by both roles
│   ├── models/                  Track, Album/Artist grouping, devices, sync status
│   ├── database/                SQLite schema + typed accessors
│   ├── networking/              Wire protocol, discovery, subnet scan, interfaces
│   ├── services/                Role, paths, identity, LibraryStore, PlayerController
│   ├── utils/                   Hashing, formatting
│   └── widgets/                 The component library (buttons, cards, tiles, artwork)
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

---

## Sync protocol

Plain HTTP on the LAN. Every route except `status` and `pair` requires a bearer
token issued during pairing.

```
GET  /api/status              Public. Device name, id, library version, track count.
POST /api/pair                Exchanges a 5-minute pairing code for a device token.
GET  /api/library/version     Cheap "has anything changed?" check.
GET  /api/library             Full metadata for every track.
GET  /api/tracks/:id          One track's metadata.
GET  /api/tracks/:id/audio    Audio bytes. Supports Range, so transfers resume.
GET  /api/tracks/:id/artwork  Cover image.
```

Discovery is a UDP broadcast on port 45778 (`MUSICSYNC-DISCOVER/1` →
`MUSICSYNC-HERE/1` + status JSON), with a subnet sweep as a fallback. mDNS was
deliberately not used: a plain datagram needs no plugin and behaves the same
everywhere.

**Sync is by content hash, not by path.** Renaming `Song.mp3` to
`01 - Song Name.mp3` on the PC leaves the phone untouched.

---

## Testing

```powershell
flutter test                    # 17 tests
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

---

## Deliberately not built

Cloud storage, accounts, sign-in, subscriptions, payments, social features,
recommendations, streaming-service integrations, public servers, multi-user
support, DRM, ads.

This is a library you already own, on the devices you already have.
