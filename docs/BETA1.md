# Beta 1 — readiness audit and plan

> The test: hand the production build to somebody, say *"I made a music app.
> Pretend you just downloaded it. Try it."*, and say nothing else.

This document is the audit that came before any Beta 1 work, the plan that came
out of it, and the running record of what is done. It is written against the
codebase at `27ab82a` (1,304 tests, all passing).

---

## 1. What a stranger actually sees today

A cold launch on a phone that has never been paired, step by step, as the code
currently runs it:

| Step | What happens | What a stranger makes of it |
|---|---|---|
| Launch | The mark assembles itself over a blue→magenta ground, with a sting | Good. This is the strongest first two seconds in the product. |
| First screen | Home, empty: **NOTHING HERE YET** — *"Head to Explore to find something to play."* | No idea what the app is, where music comes from, or whether they need an account. |
| Explore | A libraries summary row, **Connect a computer**, **Add a plugin…**, then nothing | "Connect a computer" reads as *this app needs a PC I don't have*. |
| Add a plugin… | *Paste a GitHub link* / *Import a file* | A dead end. Nobody has a GitHub URL or a `.swayveplugin` file. |
| Anything failing | `Pairing failed: SocketException: …` | A stack-trace fragment in a music app. |

Nothing on that path says **your music, your sources, one player**, and nothing
says **there is no account**. The product's entire thesis is invisible until
somebody explains it out loud — which is precisely the thing Beta 1 is meant to
run without.

## 2. What already exists and is good

Worth being explicit, because most of the Beta 1 list is already built and the
plan below must not re-do it:

- **Empty states are a solved problem.** `EmptyState` (headline / message /
  action / tone) is used in 39 places. Home, Library, Albums, Artists, Songs,
  Downloads, Liked, Explore, search-no-results, per-filter-no-results, a
  library that didn't answer, a deleted album — all have written copy and most
  have an action. Item 6 of the brief is largely done; what it needs is a
  read-through, not a build.
- **Playback error copy already exists.** `PlayerController` has
  `_describePlaybackError`, retries an expired stream URL once before saying
  anything, and reports *"This song could not be reached…"* rather than an
  exception.
- **The scan already narrates itself** on the desktop: *READING YOUR MUSIC*,
  files processed of total, current file, real progress line.
- **Platform config is in order.** iOS has the background-audio mode, local
  network + Bonjour + camera usage strings, Live Activities. Android has
  INTERNET, multicast, foreground-service media playback and data sync,
  POST_NOTIFICATIONS, edge-to-edge, predictive back.
- **A real design system** (`lib/design/`), platform-adapted shells, and a
  settings kit that already draws iOS-flat and Android-carded menus.

## 3. What is missing, ranked

### P0 — nothing here is broken

Launch, database, library loading, scanning, playback and navigation all work
and are covered by tests. No P0 blocker was found. The P0 work is therefore
*keeping* it that way: no architectural change lands before Beta 1.

The one P0-adjacent gap is that **a crash today leaves no evidence**. `main()`
catches startup failures and shows `StartupErrorApp`, but there is no
`FlutterError.onError`, no `PlatformDispatcher.onError`, and no zone guard — so
a framework exception or an uncaught async error during a test session is gone
the moment the app is closed.

### P1 — must understand

| Gap | State |
|---|---|
| Onboarding | **Missing entirely.** No first-launch flow of any kind. |
| "No account required" | **Never said** anywhere a new user will look. |
| Local-first explanation | Said once, in Settings → About, after the fact. |
| Source setup | The destinations exist (pairing, plugins); nothing introduces them. |
| Music on the phone itself | **Not supported.** "On device" means *downloaded from a paired computer*. There is no way to play a file that is already on the phone. |
| Permission context | Camera is requested by the QR scanner with no preamble. |
| Error copy | Raw `$error` reaches the UI in pairing, connecting, library read, startup. |

### P1 — must diagnose

| Gap | State |
|---|---|
| Structured logging | **Missing.** 25 `debugPrint` calls, invisible in release. |
| Crash / error capture | **Missing.** Nothing is retained. |
| Diagnostics Centre | **Missing.** |
| Diagnostic export | **Missing.** |
| Build identification | Partial — `kAppVersion` exists; no build number, no channel, no release-mode flag. |

### P2 — must feel good

Read-through items rather than builds: empty-state copy, overflow and clipping,
mini-player overlap, artwork resolution, disabled controls without explanation.

---

## 4. The plan, in the order it is being done

1. **Structured logging + crash capture** — `lib/core/diagnostics/`. Levels,
   subsystems, an in-memory ring, a rotating file, redaction on the way in,
   and global handlers wired in `main()`. Everything else depends on it.
2. **Build identity** — version, build number, channel, release-mode flag,
   pinned to `pubspec.yaml` by a test so they cannot drift.
3. **Diagnostics Centre** — Settings → Beta → Diagnostics: app, device,
   library, sources, playback, errors, crashes; View Error Log, View Crash
   Log, Export.
4. **Onboarding** — a short, visually-driven first launch that says what the
   app is, that there is no account, and where music can come from; then a
   *Where's your music?* chooser that always offers **I'll do this later**.
5. **Music already on this phone** — the missing source. Pick files with the
   system picker (no OS media permission needed on either platform), copy them
   into the library, index them, play them.
6. **Error copy pass** — no exception text on screen; the exception goes to the
   log instead.
7. **Quality read-through** — empty states, overflow, spacing, the small things.

### Versioning

Beta builds are `1.2.0-beta.N`, with the build number incrementing every time
a binary is produced. The version goes *forward* from the shipped 1.1.0 rather
than back to 0.1.0, so `UpdateChecker` — which compares versions numerically —
cannot read an old release as newer than the beta a tester is holding.

## 5. The production-build audit

Checked against the actual release configuration rather than against what
`flutter run` does. Most of it is in better shape than expected:

| Risk | Finding |
|---|---|
| ProGuard / R8 | **Not a risk.** `android/app/build.gradle` never enables minification, so there is no shrinker to mis-configure and no keep-rules to get wrong. |
| Icon tree-shaking | **Verified, not assumed.** `music_artwork.dart:191` builds an `IconData` by codepoint rather than through `Icons.*` — the placeholder note drawn on every cover the app does not have — which is exactly the shape of bug that only appears in a release binary, with a tofu box on every artwork placeholder as the failure mode. A real `flutter build windows --release` shrinks `MaterialIcons-Regular.otf` to 14,724 bytes, and parsing that binary's `cmap` shows 98 codepoints kept, **U+E405 among them**. `const_finder` sees a `static const IconData` whether or not it was written as `Icons.something`. |
| iOS packaging | Swift Package Manager, not CocoaPods. Background audio, local networking, Bonjour and camera usage strings are all declared. |
| Android manifest | Complete: INTERNET, multicast, foreground-service media playback and data sync, POST_NOTIFICATIONS, camera not required. |
| Platform channels | `sound_engine` installs itself as the `just_audio` platform on Android and wraps it on iOS/Windows, in a load-bearing order documented in `main.dart`. Release-only breakage here would be silent — the equaliser would simply move nothing. Worth one explicit check on a real device. |
| **Release signing** | **Needs a decision.** `android/app/build.gradle` still signs release with the *debug* keystore. A debug keystore differs per machine, so a Beta 2 built anywhere else cannot install over Beta 1 — the tester has to uninstall, and uninstalling takes their library with it. Either mint a beta keystore now, or tell testers to expect it. |
| Logging in release | `debugPrint` is compiled out. Until the diagnostics work lands, a release build is silent — which is the whole reason it is P1. |

## 6. What landed

Against the plan in §4, in the order it was done.

**1. Structured logging + crash capture** — `lib/core/diagnostics/`.
`Log.debug/info/warn/error/fatal` across fifteen subsystems, a 1,000-event ring
that never grows, a rotating file capped at 512 KB × 2, and buffered writes
flushed on a timer — except errors and fatals, which flush immediately. It
cannot throw and cannot take the app down; an unwritable directory silently
leaves the ring running.

Redaction runs **on the way in**, not on the way out. The reasoning is in
`redaction.dart` and is worth repeating: the file lives in the same container
as the music, on a phone somebody else owns, and is the artefact most likely to
be picked up by a backup or a screenshot — none of which go through an export
path we control. The cost is that redaction is lossy and a bug needing the
exact URL is harder to see. That trade was taken deliberately. There is no
entropy heuristic: secrets are found by the company they keep, never by looking
random, because "any long random-looking string" would eat every track id and
plugin id in the log.

Crashes are caught by `FlutterError.onError`, `PlatformDispatcher.onError`, the
isolate error listener and a `runZonedGuarded` around the whole of `main()` —
the zone being outermost so that a failure while opening the database is inside
the net rather than outside it. A crash caught before storage resolves is
buffered and drained the moment there is a directory. Each one records the
preceding 40 events, so the file says what led up to it.

**2. Build identity** — `1.2.0-beta.1+3`, with `kBuildNumber`,
`kReleaseChannel` and `kIsReleaseBuild`, and a test that reads `pubspec.yaml`
off disk so the constants cannot drift from it.

**3. Diagnostics Centre** — Settings → Beta → Diagnostics, on both shells. App,
device, library, sources, playback, errors, crashes; a log viewer with a level
filter and selectable lines; a verbose-logging switch and a "clear the log"
action; and an export that renders a plain-text report written to be pasted
straight into a conversation. Export is clipboard-first on purpose: on iOS the
documents folder is not exposed to Files and on modern Android the app's own
storage is not browsable, so a Save button on a phone would write somewhere
nobody can reach and report success.

It is honest about what it cannot know. There is no `device_info_plus`, so the
report says the device model is not collected rather than guessing. Nothing
exposes process start time, so "session" is labelled as measured from the first
line in the log. A crash log with no readable timestamp says so.

**4. Onboarding** — three pages and a chooser. *Your music. Your sources. One
player.* → **NOTHING TO SIGN UP FOR** → *Where's your music?*. Skip is on every
page. The flag is written on every exit including the back gesture, because an
introduction that returns tomorrow is a nag. Every route out of the chooser
lands in the working app, including backing out of pairing.

**5. Music already on this phone** — the missing source. The system document
picker, which needs no media permission on either platform; files are copied in
rather than referenced, because an iOS picker URL is not durably readable
afterwards; tags come from the existing extractor rather than a second one;
duplicates are caught by SHA-256, including the case where a paired computer
had already described the file but this phone never downloaded it — that row is
filled in rather than duplicated. One bad file cannot kill the batch, and every
skip now says why in the log.

**6. Error copy** — no exception, status code, path, port or SDK field reaches
a screen any more. The plugin catalogue keys off the SDK's stable `code` (which
nothing had ever read) instead of forwarding `SwayvePluginException.message`,
which the SDK documents as developer text. Six HTTP status codes on the pairing
and download paths became sentences that distinguish the cases a person can act
on differently. Every replacement logs the original in the same breath.

**7. Quality** — a shared `Pressable` primitive now gives pressed feedback and
a haptic to list rows, tiles and headings across nineteen files, using the
`pressOverlay` token that existed and was read by nothing. Non-square artwork is
no longer stretched. The media notification has a real monochrome status icon
instead of a white blob, and preloaded artwork is downscaled. Four names for
one flow became `LibraryWords.connect`. Plus the overflow, safe-area, ink and
tap-target fixes listed in §7 below.

### Where the suite stands

**1,448 tests, all passing** — 144 more than the 1,304 the work started from —
and `flutter analyze` clean across the repository.

Nine failures surfaced on the first full run after integration, and all nine
were worth having:

- Eight were the Diagnostics screen's own tests, and the cause was a genuine
  hole in the *host* rather than in the screen. The verbose-logging switch is
  an `AdaptiveSwitchRow`, which on Windows is WinUI's `ToggleSwitch` and
  asserts without a `FluentTheme` above it. The test host supplied only a
  `MaterialApp`, so it passed on a Mac and threw on the machine this app's
  desktop half is actually built on. Fixed by mirroring what `app.dart` really
  does — the Fluent theme in `MaterialApp.builder`, above the navigator —
  rather than by working around it, because a host that differs from the real
  tree is a test that can pass while the app is broken.
- One was `explore_browse_chips_test` pinning the literal `'Connect a
  computer'`. It now asserts through `LibraryWords.connect`, which is what the
  test was actually about: that an empty library still offers the way out. The
  wording is owned in one place and has already changed once.

### Still open, deliberately

| Item | Why it is not done |
|---|---|
| **Android release signing** | Still the debug keystore. Needs a decision — see §5. This is the one item that affects testers directly: Beta 1 → Beta 2 will not install over the top, and uninstalling takes the library with it. |
| Desktop transport strip has no `lastError` reader | Beta 1 is a phone test; the phone's mini player now announces failures. |
| Desktop `warning` / `issues` still not shown in the interface | They now reach the log and the diagnostic export, so they are no longer swallowed. Building a desktop warnings surface is a feature. |
| Placeholder artist/album names | Spellings aligned; parsing to empty touches the scanner and four desktop features that key off the literal. Post-beta. |
| `cloudflared_binary.dart` doc | Says it writes "a sentence for the sharing screen"; it is log-only now. Cosmetic. |

### Explicitly out of scope for Beta 1

- Analytics or any account infrastructure (asked for, deliberately).
- An in-app plugin directory. Plugins stay link-and-file import for Beta 1;
  whether testers find them without help is one of the questions the beta is
  supposed to answer.
- Any architectural change to sync, the database or the player.
