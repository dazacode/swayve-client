import 'package:material_ui/material_ui.dart' show Scaffold, Theme;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';

import '../theme/poster_palette.dart';
import '../theme/music_theme.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'poster_environment.dart' show PosterEnvironment;
import 'pressable.dart';

/// A region that takes its entire colour from the record it is showing.
///
/// Not a tint, a wash or a gradient — one flat field edge to edge, with the ink
/// on it chosen by contrast. This is the difference between a page decorated by
/// the artwork and a page that *is* the artwork's colour.
///
/// The palette is seeded synchronously from the cache so returning to a screen
/// paints the right field on the first frame, then resolves and cross-fades if
/// this cover has never been read. The fade is the only animation: the field
/// itself never moves, because a background that slides is a background you
/// look at instead of through.
class PosterField extends StatefulWidget {
  const PosterField({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
    this.bounded = false,
    this.borderRadius = BorderRadius.zero,
    super.key,
  });

  final Widget child;

  /// The cover this region takes its colour from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Used until the cover has been read, and when there is none.
  ///
  /// Left unset, "when there is none" resolves to [PosterPalette.seeded]
  /// instead of graphite — a release with no artwork still gets its own
  /// colour, deterministically, rather than falling out of the poster
  /// language entirely. Pass this only to pin a specific palette regardless
  /// of artwork (see the component gallery's hue swatches).
  final PosterPalette? fallback;

  /// True when this field has a page around it instead of *being* the page.
  ///
  /// It buys one thing: a hairline round the field. That is a deliberate bend
  /// of the design system's sixth rule — separate with surface value, space and
  /// type, never with borders — and the reason it bends is that on the light
  /// ground there is no surface value left to spend.
  ///
  /// The arithmetic is the whole argument. A poster field is the record's
  /// colour at full saturation, walked until *its own ink* clears 4.6:1; what
  /// it measures against the page is not something [PosterPalette] has ever had
  /// an opinion about. Against `#090909` that never mattered, because a field
  /// bright enough to take black type is at least 3.1:1 on near-black. Against
  /// `#F4F4F5` it matters a great deal: a yellow, green or cyan record's field
  /// lands at roughly **1.3:1** on the light canvas, and the boundary between
  /// the card and the page it is sitting on simply is not there. The card stops
  /// reading as an object and starts reading as a stain.
  ///
  /// Full-bleed posters — Now Playing, an album, an artist, everything through
  /// [PosterScaffold] — are untouched by this, because the field covers the
  /// page and there is no boundary to lose. So the hairline is opt-in on the
  /// bounded case rather than a property of the palette.
  ///
  /// Two alternatives were rejected before this one:
  ///
  /// * **Make [PosterPalette] ground-dependent** — push a light-ground field
  ///   darker until it clears the canvas. That would make a yellow record two
  ///   different yellows depending on a setting that has nothing to do with the
  ///   record, and the palette's own documentation already refuses it in as
  ///   many words: a poster field is the record's colour taking over the page,
  ///   not a tint of the page.
  /// * **Draw the hairline in `context.music.divider`** — the ground's own
  ///   rule. It is invisible from the field's side of the line (a pale grey on
  ///   a saturated yellow) and nearly invisible from the page's (1.09:1 on the
  ///   light canvas). A rule that neither surface can see is not a rule.
  ///
  /// What is drawn instead is the field's *own ink*, stepped a long way back —
  /// and that choice self-corrects on both grounds, which is why it is the one
  /// worth keeping. The ink is by construction on the far side of the field
  /// from wherever the field is bright, so: a pale field close in value to the
  /// light page has dark ink, and the line moves away from the page; a dark
  /// field close in value to the dark page has white ink, and the line moves
  /// away from that page instead. The failing case always gets the line that
  /// separates it, and the case that never needed one gets a line that is
  /// invisible anyway because the field is already streets away from the page.
  /// Measured on the worst case — a yellow field on `#F4F4F5` — the edge goes
  /// from about 1.3:1 to about 2.5:1, which is a boundary rather than a border.
  final bool bounded;

  /// The corner this field is cut to when [bounded].
  ///
  /// Owned here rather than left to a `ClipRRect` outside, because the two have
  /// to agree: a border painted inside a square box and then clipped to a
  /// rounded one loses exactly the corners it was drawn for, which is the one
  /// part of a card edge the eye actually checks. Ignored when the field runs
  /// full-bleed, where there is no corner and no clip.
  final BorderRadius borderRadius;

  @override
  State<PosterField> createState() => _PosterFieldState();
}

/// The palette state machine shared by every surface that paints artwork
/// colour: seed synchronously from cache, resolve async, cross-fade, and
/// react to reduce-motion/contrast/brightness changes.
///
/// [PosterField] and [PosterEnvironment] (see `poster_environment.dart`) are
/// two different *paint* strategies — one flat field, one a blurred-artwork
/// environment with a scrim — but they read the same [PosterPalette] the
/// same way, and that bookkeeping used to live only in [PosterField]'s own
/// state. Pulled out here so a second renderer does not have to copy it.
///
/// A mixing class supplies [artworkPath], [paletteSeed] and
/// [paletteFallback] by delegating to its own widget, and calls
/// [handleArtworkPathChanged] from `didUpdateWidget` when [artworkPath]
/// moves.
mixin PosterPaletteResolution<T extends StatefulWidget> on State<T> {
  /// The cover this surface takes its colour from.
  String? get artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  String get paletteSeed;

  /// Pins a specific palette regardless of artwork, e.g. for an empty state.
  PosterPalette? get paletteFallback;

  /// The palette currently on screen (the fade's destination).
  late PosterPalette palette = seedPalette();

  /// Where the current fade started.
  ///
  /// Held because the fade interpolates whole palettes rather than one
  /// colour, and an interpolation needs both ends. Seeded to the first
  /// palette so the opening frame is a fade from itself — no fade at all.
  late PosterPalette paletteFrom = palette;

  bool highContrast = false;
  Brightness paletteBrightness = Brightness.dark;

  /// Begins a fade towards [next], from whatever is on screen right now.
  void fadePaletteTo(PosterPalette next) {
    if (next == palette) return;
    setState(() {
      paletteFrom = palette;
      palette = next;
    });
  }

  PosterPalette seedPalette() {
    final cached = PosterPalette.cached(
      artworkPath,
      highContrast: highContrast,
      brightness: paletteBrightness,
    );
    if (cached != null) return cached;
    if (paletteFallback != null) return paletteFallback!;

    final path = artworkPath;
    return (path == null || path.isEmpty)
        ? PosterPalette.seeded(
            paletteSeed,
            highContrast: highContrast,
            brightness: paletteBrightness,
          )
        : PosterPalette.neutral;
  }

  @override
  void initState() {
    super.initState();
    resolvePalette();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Runs before the first build, so the opening frame is already at the
    // right floor rather than being corrected a frame later.
    final wantedContrast = MediaQuery.highContrastOf(context);
    final wantedBrightness = Theme.of(context).brightness;
    final contrastChanged = wantedContrast != highContrast;
    final brightnessChanged = wantedBrightness != paletteBrightness;
    if (!contrastChanged && !brightnessChanged) return;

    highContrast = wantedContrast;
    paletteBrightness = wantedBrightness;

    if (contrastChanged) {
      // Deliberately a cut rather than a fade. Somebody toggling the system
      // setting is asking to see the difference, and cross-fading between two
      // legibility floors would show them a third of a second of neither.
      setState(() {
        palette = seedPalette();
        paletteFrom = palette;
      });
    } else {
      // A brightness change alone follows the fade every other slot in
      // `MusicTheme` already takes when `ThemeMode` switches, rather than
      // cutting like the contrast toggle above.
      fadePaletteTo(seedPalette());
    }
    resolvePalette();
  }

  /// Call from `didUpdateWidget` when [artworkPath] has moved.
  void handleArtworkPathChanged() {
    fadePaletteTo(seedPalette());
    resolvePalette();
  }

  Future<void> resolvePalette() async {
    final path = artworkPath;

    // An explicit fallback pins the palette regardless of artwork — resolving
    // anyway would overwrite it the moment this future completes, which is
    // precisely what that parameter exists to prevent.
    if ((path == null || path.isEmpty) && paletteFallback != null) return;

    final wantedContrast = highContrast;
    final wantedBrightness = paletteBrightness;
    final resolved = await PosterPalette.resolve(
      path,
      seed: paletteSeed,
      highContrast: wantedContrast,
      brightness: wantedBrightness,
    );
    // The track can change while a cover is being decoded, and landing a
    // stale colour on the new record is worse than never having resolved at
    // all. The same goes for either setting moving mid-decode.
    if (!mounted ||
        path != artworkPath ||
        wantedContrast != highContrast ||
        wantedBrightness != paletteBrightness) {
      return;
    }
    fadePaletteTo(resolved);
  }
}

class _PosterFieldState extends State<PosterField>
    with PosterPaletteResolution<PosterField> {
  @override
  String? get artworkPath => widget.artworkPath;
  @override
  String get paletteSeed => widget.seed;
  @override
  PosterPalette? get paletteFallback => widget.fallback;

  @override
  void didUpdateWidget(PosterField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkPath == widget.artworkPath) return;
    handleArtworkPathChanged();
  }

  /// How far the hairline is stepped back from the ink it is made of.
  ///
  /// Low enough that nobody reads it as a drawn border — the poster register
  /// forbids controls and blocks that float on their own little outlined
  /// surface — and high enough that the worst case measures. At 0.16 a yellow
  /// field's edge lands near 2.5:1 against the light canvas; at the 0.08 this
  /// started on it was 1.8:1, which is a boundary you can only find once
  /// somebody has told you it is there.
  static const _edgeAlpha = 0.16;

  /// Paints the field, and — when it is [PosterField.bounded] — the one
  /// hairline that keeps it from dissolving into the page.
  ///
  /// The border goes on as a *foreground* decoration rather than as part of the
  /// fill. A `BoxDecoration` border is painted under the child, so a cover, a
  /// disc or a caption laid over the field's edge would erase the line in
  /// exactly the places a composition puts something interesting.
  ///
  /// The full-bleed path is left as the bare [ColoredBox] it has always been.
  /// It is the path Now Playing repaints on every accent change, and giving it
  /// a clip and a decoration it cannot use would be a cost paid by the screen
  /// that needs this least.
  Widget _paint(PosterPalette palette, Widget child) {
    if (!widget.bounded) {
      return ColoredBox(color: palette.field, child: child);
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.field,
        borderRadius: widget.borderRadius,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        border: Border.all(color: palette.ink.withValues(alpha: _edgeAlpha)),
      ),
      child: child,
    );
  }

  /// The whole palette travels with the fade, not just the field.
  ///
  /// This used to tween a `Color` and hand the *new* palette straight to
  /// [PosterSurface] and the `DefaultTextStyle` below — which are built once,
  /// outside the builder, and therefore land on the first frame. So on any
  /// change where the better ink flips black to white, the type was the wrong
  /// colour for the field underneath it for the whole 320ms of the cross-fade.
  /// Going from a pale sleeve to a dark one meant a third of a second of near
  /// white type on a near white field.
  ///
  /// Driving a `double` and rebuilding the palette per frame through
  /// [PosterPalette.lerp] fixes it, and costs one interpolation and one
  /// contrast comparison a frame on a widget that is already repainting its
  /// whole background. The children are still passed through `child:` so they
  /// are not rebuilt — only the surface around them is.
  ///
  /// Under reduce-motion `AppMotion.of` collapses the duration to zero, the
  /// builder runs once at `t = 1`, and the ink resolves against the final field
  /// immediately. That is the correct behaviour rather than a special case.
  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      // Keyed on the destination so a new record restarts the fade rather than
      // continuing the previous one from wherever it had got to.
      key: ValueKey(palette.field.toARGB32()),
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.of(context, AppMotion.expressive),
      curve: AppMotion.curve,
      builder: (context, t, child) {
        final resolved = PosterPalette.lerp(paletteFrom, palette, t);
        return _paint(
          resolved,
          PosterSurface(
            palette: resolved,
            // The ink is pushed into the default text style as well as the
            // inherited surface, so a plain `Text` inside a poster is legible
            // without every caller remembering to colour it.
            child: DefaultTextStyle.merge(
              style: TextStyle(color: resolved.ink),
              child: child!,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// The shape a poster field takes when it stops being the page.
///
/// Two surfaces in this register hand the page over — `PosterHeader` at the
/// foot of an album's or an artist's header, [PosterEnvironment] where its
/// scrim settles onto flat field — and both used to do it with a two-stop
/// `LinearGradient`. Two stops is a straight line between two colours, and a
/// straight line is the wrong shape for this. It is continuous in *value* and
/// discontinuous in *slope* at both ends, and the visual system responds to
/// the slope: lateral inhibition in the retina turns each slope change into a
/// faint edge — Mach bands — so a ramp that is arithmetically perfect reads on
/// a real screen as a band with a visible top and a visible bottom. That is
/// the report this exists to answer, in the words it arrived in: *you can see
/// where it starts and where it stops*.
///
/// What is drawn instead is a smoothstep, `t²(3−2t)`, whose slope is zero at
/// both ends. Being tangent to the flat region it leaves and to the flat page
/// it arrives on is the whole trick — there is no slope change anywhere for
/// the eye to find, so the ramp has no edges and the field simply falls away.
///
/// **This is not the gradient rule 6 forbids.** That rule is about decoration:
/// a wash laid over a page to make it look richer than it is. The test is
/// whether removing it removes information. Remove this and two surfaces meet
/// at a hard line — the page states a boundary the composition never intended,
/// and an album reads as two stacked rectangles rather than as one field
/// letting go. The colours are still exactly the two the page already had:
/// [PosterPalette.field] at one end and `context.music.canvas` at the other,
/// neither of them invented here.
///
/// ### Why there is no dither
///
/// Eight bits a channel over a long, low-contrast ramp genuinely does produce
/// contour lines, and it is the first thing to suspect when somebody says a
/// gradient looks stepped. It is not what was happening here, and the
/// arithmetic says so in both directions.
///
/// At the old forty points the dominant channel of a saturated field moved
/// roughly four code values per *logical* pixel — more than one per device
/// pixel on a 3x phone, and there is no such thing as a contour line a third
/// of a pixel wide. Whatever was being seen, quantisation could not have drawn
/// it; the slope discontinuity above could and did.
///
/// At the length the fall-off now runs, a hue sweep on both grounds puts the
/// worst *coloured* case at about **1.9 device pixels per code step** on the
/// dark ground (yellow, 138 codes of travel) and **2.1** on the light one
/// (blue, 121 codes). Visible contouring wants something nearer ten, so every
/// field a record actually produces is clear of it several times over.
///
/// One case is not: [PosterPalette.neutral] on the dark ground, where graphite
/// falls to near-black across a total of 22 code values — roughly twelve
/// device pixels a step, inside the range where a step is findable. It is left
/// alone deliberately. The whole of that ramp measures about 1.5:1, so what
/// could be seen is one twenty-second of an already near-invisible transition,
/// on the one palette that exists precisely because the record had no colour
/// to give. Set against that, every way of dithering it costs something real:
/// a tiled noise texture or a fragment shader means an asset in the manifest
/// and a permanent texture drawn over content — which is the reading of rule 6
/// this doc has just spent a paragraph arguing it is on the right side of —
/// and generating the noise at runtime means an async image, a `CustomPainter`
/// and a cache on the cheapest widget in the register. A remedy that costs
/// more than the fault is not a remedy.
///
/// If a device ever does show it, the honest fix is not noise either. It is
/// that graphite and the dark canvas are too close for a fall-off between them
/// to be worth drawing at all, and a neutral header should end on nothing
/// rather than on a ramp with nowhere to go.
abstract final class PosterFalloff {
  /// How many stops the eased curve is sampled into.
  ///
  /// A gradient joins its stops with straight lines whatever curve they were
  /// sampled from, so this decides how much of the slope discontinuity is
  /// genuinely removed rather than merely subdivided. Twelve leaves each
  /// remaining kink about a twelfth the size of the one it replaced, which is
  /// well under what the eye resolves, while keeping the stop list short
  /// enough that the renderer treats it as a gradient rather than as a lookup
  /// texture.
  static const steps = 12;

  /// Smoothstep. Zero slope at 0 and at 1; strictly increasing between.
  static double ease(double t) => t * t * (3 - 2 * t);

  /// A vertical fall-off from [from] to [to], eased at both ends.
  ///
  /// [startsAt] and [endsAt] are fractions of the box being painted, so a
  /// caller can hold the first colour flat for a while before letting go and
  /// then stay on the second one — a `LinearGradient` clamps outside its own
  /// stop range, and both of those flat regions are load-bearing. Above
  /// [startsAt] the field is untouched, which is what lets ink computed
  /// against it stay legible; below [endsAt] the page is the true canvas
  /// colour, which is what stops the hand-off leaving a seam.
  static LinearGradient vertical(
    Color from,
    Color to, {
    double startsAt = 0,
    double endsAt = 1,
  }) {
    assert(
      startsAt >= 0 && endsAt <= 1 && startsAt < endsAt,
      'A fall-off runs down a fraction of its own box: got $startsAt–$endsAt.',
    );
    final span = endsAt - startsAt;

    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        for (var i = 0; i <= steps; i++)
          Color.lerp(from, to, ease(i / steps)) ?? to,
      ],
      stops: [for (var i = 0; i <= steps; i++) startsAt + span * (i / steps)],
    );
  }

  const PosterFalloff._();
}

/// The vertical rhythm of a poster page, from the top inset to the first row
/// of the list the hero introduces.
///
/// An album and an artist are the same composition told twice — artwork,
/// identity, metadata, controls, content — and for a long time each screen
/// spelled that composition out in its own literals. They drifted, the way two
/// copies of anything do: the step from the transport row to the action under
/// it was [AppSpace.sm] on the album and [AppSpace.xs] on the artist, and on
/// the album alone it was written two different ways across the four places
/// that spend it — so which of "Download album", "On device" and "Edit
/// details" you happened to be looking at decided how far below Play it sat.
/// Naming the relationships rather than the numbers is what
/// makes that impossible: there is one place to change "how far a title sits
/// from the name under it", and both screens move together when it changes.
///
/// ## The shape of the ramp
///
/// The values are not a flat grid. Inside the identity block the gaps grow as
/// the relationship loosens — 8 between a title and its credit, 12 from the
/// credit to the figures, 16 from the figures to the controls — so the eye
/// reads the group as one object with an internal order rather than as four
/// lines parked at equal distances. Between whole runs of content the step is
/// [betweenSections], which is comfortably larger than anything inside a group
/// and therefore reads as a boundary without needing a rule drawn on it.
///
/// Every gap here communicates hierarchy. A gap that only occupies space is
/// the defect this exists to remove, and the largest one on either page was
/// exactly that: the foot of the hero used to spend its own bottom padding
/// *and* `PosterHeader`'s whole fall-off, which put a screenful of nothing
/// between the last control and the first song. [heroToList] is now the only
/// gap either page spends there, and the fall-off it sits above is a colour
/// letting go rather than a margin.
abstract final class PosterRhythm {
  /// The top inset to the artwork — measured from the back arrow, which is
  /// the first thing under the status bar on both pages.
  static const aboveArtwork = AppSpace.md;

  /// Artwork to the title that names it. The first major boundary on the
  /// page, and the widest gap inside the hero.
  static const artworkToTitle = AppSpace.lg;

  /// A title to the line directly under it: an album's credit, an artist's
  /// source labels. The tightest relationship on the page, because those two
  /// lines name one thing between them.
  static const titleToSubtitle = AppSpace.xs;

  /// The identity block to the figures about it — type, tracks, duration,
  /// album and song counts.
  static const subtitleToMetadata = AppSpace.sm;

  /// The figures to the transport row. The last step of the ramp inside the
  /// hero, and still short of a section boundary: play is what the metadata
  /// above it is describing, not a new subject.
  static const metadataToControls = AppSpace.md;

  /// The transport row to the text actions under it — download, remove
  /// downloads, edit. Deliberately the same tight step as [titleToSubtitle],
  /// because `PosterTextAction` carries [AppSpace.xs] of its own padding and
  /// the two together read as the 16 the eye is looking for.
  static const controlsToActions = AppSpace.xs;

  /// The foot of the hero's content to the top of `PosterHeader`'s fall-off.
  ///
  /// The only spacing between the hero and the list, and short on purpose:
  /// what actually separates them is the fall-off underneath this, which is
  /// the record's colour letting go of the page. Stacking a section-sized
  /// margin on top of a section-sized gradient is what made both pages read
  /// as a poster floating above an unrelated list.
  static const heroToList = AppSpace.md;

  /// Between two runs of content below the hero — Albums to Songs, Songs to
  /// Dig, one activity shelf to the next — and between the hero's controls
  /// and a block of prose that is no longer about identity.
  static const betweenSections = AppSpace.xl;

  const PosterRhythm._();
}

/// The vertical rhythm of the full-screen player, from the grabber to the foot
/// of the page.
///
/// ## Why this is a sibling of [PosterRhythm] rather than the same ramp
///
/// Both are posters and both take their colour from one record, so the
/// temptation is to make the player read [PosterRhythm] directly. It does not,
/// because the two pages are not the same composition with different content
/// in it. [PosterRhythm] describes a *hero introducing a list*: artwork, the
/// name of the thing, figures about it, controls, and then the fall-off into
/// the songs — which is why its widest relationship is [PosterRhythm.heroToList]
/// and why nothing in it is called "transport to volume". The player has no
/// list at all. It is five stacked bands that each answer a different question
/// about one song — what it looks like, what it is called, how far in, how to
/// move, how loud — and the boundaries between them are what the ramp has to
/// describe. Reusing the album's names for those would mean calling a volume
/// slider a "subtitle", which is how a shared constant stops being shared and
/// starts being coincidence.
///
/// What *is* shared is the principle, and it is worth restating: a gap here
/// communicates hierarchy or it does not exist. The player earned this class by
/// failing that. It used to stack two [Flexible] spans between the artwork and
/// the seek line, so on a tall phone the distance from the title to the
/// progress bar was a hundred points of nothing — a gap that occupied space and
/// said none of the things a gap can say. The two compositions below,
/// [PosterRhythm]'s page and its landscape spread, also each spelled their own
/// stack out in local literals and had already drifted apart by a step.
///
/// ## The shape of the ramp
///
/// Between bands the step is 24, and it is 24 everywhere: five bands set at
/// five different distances read as five separate objects, which is the exact
/// complaint this pass exists to answer. The one boundary set wider is
/// [artworkToIdentity], because that is where the page stops being a picture
/// and starts being words about it. Inside a band the steps are 8 and 16 — far
/// enough below 24 that no relationship inside a group can be mistaken for a
/// boundary between two.
abstract final class PlayerRhythm {
  /// The grabber to the top edge of the artwork.
  ///
  /// Shorter than a band boundary on purpose: the grabber is not a band, it is
  /// the page's own handle, and setting it a full step away from the artwork
  /// would reintroduce the toolbar-shaped void that used to sit there.
  static const grabberToArtwork = AppSpace.md;

  /// Artwork to the title that names it. The widest gap on the page, and the
  /// only one wider than a band boundary.
  static const artworkToIdentity = AppSpace.xl;

  /// A title to the artist under it. The tightest relationship here, because
  /// those two lines name one thing between them — the same reasoning, and the
  /// same value, as [PosterRhythm.titleToSubtitle].
  static const titleToArtist = AppSpace.xs;

  /// The identity column to the two controls set beside it on the same band.
  ///
  /// Horizontal rather than vertical, and it belongs here anyway: it is the
  /// distance that stops a long title being cropped hard against a heart. Wide
  /// enough that the crop lands in white space and reads as a page edge.
  static const identityToActions = AppSpace.md;

  /// Identity to the progress line. A band boundary.
  static const identityToProgress = AppSpace.lg;

  /// The progress line to the figures under it — elapsed, what this audio is,
  /// remaining. Inside one band: those figures are about that line.
  static const lineToFigures = AppSpace.xs;

  /// Progress to the transport. A band boundary.
  static const progressToTransport = AppSpace.lg;

  /// The gap either side of the play button, between it and the two skips.
  ///
  /// The transport is centred with a stated gap rather than spread across the
  /// column, and the difference is legible. Three controls spaced evenly over a
  /// phone's full width sit a finger's width from each page edge and read as
  /// three unrelated buttons; grouped, they read as one instrument with a
  /// dominant key in the middle.
  static const withinTransport = AppSpace.xl;

  /// Transport to the system volume slider. A band boundary.
  static const transportToVolume = AppSpace.lg;

  /// Volume to the row of secondary actions. A band boundary.
  static const volumeToActions = AppSpace.lg;

  /// Under the last row on the page, before the safe area takes over.
  static const belowActions = AppSpace.md;

  const PlayerRhythm._();
}

/// Which renderer a [PosterScaffold] paints its background with.
enum PosterBackground {
  /// [PosterField]: one flat field, edge to edge. The default, and unchanged
  /// for every screen that used [PosterScaffold] before this existed.
  flat,

  /// [PosterEnvironment]: a blurred backdrop and gradient scrim deepening to
  /// the same flat field. Opt in per screen — see that class's doc for why
  /// this is a sibling renderer rather than a property of the palette.
  environment,
}

/// The shared shell for a full-screen poster: Now Playing, an album, an
/// artist.
///
/// Three screens used to hand-roll an identical
/// `Scaffold(backgroundColor: the ground's canvas, body: PosterField(child:
/// SafeArea(...)))` wrapper — and one of them dropped it in its own empty
/// state, so an artist that had been removed from the library got a plain
/// grey page instead of the poster every other state of that screen
/// promised. Routing every poster screen's shell through here, empty states
/// included, is what stops that kind of drift from being possible again.
class PosterScaffold extends StatelessWidget {
  const PosterScaffold({
    required this.artworkPath,
    required this.seed,
    required this.body,
    this.fallback,
    this.safeAreaBottom = true,
    this.background = PosterBackground.flat,
    this.backdrop,
    super.key,
  }) : // A backdrop is a layer *inside* [PosterEnvironment]'s stack — see that
       // class's own `backdrop` doc — and [PosterField] has no stack to put one
       // in: it is one flat colour edge to edge, by its own stated contract.
       // Silently dropping the widget would leave a caller who passed one on
       // the wrong background staring at a composition that looks untouched,
       // with nothing anywhere to say why.
       assert(
         backdrop == null || background == PosterBackground.environment,
         'PosterScaffold.backdrop only has somewhere to be drawn under '
         'PosterBackground.environment; PosterField is one flat field with no '
         'layer behind its content.',
       );

  /// The cover this page takes its colour from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Passed through to the field renderer to pin a specific palette
  /// regardless of artwork — an empty state has no record to read a colour
  /// from, so it pins [PosterPalette.neutral] rather than resolving one.
  final PosterPalette? fallback;

  /// What sits inside the [SafeArea].
  final Widget body;

  /// False when [body] is a sliver list that already reserves its own bottom
  /// clearance (see `listBottomPadding`) — a second inset on top of that
  /// would only add dead space above the mini player.
  final bool safeAreaBottom;

  /// Which renderer paints this scaffold's background. See
  /// [PosterBackground].
  final PosterBackground background;

  /// Something moving to stand in the blurred cover's place — the moving cover
  /// on Now Playing, and nothing else so far.
  ///
  /// Passed straight through to [PosterEnvironment.backdrop], which owns both
  /// the reasoning and the placement; only valid alongside
  /// [PosterBackground.environment], which the constructor asserts. Null on
  /// every other screen and on every frame where there is nothing to play,
  /// which is the overwhelming majority of them.
  final Widget? backdrop;

  @override
  Widget build(BuildContext context) {
    final content = SafeArea(bottom: safeAreaBottom, child: body);

    return Scaffold(
      // Never seen — the field paints over all of it — but it keeps the frame
      // on the ground's own colour for the one frame between the route opening
      // and the field resolving. It used to be stated as a constant near-black,
      // which was right when there was one ground and is now the thing that
      // would flash: a black frame for one frame on a white page is exactly the
      // flicker this line exists to prevent, with the sign reversed.
      backgroundColor: context.music.canvas,
      body: switch (background) {
        PosterBackground.flat => PosterField(
          artworkPath: artworkPath,
          seed: seed,
          fallback: fallback,
          child: content,
        ),
        PosterBackground.environment => PosterEnvironment(
          artworkPath: artworkPath,
          seed: seed,
          fallback: fallback,
          backdrop: backdrop,
          child: content,
        ),
      },
    );
  }
}

/// Oversized editorial type that is allowed to run past the edge of the screen.
///
/// A headline that always fits is a headline that has been sized to the
/// container rather than to the composition. Letting a word leave the viewport
/// is what makes a layout read as a printed page instead of a form: the eye
/// understands the word continues, and the crop becomes part of the picture.
///
/// The text stays fully available to a screen reader — only the pixels are
/// cropped, and the semantics carry the whole string.
class BleedHeadline extends StatelessWidget {
  const BleedHeadline(
    this.text, {
    this.style,
    this.alignment = Alignment.centerLeft,
    this.maxLines = 2,
    super.key,
  });

  final String text;
  final TextStyle? style;

  /// Which edge the text is anchored to; the opposite edge is where it bleeds.
  final Alignment alignment;

  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final resolved =
        style ??
        AppType.heroFor(
          MediaQuery.sizeOf(context).width,
        ).copyWith(color: PosterSurface.inkOf(context));

    return Semantics(
      header: true,
      label: text,
      excludeSemantics: true,
      child: ClipRect(
        child: OverflowBox(
          alignment: alignment,
          maxWidth: double.infinity,
          fit: OverflowBoxFit.deferToChild,
          child: Text(
            text,
            style: resolved,
            maxLines: maxLines,
            softWrap: maxLines > 1,
            overflow: TextOverflow.clip,
          ),
        ),
      ),
    );
  }
}

/// The huge horizontal title-tabs from the reference: the selected section set
/// at display scale, with the next one running off the right edge.
///
/// It is a navigation control that looks like a magazine masthead. The word you
/// are not on is deliberately half-visible rather than tidy — that crop is the
/// affordance, and it says "there is more this way" better than a chevron does.
class PosterTabs extends StatelessWidget {
  const PosterTabs({
    required this.labels,
    required this.index,
    required this.onChanged,
    this.counts,
    this.style,
    super.key,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  /// How many things are in each section, set as a raised figure beside its
  /// word — the superscript that makes a masthead read as editorial rather than
  /// as a row of buttons. Must be the same length as [labels] when given.
  final List<int>? counts;

  /// Overrides the scale. Defaults to [AppType.displayFor], which is a masthead
  /// on a desktop and merely large on a phone; a page whose sections *are* its
  /// headline should pass [AppType.heroFor] instead.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final style = this.style ?? AppType.displayFor(width);
    assert(
      counts == null || counts!.length == labels.length,
      'PosterTabs was given ${counts!.length} counts for ${labels.length} '
      'labels — the two lists are positional.',
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpace.lg),
            Semantics(
              button: true,
              selected: i == index,
              label: labels[i],
              excludeSemantics: true,
              // A masthead tab sits on a poster field, so there is no wash it
              // could be seen through — it compresses instead, and clicks
              // rather than taps, because choosing a tab is a selection. See
              // [Pressable].
              child: Pressable(
                onTap: () => onChanged(i),
                overlay: false,
                pressedScale: Pressable.cardScale,
                haptic: PressHaptic.toggle,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      labels[i],
                      style: style.copyWith(
                        // The unselected label is the same ink at low opacity,
                        // not a different colour. On a saturated field a grey
                        // would read as a third hue.
                        color: i == index ? ink : ink.withValues(alpha: 0.35),
                      ),
                      maxLines: 1,
                    ),
                    if (counts != null) ...[
                      const SizedBox(width: 4),
                      Padding(
                        // Raised to sit against the cap height rather than the
                        // baseline: a superscript, the way a magazine sets a
                        // footnote, not a number parked next to a word.
                        padding: EdgeInsets.only(
                          top: (style.fontSize ?? 32) * 0.16,
                        ),
                        child: Text(
                          '${counts![i]}',
                          style: AppType.utility.copyWith(
                            color: i == index
                                ? ink.withValues(alpha: 0.7)
                                : ink.withValues(alpha: 0.3),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
