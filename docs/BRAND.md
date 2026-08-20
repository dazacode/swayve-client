# Swayve — the identity

> **The music app that moves with you.**

This is the identity's build half: where the mark lives, how it is drawn, and
what each platform is handed. The voice and positioning are a separate document.
`docs/DESIGN_SYSTEM.md` owns what the interface looks like; this owns what the
product is called and what it wears on a home screen.

---

## The one-screen summary

```text
NAME              Swayve — sway (motion) + wave (signal)
MARK              a heavy geometric S, then a four-bar level meter
SOURCE            assets/logo.svg — one file, currentColor, no fixed size
ACCENT            Signal Blue #4D6BFF — the icon's only colour decision
GROUND            white mark on blue in light, blue mark on #090909 in dark
iOS               ios/Runner/AppIcon.icon — two Liquid Glass layer groups
ANDROID           adaptive icon: flat blue ground, vector mark, monochrome layer
DERIVED           every PNG and .ico — tool/make_icons.ps1 regenerates them
```

---

## The mark

Two elements, one optical axis:

| | | |
|---|---|---|
| **the S** | `0 … 486.77` × `5.38 … 668.72` | the letterform, flat terminals, heavy |
| **the wave** | `525.19 … 835.41` × `0 … 675.82` | four bars: 439, 676, 291, 116 tall |

The bars rise then decay — a level meter caught mid-decay rather than four
decorative strokes. Every one of them is centred on `y = 337.9`, and so is the
S, so the whole mark sits on a single line and any placement of it is a plain
bounding-box centring. Nothing in this repo nudges the two halves apart.

### The files

| File | What it is |
|---|---|
| `assets/logo.svg` | **the master.** The full lockup. Everything else is cut from it |
| `assets/brand/swayve-glyph.svg` | the S alone |
| `assets/brand/swayve-wave.svg` | the four bars alone |
| `assets/brand/icon-master.svg` | the lockup laid into a 1024 icon canvas, for rasterising |

The three marks are drawn with `fill="currentColor"` and carry a `viewBox` and no
`width`/`height`. That is the whole of "responsive" for a vector: it takes the
size of whatever box it is put in and the colour of whatever text it sits in, so
a single file serves a 16px favicon and a poster, on either ground, without a
second copy tinted white. They are build-time sources and deliberately **not** in
`pubspec.yaml`'s asset list — nothing in the Flutter app renders SVG, and listing
them would ship three files no code can open.

The paths are cubic-only on purpose. Arcs are valid SVG and every browser draws
them, but Android's `PathParser` is the fussiest thing that reads this geometry,
so the optimiser is told to leave the curves alone (`makeArcs: false`).

---

## The app icon

The lockup is set to **660pt tall on a 1024pt canvas** — 64.5% — and centred.
That was chosen by drawing it: taller crowds the squircle's corners, shorter
reads as timid, and at 660 the S still carries the icon when the bars have
collapsed into a smear at 29pt.

### iOS 26 — `ios/Runner/AppIcon.icon`

An Icon Composer bundle, not an image. `icon.json` describes two layer groups —
the wave behind, the S in front — and the system supplies the specular
highlight, the shadow, the translucency and the parallax at draw time. The two
groups never overlap, so their depth reads as depth rather than as one shape
muddying another.

| Appearance | Ground | Mark |
|---|---|---|
| light | Signal Blue | white |
| dark | `#090909`, the app's own canvas | Signal Blue |
| tinted | system | `automatic` — iOS derives it |

Dark is an inversion rather than a dimming, because Signal Blue on near-black is
what the product already looks like with nothing playing.

`ios/Runner/Assets.xcassets/AppIcon.appiconset` still holds flat PNGs. The
deployment target is iOS 13, and everything before iOS 26 draws those. Both
sources are named `AppIcon`, and `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS`
is what lets the two coexist: the `.icon` wins on 26, the catalogue serves the
rest. The PNGs have no alpha channel — the App Store rejects icons that do.

**This needs Xcode 26.** Both workflows run `macos-26` for that reason. An older
toolchain does not error on the `.icon`, it ignores it, and the build quietly
ships the flat icon instead.

### Android — adaptive, `mipmap-anydpi-v26`

Three layers, the way Android wants them:

- **background** — `@color/ic_launcher_background`, flat Signal Blue. No artwork.
  The launcher parallaxes the foreground against it, and a busy ground would
  fight that.
- **foreground** — `ic_launcher_foreground.xml`, the mark as a `VectorDrawable`.
- **monochrome** — `ic_launcher_monochrome.xml`, the same geometry again, for
  Android 13+ themed icons, where the system supplies the colour.

The mark is **54dp wide inside the 108dp viewport**. That number is measured, not
guessed: rendered at full width, the furthest point of the mark from its centre
sits at `0.605 ×` its own half-width — the S's bottom-left shoulder, not any of
the bars. At 54dp that lands at a radius of 32.7dp, just inside the 33dp circle
Android guarantees every launcher mask will keep. So a full-circle mask clips
nothing.

`android:roundIcon` is declared and resolves at both ends: the adaptive icon on
API 26+, and real circular PNGs for the API 24–25 launchers that ask for it.

### Windows

`windows/runner/resources/app_icon.ico`, nine sizes from 16 to 256.

### Linux

No `.ico`-equivalent single file — Linux icons are rasterised straight from
`assets/brand/icon-master.svg` at packaging time via `rsvg-convert`
(`tool/linux_package_common.sh`'s `install_hicolor_icons`), into a standard
freedesktop `hicolor` theme tree (16 through 512px, plus the scalable SVG
itself) that AppImage, `.deb` and `.rpm` each install their own copy of. The
running window's own icon is separate again: `my_application.cc` points every
window Swayve creates at a bundled `data/icon.png`
(`gtk_window_set_default_icon_from_file`) so the window has an icon before the
desktop's icon theme has even been consulted — without it, a dev build or an
AppImage run outside a full desktop-menu install would draw a blank/generic
window icon regardless of what the `.desktop` entry says.

---

## Regenerating

```powershell
pwsh tool/make_icons.ps1
```

Rasterises `assets/brand/icon-master.svg` into the iOS catalogue, the Android
mipmaps and the Windows `.ico`. It needs Edge or Chrome (to draw the SVG) and
ImageMagick (for everything after) — a Windows-only script for that reason.
Linux's icons are rasterised separately, at packaging time rather than as a
committed artefact — see the Linux section above.

It deliberately does **not** touch the vectors — the `.icon` bundle, the
`VectorDrawable`s or the marks themselves. Those are hand-kept, and on iOS 26
and Android 8+ they are the icon; the PNGs the script writes only serve the
older half of each platform.

If the mark itself ever changes, the transforms to redo by hand are recorded at
the top of each generated file, and both are a straight centring of the source
bounding box: `scale 0.976591, translate (104.0729, 182)` into 1024 for iOS, and
`scale 0.0646389, translate (27, 32.1579)` into 108 for Android.

---

## The name

The app is Swayve everywhere a person can read it, and `music_sync` everywhere a
machine can. That split is the rule, and it is not squeamishness — the strings on
the right-hand side are things other software has already written down.

**Renamed** — the display name on all four platforms (`CFBundleDisplayName`,
`CFBundleName`, `android:label`, the Windows window title and version resource,
the Linux `.desktop` entry's `Name=` and GTK application ID), about forty
strings of user-facing copy, the `User-Agent` this app sends to
GitHub, MusicBrainz and Wikipedia, the `SwayveApp` widget, and the release
artefacts (`Swayve-v1.1.0-arm64-v8a.apk` and friends).

**Kept, deliberately:**

| What | Why touching it breaks something |
|---|---|
| `dev.seanmusic.musicSync`, `dev.seanmusic.music_sync` | not a rename, a new app — every installed copy loses its upgrade path |
| `dev.seanmusic.music_sync/…` method and event channels | the Kotlin and Swift halves answer on those exact names |
| `dev.seanmusic.music_sync.secrets` Keystore alias | the pairing token is filed under it; a new alias is a phone that has forgotten its computer |
| `dev.seanmusic.music_sync.playback` notification channel | a new ID resets every notification preference the user has set |
| `%APPDATA%/MusicSync/` | the library, the database and the artwork cache live there. Renaming it without a migration is a first run with no music in it |
| `music_sync.exe`, and so `InternalName` / `OriginalFilename` | the version resource has to describe the binary CMake actually produces |
| the `music_sync` Dart package | every `import` in the repo, for no visible gain |

Renaming that right-hand column is a data-migration job, not a branding one. It
wants a release that moves the folder, re-files the Keystore entry and forwards
the old channel IDs — and it should not ride along with an icon change.

## The wordmark

There is no drawn wordmark, and for now there deliberately isn't one: the desktop
rail sets **SWAYVE** in Geist Black at 22pt with `-1.1` tracking, and collapses to
**S** when the rail does. That is a typeface the app already ships and a token it
already has, which is the cheapest possible way to have a wordmark that is
consistent with everything around it — and the brief asks for a typography-led
identity rather than an illustrated one.

It shortens between rail widths, which the previous mark (`M/S`) explicitly
refused to do. Six glyphs took that option away: `SWAYVE` does not fit the 48pt
lane a collapsed rail leaves, and a `Text` that does not fit wraps. The letter it
falls back to is the same one the app icon falls back to at 29pt, so the pair
reads as one identity at two sizes rather than as two marks. The reasoning is
kept next to the code, in `_Wordmark` in `lib/app/shell/desktop_sidebar.dart`.

## Not done

- **No drawn wordmark.** If the name is ever set as artwork rather than as live
  type, it belongs beside the marks in `assets/brand/` and the rail should read
  it from there.
- **Nothing has been seen on a phone.** The icon has been rendered and measured
  on Windows and compiled into a debug APK; no phone has drawn it, and no Mac has
  compiled the `.icon` bundle yet — CI is the first thing that will. Linux is
  the one desktop exception: its `hicolor` icon set and window icon are both
  confirmed drawing correctly, in a packaged AppImage/`.deb`/`.rpm` install and
  in a dev build alike.
- **The name is not cleared.** The brand brief gates real investment on a
  USPTO / App Store / entity-name check. Nothing here is expensive to redo, but
  that check should land before this goes near a store listing.
