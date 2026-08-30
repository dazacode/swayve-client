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
TWO GROUNDS           #090909 by default, #F4F4F5 when asked. Dark is home.
BIG TYPE              Geist, 900 weight, negative tracking
SMALL UTILITY LABELS  RECENTLY ADDED / 12
SQUARE ALBUM ART      album = square, artist = circle, playlist = soft square
SOLID SURFACES        no glass, no blur, no gradient backgrounds
ONE ACCENT            the playing record's colour, and only "the live thing"
SIGNAL BLUE           #4D6BFF, the brand — what it wears with nothing playing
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
| `AppColors` | The **dark ground's defaults**, and nothing live. Same names as ever, and a widget that reads one is a widget pinned to one theme |
| `GroundPalette` | `canvas` `surface` `surfaceRaised` `divider` `dividerStrong` `textPrimary` `textSecondary` `textDisabled` `hoverOverlay` `pressOverlay` `artworkPlaceholder` `artworkPlaceholderMark` `scrim` `positive` `caution` `negative`, plus `highContrast`; four instances — `.dark` `.light` `.darkHighContrast` `.lightHighContrast` — reached through `.of(brightness, {highContrast})` |
| `AccentPalette` | `base` `hover` `pressed` `wash` `onAccent` `field` `onField`; `AccentPalette.from(seed, ground:)`, `.fromTint(tint, ground:)`, `.signal`, `.signalFor(ground)` |
| `relativeLuminance` / `contrastRatio` | WCAG maths, in `theme/contrast.dart`, shared by `AccentPalette` and `PosterPalette` |
| `AppType` | `hero` `display` `heading` `section` `title` `body` `control` `metadata` `caption` `utility` `mono` `monoSmall`, plus `heroFor(width)` / `displayFor(width)`. **No style carries a colour** — see below |
| `AppSpace` | `xxs 4` `xs 8` `sm 12` `md 16` `lg 24` `xl 32` `xxl 48` `xxxl 64` |
| `AppRadii` | `small 6` `medium 10` `large 14` `pill`, plus `allSmall` `allMedium` `allLarge` `allPill` `topLarge` |
| `AppMotion` | `instant 100` `fast 160` `standard 220` `expressive 320`; `curve` `entrance` `exit`; **`AppMotion.of(context, d)`** honours reduce-motion |
| `AppSizes` | `sidebarWidth 232` `sidebarCollapsed 72` `playerBarHeight 96` `miniPlayerHeight 56` `miniPlayerArtwork 40` `tabBarHeight 56` `rowArtwork 44` `gridMinTile 168` `maxProseWidth 680` `minTouchTarget 44` |
| `HeroArtwork` | `disc` `cover` `portrait` `feature` — the `(floor:, ceiling:)` clamp for the one oversized image on a poster screen |
| `Layout` / `Breakpoint` | `compact` `medium` `expanded` `wide` `ultrawide`; `Layout.of(context)`, `Layout.gutter()`, `Layout.gridColumns(w)`, `Layout.maxContentWidth()` |
| `context.music` | `MusicTheme` — every `GroundPalette` slot, plus `accent` `accentHover` `accentPressed` `accentWash` `onAccent` `accentField` `onAccentField` `playerSurface` `playerBorder` `nowPlaying` `onDevice` `syncing` `offline` `lossless` `rowHover` `rowSelected`. **This is where a widget reads colour.** |
| `context.accent` | the live accent, for the common case where that is all a widget wants |

Never write a raw `Color(0xFF…)`, `fontSize:`, or odd `EdgeInsets` number. If the
value isn't in a token, it belongs in a token first.

### Colour comes from `context.music`, never from a constant

Both halves of the palette are live now. The accent is the playing record's
colour; the ground is light or dark. Both ride the same `ThemeExtension`, so
both cross-fade when they change, and both are read the same way:

```dart
context.music.canvas          // the live ground
context.music.textSecondary
context.music.accent          // the live accent
AppColors.canvas              // the DARK DEFAULT. Not the live value.
```

**`AppType` styles carry no colour at all.** They used to — `hero` was
near-white, `metadata` grey — and that was fine while there was one ground and
a category error the moment there were two: a `const TextStyle` cannot hold two
colours, and about a hundred and eighty call sites were passing one to a `Text`
as though it could. A type token is size, weight, tracking and leading. Colour
arrives through `DefaultTextStyle`, which `AppTheme` fills from the ground:

```dart
Text(title, style: AppType.title)                                  // primary
Text(artist, style: AppType.metadata
    .copyWith(color: context.music.textSecondary))                 // secondary
Text(x, style: AppType.caption
    .copyWith(color: context.music.textDisabled))                  // dim
```

A bare `AppType.metadata` is not an error and does not throw. It renders at
*primary*, which collapses the hierarchy of a row silently — so the quieter
voices state their colour.

## Components

```dart
MusicArtwork(size:, shape:, path:, label:, heroTag:)   // shape decides geometry
ArtworkShape.album | .artist | .collection
MediaTileLabel(title:, subtitle:, centered:)

MusicTrackRow(track:, onTap:, onMore:, onContextMenu:, isCurrent:,
              isPlaying:, dimmed:, dimmedLabel:, liked:, onToggleLike:,
              showArtwork:, index:, subtitle:, trailing:)
EqualizerGlyph(animating:)

VinylDisc(size:, label:, artworkPath:, discImagePath:, spinning:, heroTag:)

LikeButton(state:, onPressed:, semanticLabel:, color:, dimColor:)
LikeButton.track(liked:, …)                   // the two-state form
LikeState.none | .some | .all                 // outline / half / filled

AlbumTile(album:, onTap:, onPlay:, like:, width:)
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

Pressable(onTap:, onLongPress:, onSecondaryTap:, child:)      // rows, headings
Pressable.builder(builder: (ctx, state) => …)                 // when the content moves with the state
Pressable(overlay: false, pressedScale: Pressable.cardScale)  // tiles, cards, chips
PressHaptic.tap | .toggle | .none
```

---

## Two grounds

The product was dark-only for its whole life, and this document argued that the
decision was a decision rather than an omission: **album artwork is photographic
and reads against black the way a record sleeve reads against a shelf, and a
light build would need a second set of artwork treatments to look like
anything.**

That argument was true. It has been overruled, and it is worth being precise
about what overruled it, because the argument was not *wrong* — it was answering
a question nobody asked. It defends dark as the better ground for looking at
covers. People asking for a light theme are not disputing that. They are using
the app in daylight, or beside every other window on a white desktop, or they
find a black screen at 300 nits genuinely painful to read. None of those are
settled by pointing at how good a sleeve looks on black.

So there are two grounds, and a setting. **Dark remains the ground the product
is designed in** and the one `ThemeMode.system` hands to anybody whose platform
has not said otherwise.

### What the light ground costs

Stated plainly, because the honest version of "we added a light theme" is not
"and it is just as good".

* **Covers stop being objects.** On black, a square of artwork with no border
  reads as a thing sitting on a shelf. On `#F4F4F5` the same square reads as a
  bright rectangle printed on paper. Nothing in the design compensates for this
  and nothing sensibly could — a border round every cover would be a different
  product.
* **The poster register changes meaning.** A saturated field arriving after a
  near-black page is an *intensification* of that page: same family, more
  volume. Arriving after a white page it is a *departure* — a colour plate
  inserted into a document. Now Playing, the album and artist pages and the
  phone's feature card all still work, and they read as a bigger jump than they
  were designed to be.
* **The accent loses its brightness.** `AccentPalette` normalises against the
  ground it will be read on, and on white that means walking *down* until the
  colour clears 4.6:1. A yellow record's accent on a light page is a dark olive,
  because a legible yellow on white does not exist. The hue survives; the
  vividness does not.
* **The status colours give up about half their contrast.** `#3ECF7E` measures
  9.89:1 on black and 1.83:1 on `#F4F4F5`. There is no green that is both
  recognisably green and readable as 11px type on white, so the light ground's
  are darkened to a shade under 5:1.
* **"Raised" stops meaning lighter.** On dark the ramp runs
  `#090909 → #121212 → #1B1B1B`, away from the canvas in one direction. On light
  `surface` is already `#FFFFFF` and there is nowhere above white to go, so
  `surfaceRaised` turns around and goes *down* to `#E9E9EB`. The name survives
  because "raised" always meant *separated from the surface it sits on* — an
  inset control on paper is sunk, not floated — but it does mean a menu on the
  light ground is darker than the page it floats over.

### The two palettes

`GroundPalette.dark` is byte-for-byte the palette that shipped; a test asserts
it against `AppColors` slot by slot, because a light theme that also quietly
restyled the dark one would make every visual regression in this change
impossible to attribute.

`GroundPalette.light` was built by measuring against it rather than by picking
greys that looked right. Each figure below was taken with `contrastRatio`, and
the target for each was the number the dark ground already holds:

| slot | dark | light | light measures | dark measures |
|---|---|---|---|---|
| `canvas` | `#090909` | `#F4F4F5` | — | — |
| `surface` | `#121212` | `#FFFFFF` | 1.10:1 on canvas | 1.06:1 |
| `surfaceRaised` | `#1B1B1B` | `#E9E9EB` | 1.21:1 on surface | 1.09:1 |
| `divider` | `#242424` | `#E0E0E4` | 1.32:1 on surface, 1.09:1 on raised | 1.21:1 / 1.11:1 |
| `dividerStrong` | `#323232` | `#D4D4D8` | 1.48:1 on surface | 1.46:1 |
| `textPrimary` | `#F7F7F5` | `#0A0A0A` | 18.01:1 on canvas | 18.56:1 |
| `textSecondary` | `#929292` | `#57575F` | 6.51:1 on canvas | 6.40:1 |
| `textDisabled` | `#5F5F5F` | `#8A8A93` | 3.11:1 on canvas | 3.12:1 |
| `hoverOverlay` | `0x0DFFFFFF` | `0x0D000000` | 1.114:1 step | 1.110:1 |
| `pressOverlay` | `0x1AFFFFFF` | `0x1A000000` | 1.247:1 step | 1.252:1 |
| `artworkPlaceholder` | `#1B1B1B` | `#E4E4E7` | — | — |
| `artworkPlaceholderMark` | `#3A3A3A` | `#B8B8BE` | 1.56:1 on the fill | 1.51:1 |
| `scrim` | `0x99000000` | `0x99FFFFFF` | — | — |
| `positive` | `#3ECF7E` | `#11793F` | 4.99:1 on canvas | 9.89:1 |
| `caution` | `#E7B23C` | `#8A6206` | 4.99:1 on canvas | 10.27:1 |
| `negative` | `#E5484D` | `#BE2429` | 5.50:1 on canvas | 5.09:1 |

Two of those were proposed as round Zinc values and did not survive being
measured. `divider` was to be `#E4E4E7`, which holds 1.27:1 on white — right —
and 1.05:1 on `surfaceRaised`, which is not: the hairline round a menu simply
disappeared, and menus are the one place this product puts a rule and a fill
together. `textSecondary` was left open above 4.5:1 and is set at 6.51:1,
matching dark's 6.40:1, because AA is the floor for a colour that has to be read
and not the target — the step between primary and secondary text is a
*composition* decision and should not change when the lights come on.

The washes keep their alpha and only swap their ink, and that is measured rather
than assumed symmetrical: 5% white on `#090909` is a 1.110:1 step and 5% black on
`#F4F4F5` is 1.114:1. Four thousandths apart, so there is nothing to tune.

The scrim is mirrored rather than kept black, because a scrim exists so the
ground's *own* text colour survives being put on top of something the ground
does not control. Dark type needs what is underneath pushed towards white.

### The setting

`ThemeController` (in `core/services/`, shaped after `AccentController`) holds
`ThemeMode.system` by default and persists the choice. Settings offers "Follow
the system", "Dark" and "Light" as a section directly above **Colour**, and the
two are deliberately not one control: this one asks whether the page is black or
white, and the one below asks where the accent comes from. Merged, they would be
six rows of two unrelated radio groups looking like one.

`lib/app/app.dart` builds **both** themes on every rebuild and hands
`MaterialApp` a `themeMode`, rather than picking one here. Under
`ThemeMode.system` the platform decides, and it can change its mind at sunset
without telling the widget anything — picking here would mean the app failed to
follow the system exactly when following the system is the whole setting. The
seed is normalised once per ground, because one record genuinely produces two
different accents.

### The reinforced grounds

There is a third setting, and the product does not own it. Every desktop and
mobile platform has a system-wide **high contrast** switch, and Flutter 3.47
started answering `MediaQuery.highContrastOf` on Android as well as on Apple's
platforms — which is what made this worth building, because until then the
setting was readable on a minority of the devices this app runs on.

`GroundPalette.darkHighContrast` and `.lightHighContrast` are what the product
wears when it is on. **They are not a third and fourth theme.** They are the two
grounds with every separation in them widened until it can be seen, and nothing
else about the design changes: same tokens, same components, same type scale,
same rule that a widget reads colour from `context.music`.

The dividers are the point, and they are why this could not be done by simply
brightening the text. This design separates with a single rule and a gap rather
than with card outlines and shadows, so a hairline at 1.21:1 is not decoration —
it is the *only* thing saying where one track row ends and the next begins. The
reinforced grounds put every rule past 3:1, the WCAG floor for a non-text
element, on all three surfaces it gets drawn on.

| slot | dark HC | measures | light HC | measures |
|---|---|---|---|---|
| `canvas` | `#000000` | — | `#EBEBED` | — |
| `surface` | `#1A1A1A` | 1.21:1 on canvas | `#FFFFFF` | 1.19:1 on canvas |
| `surfaceRaised` | `#2E2E2E` | 1.28:1 on surface | `#D6D6DB` | 1.45:1 on surface |
| `divider` | `#76767F` | 3.87:1 on surface *(was 1.21:1)* | `#76767F` | 4.50:1 on surface *(was 1.32:1)* |
| `dividerStrong` | `#A9A9B2` | 7.46:1 on surface *(was 1.46:1)* | `#3F3F46` | 10.44:1 on surface *(was 1.48:1)* |
| `textPrimary` | `#FFFFFF` | 21.00:1 on canvas | `#000000` | 17.64:1 on canvas |
| `textSecondary` | `#D4D4DA` | 14.23:1 *(was 6.40:1)* | `#3A3A42` | 9.46:1 *(was 6.51:1)* |
| `textDisabled` | `#9A9AA4` | 7.53:1 *(was 3.12:1)* | `#5F5F68` | 5.31:1 *(was 3.11:1)* |
| `hoverOverlay` | `0x1FFFFFFF` | — | `0x1F000000` | — |
| `pressOverlay` | `0x33FFFFFF` | — | `0x33000000` | — |
| `artworkPlaceholderMark` | `#9A9AA4` | 4.87:1 on the fill *(was 1.51:1)* | `#5F5F68` | 4.36:1 *(was 1.56:1)* |
| `positive` | `#5BE49B` | 13.02:1 *(was 9.89:1)* | `#0A5527` | 7.53:1 *(was 4.99:1)* |
| `caution` | `#FFC94D` | 13.71:1 *(was 10.27:1)* | `#5E4303` | 7.74:1 *(was 4.99:1)* |
| `negative` | `#FF6B8A` | 7.72:1 *(was 5.09:1)* | `#99181C` | 7.05:1 *(was 5.50:1)* |

The status trio is where the light ground stopped being able to keep up with the
dark one, and this is where it catches up: all three clear 7:1 rather than
hovering a hundredth either side of 5:1. A "SYNCING" label is a word somebody is
trying to read.

**The accent moves with it.** `AccentPalette` raises its floor from 4.6:1 to 7:1
on a reinforced ground, because the accent is the current row's title and the
progress line and the equaliser glyph — it is type as often as it is a mark, and
leaving it at the old floor while `textSecondary` climbed to 14:1 around it would
make the one colour meaning *this is the live thing* the hardest thing on the
page to see. It costs vividness on both grounds and the hue still survives; the
walk's limits widen to 0.92 and 0.14 to give it room.

Two things are given up knowingly, and both are decisions this document argues
for elsewhere:

* **The dark canvas is a true `#000000`.** `#090909` exists so artwork tiles do
  not disappear into the panel on OLED. That is still true and is outranked —
  true black is worth about 4% of every contrast ratio on the page, and the tile
  edges are now carried by a divider that can be seen.
* **`textPrimary` is pure `#FFFFFF`.** The palette avoids it because pure white
  on near-black has a hard blue-ish glare at the sizes this design sets. Somebody
  who asked their operating system for high contrast has asked for that glare.

`lib/app/app.dart` throws the switch in `ReinforcedGround`, inside
`MaterialApp.builder` — there is no `MediaQuery` above `MaterialApp`, so this
cannot be decided where `theme:` and `darkTheme:` are handed over. It rebuilds
the whole `ThemeData` from the reinforced ground rather than patching slots on
the one above it, and it uses `AnimatedTheme`, so the one theme change somebody
is actually watching happen is not the only one in the product that cuts.

---

## The accent is the record's colour

The product has one accent and spends it on one idea — *this is the live thing*.
What changed is where the colour comes from. It is taken from the sleeve of
whatever is playing, so a red record makes the play button red, the progress
line red, the current row red and the selected destination red, and the next
record takes all four somewhere else.

Signal Blue did not stop being the brand. `AccentPalette.signal` is what the
interface wears with nothing playing, what a genuinely black-and-white sleeve
falls back to, and what somebody gets who would rather the colour held still.
The dynamic accent borrows the slot; it does not replace the identity.

The rule that the accent means exactly one thing therefore matters **more** than
it did, not less. A fixed blue spent on a second idea is a small mistake — a
reader eventually learns both meanings. A colour that moves every three minutes
*and* is spent on two ideas is noise, because there is nothing stable left for a
meaning to attach itself to.

### The accent is two colours: a mark and a field

One of them is drawn **on** the page and one of them **is** a patch of page, and
on a white ground those want opposite things.

* **`accent` is a mark.** 11px type on the current row, a two-pixel progress
  line, a glyph, a hairline. It sits on the canvas, so it has to clear contrast
  *against the canvas* — which on a white page forces it dark. A teal record's
  mark lands around 26% lightness.
* **`accentField` is a field.** The phone's mini player, the selected block in
  the desktop sidebar, the one filled play button, a filled button, a badge with
  a number in it. Its contrast requirement is against its **own** ink, not
  against the page — which is exactly the requirement a poster field already
  satisfies. So it sits around 55% lightness and stays the colour the sleeve
  actually is.

`accentField` **is** `PosterPalette`'s field for the same tint. Not a similar
colour computed a similar way — the same call, asserted by a test that sweeps
the wheel on both grounds. That identity is the point: the phone's mini player
sits directly beneath a shelf of cards painted from the same artwork, and two
colours that are merely close read as a mistake where two that are equal read as
one object.

The split did not exist for most of the product's life and did not need to. On
the dark ground the two land within about one percent of each other — the mini
player measured `#3EE0BF` against a card of `#32E5C1`, which nobody was ever
going to see. It stopped being invisible the moment there was a white page: the
bar became a deep pine under a shelf of mint, a third of the lightness scale
apart.

Two consequences worth stating, because both look like inconsistencies until you
know the rule:

* **`hover` and `pressed` step from the field, not from the mark.** Every control
  that reads them is a filled one, so stepping from the mark would have a hovered
  play button jump to a colour a third of the page away from its own resting
  fill.
* **The field does not change with the ground.** A filled block is not a
  different colour because the lights came on; only the mark drawn on the page
  has to move. This is the same reasoning that keeps a poster field the record's
  colour rather than a tint of the page.

The brand is the one accent whose field *is* its base. Signal Blue was authored
as a fill — it is what the play button has been filled with for the product's
whole life — so there is nothing to adapt, and nothing waiting to match it: the
brand stands in when a sleeve is monochrome, and a monochrome sleeve's poster is
graphite rather than blue.

### What `AccentPalette` guarantees

`AccentPalette.from(seed, ground:)` takes any colour — a tint pulled off a cover,
or one picked out of Settings — and hands back five that are safe to use. Three
things hold whatever goes in:

* **`base` clears 4.6:1 on `ground.canvas`.** Not the 3:1 that non-text UI
  would allow: the accent is set as 11px type in places — a utility label, a
  duration on the current row — so it has to survive small text, or a record
  with a deep blue sleeve produces an interface whose live parts cannot be read.
  4.6 rather than 4.5 so rounding never lands a shipped colour a hundredth under
  the line. Lightness is *walked* until it clears rather than computed from a
  curve, for the same reason `PosterPalette` walks its field: a curve tuned
  until every hue happens to pass stops being true the first time the maths
  changes.

  **The direction comes from the ground.** The walk used to lift lightness
  unconditionally, which is correct against near-black and exactly backwards
  against white — a yellow record "normalised" upward on a light page has been
  made progressively harder to see. The rule was never about lightness; it is
  about moving *away from the ground*, and the ground is now something the
  product can change. Decided once per call, so each step strictly improves and
  the loop cannot oscillate on either.

  The two limits are not symmetrical, because the failures they prevent are not
  the same failure. Dark stops at 0.86 lightness: past that a deep blue has
  become a pastel, and a pastel accent on black reads as a disabled control.
  Light stops at 0.20: past that a record's colour has become indistinguishable
  from the type around it. Neither is reached in practice — the worst hue on the
  light ground is yellow at 55°, which needs 0.23.

  Signal Blue itself does not survive the change of ground: `#4D6BFF` measures
  4.61:1 on the dark canvas and 3.96:1 on the light one, so the brand colour
  fails its own rule the moment the lights come on. `AccentPalette.signalFor`
  puts the *same hue at the same saturation* through the same walk and lands on
  `#2E52FF` at 5.07:1. What is preserved is the hue, which is the part anybody
  recognises; what gives way is the lightness, which is the part the ground gets
  a vote on.
* **The hue survives the trip.** Saturation is pushed up and floored, because a
  tint clamped for use as a wash behind white text is far too quiet for a mark
  this small; and the walk stops at 0.86 lightness rather than 1.0. Better to
  come in slightly under the target and still be recognisably the record's
  colour than to clear it as lilac — a pastel accent on a black canvas reads as
  a disabled control rather than a live one.
* **`onAccent` is computed, not assumed.** Black or white, whichever measures
  better on `base`. This is the one thing the old fixed `AppColors.textOnAccent`
  could not survive: white on a yellow record is invisible, and half a library
  produces a block that black type belongs on.

A seed under 0.12 saturation is a monochrome sleeve, and there is nothing there
worth enlarging — a grey play button signals nothing at all — so it returns
`AccentPalette.signal` whole rather than inventing a hue the record does not
have. `test/accent_palette_test.dart` sweeps the hue circle at four saturations
and five lightnesses **on both grounds** and asserts every one of those
properties, because "which colours does this have to survive" has no shorter
honest answer than *all of them*, and "on which page" now has two. `test/accent_theme_test.dart` guards the other half — a palette that is
provably legible is worth nothing if it never leaves the object, so the accent
is followed from a seed through `AppTheme.dark` and `MusicTheme` to the widget
that paints the circle. The failure mode there is not an exception; it is an
interface that has quietly stopped following the music.

`relativeLuminance` and `contrastRatio` live in `theme/contrast.dart` and are
shared with `PosterPalette`. Straight WCAG luminance rather than an HSL
lightness threshold, and the difference is not academic: a saturated yellow sits
at moderate lightness while being one of the brightest colours on a screen, and
a lightness test happily puts white on it.

### Reading it

```dart
context.music.accent   // the live value — this is what a widget should read
context.accent         // the same thing, when that is all you want
AppColors.accent       // the DEFAULT accent. Signal Blue, always.
```

**A widget that reads `AppColors.accent` directly is a widget frozen on Signal
Blue while the rest of the window has turned red.** The same goes for
`accentHover`, `accentPressed`, `accentWash` and `textOnAccent` — they are the
values the product ships with, and the live ones are the matching fields on
`MusicTheme`.

`AccentController` (in `core/services/`) decides which colour is in force. It
follows `PlayerController`, resolves the tint through `ArtworkPalette`, and
publishes a *seed* rather than a finished palette: normalising a colour into
something legible on the canvas is the design system's job, and `core` is the
layer `design` is allowed to depend on rather than the other way round. It has
two modes, `AccentSource.artwork` and `AccentSource.fixed`, persisted in the
settings table under `accent_source` and `accent_color` — and it never drops the
colour. Pausing, reaching the end of a queue or clearing the player leaves the
last record's accent standing, because a queue change momentarily has no current
track and an interface that snapped back to blue would flash on every song.

`MusicTheme.of(accent, ground:)` builds the extension and `AppTheme.dark(accent:)`
/ `AppTheme.light(accent:)` build the whole `ThemeData` from it, so every
accent-bearing Material component theme
— the slider, the progress indicator, the filled button, the switch, the focused
input border, the snackbar action — reads from the argument. A component theme
still pointing at `AppColors` is a control that stays blue while the window
turns. `lib/app/app.dart` wraps `MaterialApp` in a `Selector` on that one
colour, and `MusicTheme.lerp` carries the accent *across* instead of cutting:
`MaterialApp` animates a theme change, so changing record travels from one
colour to the next. That cross-fade is the entire reason the accent lives in a
theme extension rather than in an inherited widget of its own.

Settings offers "Follow the music" or "Hold one colour", with eight swatches
under it. The swatches are drawn **after** normalisation rather than as the raw
seeds: picking a deep maroon and getting something visibly different back would
read as the control being broken.

---

## The desktop frame

The window is a page with a panel on it. The sidebar and the top bar sit
directly on the canvas with no surface behind them and no rule beside them; what
is raised is the region you are actually reading. That is what makes a window
full of dark greys resolve into a foreground and a margin. The rounding on the
panel is `AppRadii.large` and no more — a 24pt radius on a full-height column is
the single most reliable way to make an application look like a template.

* **Selection in the sidebar is a filled block in the accent**, with the glyph
  and the label in `MusicTheme.onAccent`. It used to be an accent bar against
  the leading edge, on the argument that a filled rounded rectangle is how
  dashboards mark a selection. That argument loses to the plain fact that every
  music application marks it this way, and somebody arriving from one of them
  should not have to work out where they are. Because the block *is* the accent,
  the selected destination is tinted by whatever is playing — which is also why
  `onAccent` has to be computed rather than assumed white.
* **The wordmark is typographic.** `M/S` set in the product's own face, with no
  box around it. A coloured tile with a glyph in it is what every dashboard
  template puts in that corner.
* **Half the sidebar is content.** Under the destinations runs a rail of real
  album covers with a Show more fold, which is what stops a navigation column
  reading as a settings menu. The "this computer" chip left the foot of the
  sidebar for the top bar when the rail arrived: status is chrome, the rail is
  content, and the two were competing for the bottom of one column.
* **The search control in the top bar is a button, not a field.** There is
  already a search screen with a real field on it, and a second live field in
  the chrome would mean two controls with two ideas of the current query.
  Pressing it goes to that screen and puts the caret in the real one, which is
  what the `Ctrl K` printed on it has always promised. Every destination has a
  chord of its own, Ctrl+1 … Ctrl+8, and each one carries a modifier
  deliberately: a bare key would be swallowed before the search field ever saw
  it, and Space would stop typing a space and start pausing the music.
* **The transport strip is 96pt** (`AppSizes.playerBarHeight`), up from 80. At
  80 the play button had to come down to 32 to fit beside the scrubber, which
  left the one control everything else is arranged around smaller than the skip
  buttons either side of it; it is `PlayButton.medium` now, over a 56pt cover.
  Its scrubber prints elapsed and total — `1:24 / 2:50` — where the full-screen
  player prints elapsed and remaining, because that screen is about the record
  and this bar is about a position in a track.
* **The now playing panel is closed by default and dropped, not squeezed,**
  below the `expanded` breakpoint: a 320pt panel beside a 400pt content region
  is two cramped columns rather than one good one. Its middle card is called
  **Details** rather than Credits, and that is honest rather than coy — this
  library holds tags, and there is no personnel data behind that word.

---

## The iOS shell

On iOS 26 the bottom of the screen is not ours. The tab bar is a real
`UITabBarController` and the mini player is its `UITabAccessory`, both drawn by
UIKit in a material Flutter cannot reproduce, sitting above everything this app
renders. Flutter is the window's root; the tab bar controller is embedded as
its child and overlaid, and all four of its tabs are blank — the one real
Flutter surface never sits inside the tab bar controller's content area at all.
`ios/Runner/SceneDelegate.swift` explains why in detail, including the device
crash that ruled out the obvious arrangement.

Three consequences shape how a screen is written.

* **Nothing positions the chrome, and no screen may try.** It is anchored by
  the system, it does not scroll, and it is not part of any page's layout.
  `MobileShell` has no `bottomNavigationBar` at all on iOS 26; the Dart tab bar
  and mini player are still there for Android and for iOS below 26, behind a
  runtime flag.
* **The bottom inset arrives through `MediaQuery`, as it always did.** Native
  publishes the chrome's *measured* height through `additionalSafeAreaInsets`,
  so `listBottomPadding(context)` and `SafeArea(bottom: true)` keep working
  unchanged and no screen has to know which platform it is on. A screen that
  hard-codes a tab bar height is wrong on every platform, and now wrong twice.
* **Content scrolls under the chrome.** That is what the material is for.
  A list that stops short of the bar is a list that has given away the bottom
  fifth of the screen.

### Where the tab bar goes, and who decides

Not the screens. `app/shell/chrome_policy.dart` classifies every route the app
pushes, on both the root navigator and each tab's, and tells native. A screen
opting in by hand is how alerts and prompts went uncovered for as long as they
did — nothing throws when you forget, the bar is just *there*, on top of the
sheet.

| State | Where |
|---|---|
| **normal** | The four roots, and every ordinary push: Albums, Artists, Genre, Libraries, every Settings leaf, the editors, Sync, Diagnostics. A list you tapped into is not a modal, and Apple's own apps do not take the bar away for one |
| **focused** | Album and Artist. The bar goes; **the mini player stays** |
| **recede** | Action sheets, alerts, prompts, menus. Dimmed *and* non-interactive — a bar that still switches tabs out from under an open action sheet is worse than one that never dimmed |
| **hidden** | Now Playing, pairing, the sound tuner, onboarding, plugin auth, and every sheet |

`focused` is a separate axis rather than a fourth rung, and the case that forces
it is an action sheet opened *on* an album page: that has to dim the chrome and
leave the bar hidden, which no single ordering of four states can express.

### The frame above

`AppPage` is a `CupertinoSliverNavigationBar` on the phone, so the large title
genuinely collapses, stretches and interpolates rather than being faked with a
scroll listener. Its body is slivers. The title is still set in Geist at the
display ramp — **the behaviour is Apple's and the voice is the product's**, and
that division is the whole of what "native" means here. A page that opened with
San Francisco Bold would be a different product wearing this one's colours.

## Poster mode — the editorial register

Content pages are **art-directed by the record**, not decorated by it. A yellow
sleeve makes a yellow screen with black type on it. The ordinary ground — either
of them — remains neutral for utility surfaces (settings, sync, search results);
posters are for Now Playing, album, artist and the library mastheads.

`PosterPalette` is deliberately **ground-independent**. A poster field is the
record's colour taking over the page, not a tint of the page, so a yellow sleeve
makes a yellow field on either ground and the ink on it is still computed black
or white by contrast. `PosterPalette.neutral` stays graphite on both, for the
same reason: a monochrome sleeve has no colour to give, and a pale grey block on
a white page would vanish into the page it is supposed to be taking over.

What *is* ground-dependent is `PosterSurface.inkOf` / `inkSoftOf` when there is
no poster above them — that fallback is an ordinary page, and an ordinary page is
now either black or white.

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

1. **Play is always a filled accent circle** — on an ordinary page, whichever of
   the two grounds it is. Nothing else in the product is one.
   **Poster-mode exception:** an accent dropped on a field taken from a record
   is either invisible or a second hue arguing with the first, and it
   re-introduces the "control floating on its own little surface" this register
   forbids. Now that the accent is itself a record's colour the argument is
   worse rather than better — on Home's feature card it would be *this* record's
   colour laid on *that* record's field, two hues drawn from the same well. On a
   poster, play is either the ink-filled
   disc with the glyph knocked out in the field colour, or a flat ink glyph where
   **scale** carries it — 76pt against 44pt for prev/next. Do not re-litigate
   this per screen.
2. **Shuffle / repeat / prev / next are never filled.** Icon only; accent + dot when on.
3. **The current track is marked twice** — accent type *and* `EqualizerGlyph`.
4. **Album track lists pass `showArtwork: false`.** Mixed-source lists keep it.
5. **Artist art is circular, album art square.** Always, at every size.
6. **Content is flat. No `BackdropFilter`, no glass, no gradient backgrounds,
   no big shadows — in anything this app *draws*.** Separate with surface
   value, space and type. This is why the surface ramp matters more than it
   looks: it is the only thing distinguishing a panel from the page, and on
   the light ground it has less room to work in.

   The three words at the end are new, and they are the whole of the
   amendment. The rule used to end at "big shadows", full stop, and was
   written when everything on screen was drawn by Flutter — so "no glass"
   and "no glass *in content*" described the same set of pixels and there was
   no reason to tell them apart. iOS 26 gave a reason: the tab bar is now a
   real `UITabBarController` that UIKit draws, in a material this app could
   not reproduce and should not try to.

   What settles it is that Apple's own rule for that material is the same
   sentence this one already was, arrived at from the other side: *Liquid
   Glass belongs to the navigation layer that floats above app content, and
   is never applied to the content itself — lists, tables, media.* So the
   layer model is:

   ```text
   artwork / content  →  typography  →  controls  →  system chrome
   ```

   and it is enforced by construction rather than by taste: nothing Flutter
   draws is allowed to be glass, so glass can only ever be the outermost
   layer. A screen made of frosted cards stacked on frosted cards is not a
   stricter reading of Apple's design language, it is the opposite of it.

   `GlassSurface` survives and is not deprecated. It has two jobs left — the
   pre-26 frosted fallback, and Android's opaque branch — and one thing it is
   not, which is a material for a card, a row, a sheet body or a panel.
7. **No nested cards.** A section is a header and some content on the canvas.
8. **The accent is rationed.** Play, progress, the current row, the selected
   destination, live sync. If a screen has more than about three accented things,
   one of them is wrong — and it is read from `context.music`, never from
   `AppColors`.
   The same sentence now applies to every *ground* colour. A widget holding
   `AppColors.canvas` is a widget that paints a near-black rectangle on a white
   page, and it will not throw, will not fail a dark-mode test, and will not be
   noticed until somebody opens Settings.
9. **Never state anything with colour alone.** Every status carries a word.
10. **Technical detail is opt-in.** Track rows show song / artist / album. Codecs,
    bitrates, IPs and ports live behind an overflow menu or an Advanced section.
11. **Lists are lazy.** `ListView.builder`, `GridView.builder` or slivers — never a
    `Column` inside a `ListView` with a `for` loop over the library.
12. **Motion goes through `AppMotion.of(context, …)`** so reduce-motion works.
13. **The heart is on everything you can like, and always drawn.** Every track
    row, album tile, album header and album result carries one; it is filled,
    half-filled or outlined, in ink and never in the accent or in red, and the
    state is spoken as well as drawn. Half-filled means part of a record is
    liked, and pressing it fills in the rest rather than clearing it. A control
    revealed only on hover does not exist on a phone.
14. **Everything pressable answers the press.** A hover state is not feedback
    on a phone — `_hovered` can never become true there — so every row, tile,
    chip, card and tappable heading goes through `Pressable`, which draws
    `hoverOverlay` under a pointer, `pressOverlay` under a finger, and fires a
    haptic on the tap. Anything drawn on opaque artwork takes
    `pressedScale: Pressable.cardScale` instead, because a wash behind a cover
    is a wash nobody sees. A `GestureDetector` inside a `MouseRegion` with an
    `AnimatedContainer` driven only by `_hovered` is the shape this replaced;
    do not write another one.
15. **The phone lists what the phone can play.** Music on this device and music
    on a connected device are both listed; music on a device that is not
    connected is not, unless "Show hidden tracks" is on. When it is on, those
    rows are `dimmed` — one step quieter in the same ink, never a caution
    colour, because nothing has failed — and they name the machine to reconnect
    to. Whatever a filter removes, the screen says so and offers the way back; a
    list silently missing four songs in five reads as a bug.

## Consumer vocabulary

The words are held in code, not agreed by convention: `Availability` in
`design/components/status_label.dart` for where a track lives, and
`LibraryWords` in `core/models/music_library.dart` for a library and for the
one flow that connects one. A screen that writes the string itself is a screen
that will drift — *Connect a computer*, *Connect Library*, *Scan QR code* and
*Connect* were four names for one destination before that class existed.

| Say | Never say |
|---|---|
| On device / On PC / Syncing / Available / Offline | cached, remote, LAN, node, HTTP |
| Streaming / Not available | proxied, 404, stream unavailable |
| Like / Liked / Some songs liked | favourite, save, add to collection |
| Connect a library / Libraries / Not connected | connect a computer, connect to your PC, pair, not paired, source |
| Reconnect to Studio PC | host unreachable, ECONNREFUSED |
| Your PC · Connected · Library up to date | server running on 192.168.1.20:45777 |
| Syncing / 12 new · 8 of 12 | GET /tracks 206 Partial Content |

Raw addresses, ports and protocol numbers are allowed **only** under an explicitly
labelled Advanced disclosure.

---

## Migration note

`lib/app/theme/tokens.dart` (old `AppColors`, `AppText`, `AppSpacing`, `AppRadius`,
`AppSizes`, `AppMotion`) still exists, and its only remaining readers are the five
shared widgets in `core/widgets/` — which now take their *colour* from
`context.music` and keep only the legacy type, spacing and radius names. Its
palette has already been repointed at Signal Blue, so the two systems agree on
colour — and they agree on being *dark defaults*. Its `AppText` styles still bake
in the dark ground's text colours, which is why those five widgets state a colour
explicitly at every site; that is the one piece of this migration still owed. Its accent is still held as a static rather than
a `const`, but nothing rewrites it any more: the `adoptSystemPalette` that took
Android's wallpaper accent has gone, along with `dynamic_color`. Neither file's
`accent` is the live one; that is `context.music.accent`, and an unmigrated
screen is a screen still wearing the brand colour.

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
