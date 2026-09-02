import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../core/services/artwork_palette.dart';
import '../tokens/app_colors.dart';
import 'contrast.dart';
import 'music_theme.dart';

/// A record's colour, turned into a poster.
///
/// [ArtworkPalette] already finds the hue a person would name if you asked them
/// what colour a sleeve is, but it hands it back clamped dark and muted —
/// tuned for a tint behind white text on a near-black page. This takes the same
/// hue somewhere else entirely: a flat, saturated field strong enough to be the
/// whole background, with the ink chosen to sit on it.
///
/// That is the difference between "the page is tinted by the artwork" and "the
/// page *is* the artwork's colour". A yellow sleeve should produce a yellow
/// screen with black type on it, not a dark olive wash.
///
/// Derived from the cached tint rather than by decoding the image again, so a
/// poster costs nothing that the tint did not already cost.
@immutable
class PosterPalette {
  const PosterPalette({
    required this.field,
    required this.ink,
    required this.inkSoft,
    required this.inkFaint,
    this.highContrast = false,
  });

  /// The flat background. Saturated, mid-light, and used full-bleed.
  final Color field;

  /// Type and controls on that field — black or white, whichever actually
  /// reads. Never a grey compromise between them.
  final Color ink;

  /// Secondary text on the field: the same ink, stepped back. Derived rather
  /// than fixed so it follows the ink onto a dark field as readily as a light
  /// one.
  ///
  /// Opaque and *measured*, not an alpha taken on faith. It used to be
  /// `ink.withValues(alpha: 0.76)` with a comment observing that the previous
  /// figure "lands near 3:1" — an observation nothing in the suite checked, on
  /// the colour that sets the artist line under every track title. It is now
  /// walked until it genuinely clears the body-text floor against its own
  /// field, which also means it survives [lerp] like every other slot.
  final Color inkSoft;

  /// Rules, disabled marks, and the unplayed half of a progress line.
  ///
  /// Floored at 3:1 — the WCAG threshold for something that is not text — and
  /// no lower. The seek bar's inactive track was `ink` at 0.24 alpha, which
  /// composites to about 1.3:1 on a mid-value field: a control that told you
  /// how long the song was by being invisible.
  final Color inkFaint;

  /// Whether these colours were walked to the reinforced floors.
  ///
  /// Carried rather than inferred, so [lerp] can hand it on without trying to
  /// deduce from the colours which floor produced them — the two ends of a
  /// fade are always resolved under the same setting, because the setting
  /// changing is what rebuilt both of them.
  final bool highContrast;

  /// The neutral poster, for a monochrome sleeve or no artwork at all.
  ///
  /// A greyscale cover has no colour to enlarge, and inventing one would make
  /// the interface say something about the record that the record does not.
  /// Graphite and white is the honest answer.
  ///
  /// Lifted clear of [AppColors.canvas] rather than sitting a hair above it.
  /// A poster block is supposed to read as a deliberate field even when the
  /// record has no colour to give it; at `#161616` against a `#090909` page it
  /// read as an area that had failed to load.
  ///
  /// It stays graphite on the light ground too, and that is a decision rather
  /// than an oversight. A poster field is *the record's* colour taking over the
  /// page, not a tint of the page — a yellow sleeve makes a yellow field on
  /// either ground, and a monochrome sleeve has no colour to give, so the field
  /// falls back to the one neutral that is unmistakably a deliberate block.
  /// Mirroring this to a pale grey on the light ground would make a
  /// black-and-white record's poster vanish into the page it is supposed to be
  /// taking over, which is the exact failure the `#161616` version had.
  static const neutral = PosterPalette(
    field: Color(0xFF1F1F1F),
    ink: AppColors.textPrimary,
    inkSoft: AppColors.textSecondary,
    inkFaint: AppColors.textDisabled,
  );

  /// A poster whose colour is a deterministic hash of [seed].
  ///
  /// This is what a release with no artwork gets — never [neutral] — so a
  /// song with a missing cover still reads as *that song's* colour rather
  /// than as an inert grey box indistinguishable from every other one.
  static PosterPalette seeded(
    String seed, {
    bool highContrast = false,
    Brightness brightness = Brightness.dark,
  }) => fromTint(
    ArtworkPalette.seedColor(seed),
    highContrast: highContrast,
    brightness: brightness,
  );

  /// Builds a poster from a tint produced by [ArtworkPalette].
  ///
  /// [highContrast] raises every floor in here, and it exists because this
  /// class used to have no idea the setting was there. [AccentPalette] has
  /// answered it since the light ground landed — 4.6:1 ordinarily, 7:1
  /// reinforced — while the poster held one constant and ignored the system
  /// switch entirely. That left the three screens somebody actually looks at
  /// (a record, an artist, Now Playing) as the only surfaces in the product
  /// that did not respond to it.
  ///
  /// The cost is real and is the same trade `AccentPalette` already documents:
  /// at a 7:1 floor a saturated field walks a long way and comes out close to
  /// white or black with a cast of the record's colour left in it. Somebody
  /// who asked their operating system for high contrast did not ask for the
  /// yellow.
  ///
  /// [brightness] gives the ground a small, independent say in the starting
  /// point, on top of the shared saturation ceiling below. Beta feedback on a
  /// saturated red cover was blunt — "it too bright... can you darken the
  /// colour a bit" — and the old ceiling (a field pushed to as much as 92%
  /// saturation regardless of what produced it) earned that complaint on its
  /// own; that part is fixed for both grounds. The lean on top of it is
  /// smaller and answers a different question: a field this saturated is
  /// louder sitting on a near-black canvas than on a white one, so dark pulls
  /// a touch darker and light a touch lighter, before the legibility walk
  /// below has its say. Neither push is large enough to change which hue a
  /// person would name.
  static PosterPalette fromTint(
    Color? tint, {
    bool highContrast = false,
    Brightness brightness = Brightness.dark,
  }) {
    if (tint == null) return neutral;

    final hsl = HSLColor.fromColor(tint);

    // The extractor answers hue 240 at 5% saturation for a genuinely greyscale
    // sleeve. Enlarging that would put a wash of fake blue behind a black and
    // white record cover.
    if (hsl.saturation < 0.12) return neutral;

    // The tint arrives clamped to at most 62% saturation at 30% lightness,
    // which is correct for a wash and far too quiet for a field. The hue is the
    // part worth keeping; saturation and lightness are re-decided here.
    //
    // The old multiplier (1.5, clamped to 62-92%) meant almost every cover with
    // any real colour in it landed at or near the 92% ceiling. A first pass at
    // 1.25/40-68% was checked against the actual complaint — a saturated red
    // Playboi Carti cover on Now Playing — and still measured 68% saturation
    // on screen: still a loud, fully-formed red filling the page. No boost and
    // a lower ceiling (32-52%) is what it took to visibly calm that specific
    // cover down while still reading as "red" rather than as a wash.
    final lean = brightness == Brightness.dark
        ? -_darkLightnessLean
        : _lightLightnessLean;
    final lightness = (_lightnessFor(hsl.hue) + lean).clamp(0.30, 0.75);

    final field = _legibleField(
      hsl.hue,
      hsl.saturation.clamp(0.32, 0.52),
      lightness,
      highContrast: highContrast,
    );

    return _fromField(field, highContrast: highContrast);
  }

  /// How far dark and light pull the starting lightness away from
  /// [_lightnessFor]'s answer, before the legibility walk. See [fromTint].
  static const _darkLightnessLean = 0.09;
  static const _lightLightnessLean = 0.06;

  /// Derives the three inks for a field that has already been settled.
  ///
  /// Split out of [fromTint] because [lerp] needs exactly this and nothing
  /// else: mid-fade there is no tint to work from, only a colour that is
  /// halfway between two records.
  static PosterPalette _fromField(Color field, {required bool highContrast}) {
    final ink = _inkFor(field);
    final textFloor = highContrast ? _minContrastHighContrast : _minContrast;

    return PosterPalette(
      field: field,
      ink: ink,
      highContrast: highContrast,
      // Walked down from full strength rather than up from a guess, so the
      // answer is the *quietest* step back that still clears the floor. The
      // old 0.76 was a good guess and on most fields it survives this
      // unchanged; on the mid-dark ones it was the wrong side of the line.
      inkSoft: _steppedInk(ink, field, textFloor),
      inkFaint: _steppedInk(ink, field, _minContrastNonText),
    );
  }

  /// Blends [ink] into [field] as far as it will go while still clearing
  /// [floor].
  ///
  /// Opaque out, not an alpha. A composite that is measured once here cannot
  /// drift when it is painted over something slightly different, and it can be
  /// interpolated — an alpha cannot, which is how a translucent slot ends up
  /// cutting while every colour around it fades.
  static Color _steppedInk(Color ink, Color field, double floor) {
    var chosen = ink;
    // Downwards from opaque in twentieths. The first value that fails is one
    // step past the answer, so the previous one is kept.
    for (var alpha = 0.95; alpha >= 0.30; alpha -= 0.05) {
      final candidate = Color.alphaBlend(ink.withValues(alpha: alpha), field);
      if (contrastRatio(candidate, field) < floor) break;
      chosen = candidate;
    }
    return chosen;
  }

  // ------------------------------------------------------- moving backdrops
  //
  // Everything above resolves ink against a field that is a known, flat
  // colour. A moving cover breaks that assumption: what is actually behind
  // the type is a video nobody has seen, changing 30 times a second, and no
  // colour can be proven against it. The two members below are how this
  // class answers that without giving up the proof — they reason about the
  // *worst frame* rather than the frame on screen, which is a fact available
  // at build time.

  /// The least [field] a scrim must still lay over a moving cover for [ink]
  /// to keep the contrast this palette resolved it with.
  ///
  /// The worst thing a video can put behind the type is the extreme the ink
  /// already sits at — pure black under dark ink, pure white under light —
  /// because that is the end of the range the composite can be dragged
  /// towards. Ink is always at one extreme or the other ([_inkDark] and
  /// [_inkLight] are the only two values [_inkFor] returns), so the minimum
  /// contrast over every possible frame is reached at one known colour, and
  /// the whole question collapses to a single search for the veil that
  /// survives it.
  ///
  /// The floor is [_minContrastLargeText], not the body floor the rest of
  /// this class works to — see that constant for why the marks that land on
  /// a moving cover are large text by WCAG's own definition, and what
  /// measuring them against body copy cost.
  ///
  /// This is what makes the number adapt. A record whose field gives its ink
  /// 12:1 has headroom to spend and lets a lot of the video through; one
  /// scraping past its floor has none and keeps nearly all of its field.
  /// Asking the system for high contrast raises the floor and thickens every
  /// veil with it, which is the correct response to that setting on a
  /// surface whose whole problem is unpredictable ground.
  ///
  /// Returns 1 — solid field, no video visible — when even that would not
  /// clear the floor. That cannot happen for a palette this class built, and
  /// it is the right answer for one it did not.
  double get backdropVeil => _veilFor(
    ink,
    highContrast
        ? _minContrastLargeTextHighContrast
        : _minContrastLargeText,
  );

  /// This palette as it must be painted when [backdropVeil]'s scrim is all
  /// that separates the type from a video.
  ///
  /// [ink] and [field] are unchanged: the veil is chosen precisely so the
  /// primary ink survives, and the field is what the veil is made of. What
  /// has to move is the two quieter roles. [inkSoft] and [inkFaint] are
  /// derived by [_steppedInk] as the quietest step that still clears their
  /// floor **against the field** — which leaves them with, by construction,
  /// no headroom at all. Painted over a veil rather than over the field they
  /// were measured against, they are the first things to disappear, and on a
  /// bright frame they go first and worst: a timestamp and a transport glyph
  /// fading out while the title beside them holds.
  ///
  /// So they are re-derived here against the worst-case ground instead, which
  /// walks them back towards full [ink] by exactly as much as the veil costs
  /// them. On a dim frame they are stronger than they strictly need to be.
  /// That is the right direction to be wrong in for a mark that has to be
  /// legible on a picture nobody has seen.
  ///
  /// In practice this usually collapses both roles onto [ink] itself, and
  /// that is not a bug to be tuned away. [backdropVeil] holds the primary ink
  /// at exactly its floor over the worst frame, so by construction there is
  /// no quieter colour that also clears it — a tone hierarchy needs headroom
  /// and over a video there is none to spend. The hierarchy on this surface
  /// survives in the other dimension instead: the title is set at display
  /// size against a timestamp a third of its height, which is a distinction
  /// no frame can wash out. Colour carries it back the moment the canvas
  /// ends and the ground is a flat field again.
  PosterPalette overBackdrop() {
    final floor = highContrast
        ? _minContrastLargeTextHighContrast
        : _minContrastLargeText;
    final ground = _groundAt(ink, backdropVeil);
    return PosterPalette(
      field: field,
      ink: ink,
      highContrast: highContrast,
      inkSoft: _steppedInk(ink, ground, floor),
      inkFaint: _steppedInk(ink, ground, _minContrastNonText),
    );
  }

  /// The least veil that keeps [mark] at [floor] over its worst frame.
  ///
  /// Binary search rather than a closed form because relative luminance is
  /// gamma-encoded — there is no linear solution to invert. Monotonic in the
  /// veil (at 1 the ground *is* the field, which the palette already proves),
  /// so bisection converges on the smallest sufficient value; twelve steps
  /// resolve it to well under a thousandth, far finer than the eye or the
  /// compositor.
  double _veilFor(Color mark, double floor) {
    if (contrastRatio(mark, field) < floor) return 1;
    var low = 0.0;
    var high = 1.0;
    for (var i = 0; i < 12; i++) {
      final middle = (low + high) / 2;
      if (contrastRatio(mark, _groundAt(mark, middle)) >= floor) {
        high = middle;
      } else {
        low = middle;
      }
    }
    return high;
  }

  /// The composite [mark] is worst off against: [field] at [veil] laid over
  /// the extreme the mark itself sits at.
  Color _groundAt(Color mark, double veil) => Color.lerp(
    relativeLuminance(mark) > 0.5 ? _worstLight : _worstDark,
    field,
    veil,
  )!;

  /// The two extremes a frame can be. Pure, unlike [_inkDark], because a
  /// video really can contain both — this is a bound on the content, not a
  /// colour this app paints.
  static const _worstDark = Color(0xFF000000);
  static const _worstLight = Color(0xFFFFFFFF);

  /// The palette halfway between two records.
  ///
  /// The interesting part is that [ink] is **not** interpolated. Black to white
  /// passes through mid-grey, which measures about 1.5:1 against either end's
  /// field — so for a third of a second on every track change the type on a
  /// poster would be genuinely unreadable. Instead the ink is *chosen for the
  /// field that is actually on screen* at each step. It flips exactly once, at
  /// the crossover, and is the better of the two inks at every other moment.
  ///
  /// The alternative — fading through the ground's canvas — guarantees
  /// legibility and flashes the page black or white on every track change,
  /// which is the flicker `PosterScaffold`'s own background exists to prevent.
  static PosterPalette lerp(PosterPalette a, PosterPalette b, double t) {
    if (identical(a, b)) return a;
    return _fromField(
      Color.lerp(a.field, b.field, t) ?? b.field,
      highContrast: b.highContrast,
    );
  }

  /// Resolves the poster for a cover already in the tint cache.
  ///
  /// Synchronous and null when nothing has been computed yet, so a screen can
  /// paint the right field on its first frame when returning to it.
  static PosterPalette? cached(
    String? artworkPath, {
    bool highContrast = false,
    Brightness brightness = Brightness.dark,
  }) {
    final tint = ArtworkPalette.cached(artworkPath);
    return tint == null
        ? null
        : fromTint(tint, highContrast: highContrast, brightness: brightness);
  }

  /// Resolves the poster for [artworkPath], decoding the cover if this is the
  /// first time it has been asked for.
  ///
  /// With no path at all, this still resolves — to [seeded], through
  /// [ArtworkPalette]'s own fallback — rather than answering [neutral]. A
  /// missing cover is not the same fact as a genuinely monochrome one, and
  /// only the latter should read as grey.
  static Future<PosterPalette> resolve(
    String? artworkPath, {
    String seed = '',
    bool highContrast = false,
    Brightness brightness = Brightness.dark,
  }) async {
    final tint = await ArtworkPalette.resolve(artworkPath, seed: seed);
    return fromTint(tint, highContrast: highContrast, brightness: brightness);
  }

  /// The two inks, and the only two.
  ///
  /// Near-black rather than pure black, to match the app's own type colour —
  /// and the difference is not cosmetic. `#0A0A0A` has a relative luminance of
  /// about 0.003, not zero, which costs roughly 6% of every contrast ratio it
  /// takes part in. Computing against an idealised pure black shipped fields
  /// that measured 4.6:1 on paper and 4.49:1 on screen.
  static const _inkDark = Color(0xFF0A0A0A);
  static const _inkLight = Color(0xFFFFFFFF);

  /// The contrast the field must give its own ink. 4.6 rather than 4.5, so
  /// rounding never lands a shipped colour a hundredth under the line.
  static const _minContrast = 4.6;

  /// The same, for somebody who asked their system for high contrast. Matches
  /// `AccentPalette`'s reinforced floor exactly — one setting cannot mean two
  /// numbers in one product.
  static const _minContrastHighContrast = 7.0;

  /// The floor for anything that is not text: rules, disabled marks, the
  /// unplayed half of a seek line. WCAG's non-text threshold, and it does not
  /// move with the reinforced setting for the same reason a hairline does not
  /// become a border — it is a boundary, not a message.
  static const _minContrastNonText = 3.0;

  /// WCAG's large-text floor, and the one [backdropVeil] holds to.
  ///
  /// Not a relaxation of [_minContrast] but a different, correctly applied
  /// threshold: WCAG sets 3:1 for text at 24px, or 18.66px bold, and every
  /// mark that lands on a moving cover is past that line — the title is set
  /// at display size, and the transport glyphs and timestamps around it are
  /// large bold forms rather than body copy. Holding those to the body floor
  /// measured the wrong standard against them, and the veil it produced hid
  /// almost the whole canvas: a mean of 0.88 across the palette space, with
  /// some fields going fully opaque and showing no video at all.
  ///
  /// The body floor still governs everything painted on a flat field, which
  /// is every other surface in the app and every part of this one that is
  /// not over a backdrop. This is narrower than that on purpose.
  static const _minContrastLargeText = 3.0;

  /// The same, reinforced. WCAG's AAA threshold for large text, which is the
  /// step up from AA large in the same way [_minContrastHighContrast] is the
  /// step up from [_minContrast] for body copy.
  static const _minContrastLargeTextHighContrast = 4.5;

  /// A field of this hue that its own ink can actually be read on.
  ///
  /// The lightness ramp below is a good first guess and not a guarantee — mid
  /// violet came out at 4.32:1, because there is a band around
  /// [_inkCrossover] where a colour is too dark for black type and too light
  /// for white. Rather than hand-tune a curve until every hue happens to clear,
  /// the field is walked away from that band until it does.
  ///
  /// The direction is decided by which side of the crossover it starts on, so
  /// each step strictly improves and the loop cannot oscillate. Steps are 3% of
  /// lightness; in practice one or two are ever needed, and the colour that
  /// comes out is still recognisably the record's.
  static Color _legibleField(
    double hue,
    double saturation,
    double lightness, {
    required bool highContrast,
  }) {
    final floor = highContrast ? _minContrastHighContrast : _minContrast;
    var value = lightness;
    var field = HSLColor.fromAHSL(1, hue, saturation, value).toColor();

    // Which way to walk: if the dark ink is already the better of the two, the
    // field is on the light side of the crossover and lightening it further
    // improves matters. Decided once, so every step strictly improves and the
    // loop cannot oscillate around the middle.
    final goLighter =
        contrastRatio(_inkDark, field) > contrastRatio(_inkLight, field);

    // Twenty-four steps rather than sixteen: the reinforced floor is a longer
    // walk, and a loop that runs out before it clears would ship the one colour
    // this method exists to prevent.
    for (var step = 0; step < 24; step++) {
      if (_bestContrast(field) >= floor) break;
      value = goLighter
          ? math.min(value + 0.03, 0.94)
          : math.max(value - 0.03, 0.08);
      field = HSLColor.fromAHSL(1, hue, saturation, value).toColor();
    }
    return field;
  }

  /// The contrast [field] offers whichever ink suits it better.
  static double _bestContrast(Color field) =>
      math.max(contrastRatio(_inkDark, field), contrastRatio(_inkLight, field));

  /// How light the field should be, by hue.
  ///
  /// Not one number, because lightness is not how bright a colour looks. Yellow
  /// and green at 55% lightness are far brighter to the eye than blue or violet
  /// at the same figure — that is what the luminance coefficients in every
  /// contrast formula are describing. Holding one value would make a yellow
  /// field glare and a blue one look muddy beside it, so the yellows are pulled
  /// down and the blues lifted, and the two end up looking like the same
  /// decision.
  static double _lightnessFor(double hue) {
    // Distance from 60°, which is the brightest point of the hue circle.
    final fromYellow = (hue - 60).abs();
    final wrapped = fromYellow > 180 ? 360 - fromYellow : fromYellow;
    final brightness = 1 - (wrapped / 180); // 1 at yellow, 0 at blue.
    return 0.60 - brightness * 0.13;
  }

  /// Black or white, whichever genuinely reads on [background].
  ///
  /// Straight WCAG relative luminance rather than a lightness threshold. The
  /// two disagree exactly where it matters: a saturated yellow sits at moderate
  /// HSL lightness while being one of the brightest colours on screen, and a
  /// lightness test happily puts white on it.
  static Color _inkFor(Color background) =>
      contrastRatio(_inkDark, background) >=
          contrastRatio(_inkLight, background)
      ? _inkDark
      : _inkLight;

  @override
  bool operator ==(Object other) =>
      other is PosterPalette &&
      other.field == field &&
      other.ink == ink &&
      other.inkSoft == inkSoft &&
      other.inkFaint == inkFaint &&
      other.highContrast == highContrast;

  @override
  int get hashCode => Object.hash(field, ink, inkSoft, inkFaint, highContrast);
}

/// Carries the current [PosterPalette] down to whatever is drawn on it.
///
/// Type, controls and dividers inside a poster region all need the same ink,
/// and threading three colours through every constructor is how one widget ends
/// up drawing white text on a yellow field.
class PosterSurface extends InheritedWidget {
  const PosterSurface({required this.palette, required super.child, super.key});

  final PosterPalette palette;

  /// The enclosing poster, or null on an ordinary dark page.
  static PosterPalette? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PosterSurface>()?.palette;

  /// The ink to draw with here — the poster's, or the ground's ordinary text
  /// colour when this isn't inside one.
  ///
  /// The fallback reads the theme rather than [AppColors] because the "not
  /// inside a poster" case is an ordinary page, and an ordinary page is now
  /// either black or white. This is the single most-called function in the
  /// poster register: every headline, every row and every control on Now
  /// Playing, album and artist goes through it, and a fallback frozen on the
  /// dark ground would have made all of them near-white on a light page while
  /// the posters themselves stayed perfectly correct.
  static Color inkOf(BuildContext context) =>
      maybeOf(context)?.ink ?? context.music.textPrimary;

  static Color inkSoftOf(BuildContext context) =>
      maybeOf(context)?.inkSoft ?? context.music.textSecondary;

  /// The faint ink: rules, disabled marks, the unplayed half of a seek line.
  ///
  /// Off a poster this resolves to the ground's own disabled colour, which is
  /// already measured against the canvas — so a widget can ask for it without
  /// knowing whether it is standing on a record's field or on an ordinary page.
  static Color inkFaintOf(BuildContext context) =>
      maybeOf(context)?.inkFaint ?? context.music.textDisabled;

  @override
  bool updateShouldNotify(PosterSurface oldWidget) =>
      oldWidget.palette != palette;
}
