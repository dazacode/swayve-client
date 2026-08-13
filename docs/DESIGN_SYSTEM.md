# Graphic Player — the design system

> **Flat. Fast. Graphic. Personal.**
> *Your music, without the noise.*

Everything visual comes from `lib/design/`. One import:

```dart
import '../../design/design.dart';   // adjust depth
```

---

## The one-screen summary

```text
BLACK CANVAS          #090909, near-black not pure black
BIG TYPE              Geist, 900 weight, negative tracking
SMALL UTILITY LABELS  RECENTLY ADDED / 12
SQUARE ALBUM ART      album = square, artist = circle, playlist = soft square
SOLID SURFACES        no glass, no blur, no gradient backgrounds
SIGNAL BLUE           #4D6BFF, used only for "this is the live thing"
MINIMAL RADIUS        6 / 10 / 14, pill only when semantic
MINIMAL SHADOW        hierarchy comes from surface value, not elevation
FAST MOTION           100 / 160 / 220 / 320ms
NATIVE INTERACTIONS   platform owns behaviour, we own appearance
MUSIC FIRST           artwork is content, not decoration
```

---

## Tokens

| Class | Use |
|---|---|
| `AppColors` | `canvas` `surface` `surfaceRaised` `divider` `textPrimary` `textSecondary` `textDisabled` `accent` `accentPressed` `accentHover` `accentWash` `positive` `caution` `negative` |
| `AppType` | `hero` `display` `heading` `section` `title` `body` `metadata` `caption` `utility` `mono` `monoSmall`, plus `heroFor(width)` / `displayFor(width)` |
| `AppSpace` | `xxs 4` `xs 8` `sm 12` `md 16` `lg 24` `xl 32` `xxl 48` `xxxl 64` |
| `AppRadii` | `small 6` `medium 10` `large 14` `pill`, plus `allSmall` `allMedium` `allLarge` `allPill` `topLarge` |
| `AppMotion` | `instant 100` `fast 160` `standard 220` `expressive 320`; `curve` `entrance` `exit`; **`AppMotion.of(context, d)`** honours reduce-motion |
| `AppSizes` | `sidebarWidth 232` `playerBarHeight 80` `miniPlayerHeight 62` `tabBarHeight 56` `rowArtwork 44` `gridMinTile 168` `minTouchTarget 44` |
| `Layout` / `Breakpoint` | `compact` `medium` `expanded` `wide` `ultrawide`; `Layout.of(context)`, `Layout.gutter()`, `Layout.gridColumns(w)`, `Layout.maxContentWidth()` |
| `context.music` | `MusicTheme` — `playerSurface` `nowPlaying` `onDevice` `syncing` `offline` `lossless` `rowHover` `rowSelected` |

Never write a raw `Color(0xFF…)`, `fontSize:`, or odd `EdgeInsets` number. If the
value isn't in a token, it belongs in a token first.

## Components

```dart
MusicArtwork(size:, shape:, path:, label:, heroTag:)   // shape decides geometry
ArtworkShape.album | .artist | .collection
MediaTileLabel(title:, subtitle:, centered:)

MusicTrackRow(track:, onTap:, onMore:, onContextMenu:, isCurrent:,
              isPlaying:, showArtwork:, index:, subtitle:, trailing:)
EqualizerGlyph(animating:)

AlbumTile(album:, onTap:, onPlay:, width:)
ArtistTile(artist:, onTap:, width:)
MediaShelf(itemCount:, itemBuilder: (ctx, i, width) => …, maxItemWidth:)

SectionHeader(title:, count:, actionLabel:, onAction:, expressive:)
UtilityLabel(text, trailing:)                 // RECENTLY ADDED / 12
StatusLabel(label, tone:, showDot:)           // StatusTone.positive/active/…
Availability.onDevice | .onPc | .syncing | .available | .offline | .failed
QualityBadge(spec, detail: QualityDetail.tier | .full)

PlayButton(isPlaying:, onPressed:, size:, loading:)   // large 64 / medium 48 / small 32
TransportButton(icon:, onPressed:, semanticLabel:, active:, badge:, tooltip:)
ProgressLine(value:, height:, color:)

EmptyState(headline: 'NOTHING\nHERE YET.', message:, actionLabel:, onAction:, tone:)
```

---

## Poster mode — the editorial register

Content pages are **art-directed by the record**, not decorated by it. A yellow
sleeve makes a yellow screen with black type on it. The dark canvas remains the
neutral ground for utility surfaces (settings, sync, search results); posters are
for Now Playing, album, artist and the library mastheads.

```dart
PosterField(artworkPath: track.artworkPath, seed: track.albumKey, child: …)

PosterSurface.inkOf(context)      // black or white, decided by contrast
PosterSurface.inkSoftOf(context)  // the same ink, stepped back
PosterPalette.cached(path)        // sync, for a correct first frame
BleedHeadline('Kendrick Lamar')   // oversized type allowed to leave the viewport
PosterTabs(labels:, index:, onChanged:)   // huge scrollable masthead tabs
```

`PosterField` handles the field colour, the cross-fade, and pushes the ink into
`DefaultTextStyle` — so a plain `Text` inside one is already legible. **Never
hard-code a colour inside a poster**; read the ink.

Composition rules for this register:

1. **One dominant visual idea per page.** Decide it before laying anything out.
2. **One or two huge typographic elements**, and no more.
3. **Let type leave the viewport.** A word cropped by the edge reads as a printed
   page; a word that always fits reads as a form.
4. **Artwork is large enough to be the composition**, not a thumbnail beside it.
5. **Asymmetry over grids** — offset and overlap deliberately; equal tiles in
   equal rows is the dashboard reflex.
6. **Square artwork, hard edges.** Minimal radius, no shadow, no blur.
7. **Controls stay graphic** — flat black or white shapes on the field, never
   glossy, never floating on their own little surface.

## Rules that are not negotiable

1. **Play is always a filled accent circle** — on the dark canvas. Nothing else
   in the product is one.
   **Poster-mode exception:** Signal Blue dropped on a field taken from a record
   is either invisible (a blue sleeve) or a second hue arguing with the first (a
   red one), and it re-introduces the "control floating on its own little
   surface" this register forbids. On a poster, play is either the ink-filled
   disc with the glyph knocked out in the field colour, or a flat ink glyph where
   **scale** carries it — 76pt against 44pt for prev/next. Do not re-litigate
   this per screen.
2. **Shuffle / repeat / prev / next are never filled.** Icon only; accent + dot when on.
3. **The current track is marked twice** — accent type *and* `EqualizerGlyph`.
4. **Album track lists pass `showArtwork: false`.** Mixed-source lists keep it.
5. **Artist art is circular, album art square.** Always, at every size.
6. **No `BackdropFilter`, no glass, no gradient backgrounds, no big shadows.**
   Separate with surface value, space and type.
7. **No nested cards.** A section is a header and some content on the canvas.
8. **Signal Blue is rationed.** Play, progress, current row, active nav, live sync.
   If a screen has more than about three blue things, one of them is wrong.
9. **Never state anything with colour alone.** Every status carries a word.
10. **Technical detail is opt-in.** Track rows show song / artist / album. Codecs,
    bitrates, IPs and ports live behind an overflow menu or an Advanced section.
11. **Lists are lazy.** `ListView.builder`, `GridView.builder` or slivers — never a
    `Column` inside a `ListView` with a `for` loop over the library.
12. **Motion goes through `AppMotion.of(context, …)`** so reduce-motion works.

## Consumer vocabulary

| Say | Never say |
|---|---|
| On device / On PC / Syncing / Available / Offline | cached, remote, LAN, node, HTTP |
| Your PC · Connected · Library up to date | server running on 192.168.1.20:45777 |
| Syncing / 12 new · 8 of 12 | GET /tracks 206 Partial Content |

Raw addresses, ports and protocol numbers are allowed **only** under an explicitly
labelled Advanced disclosure.

---

## Migration note

`lib/app/theme/tokens.dart` (old `AppColors`, `AppText`, `AppSpacing`, `AppRadius`,
`AppSizes`, `AppMotion`) still exists for screens not yet migrated. Its palette has
already been repointed at Signal Blue, so the two systems agree on colour.

**A migrated file imports `design/design.dart` and not `app/theme/tokens.dart`** —
both declare `AppColors`, `AppMotion` and `AppSizes`, so importing both is an
ambiguous-import error. When a migrated file still needs something from
`core/widgets/common.dart`, hide the overlapping names:

```dart
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
```

`core/widgets/adaptive.dart` stays: `showAdaptiveMenu`, `showAdaptiveConfirm`,
`AdaptiveSwitch`, `AdaptiveSpinner` and `AppIcons` are platform behaviour, which is
the half of the product the design system deliberately does not own. Import it with
`hide AppScrollBehavior` (the design system owns that one now).
