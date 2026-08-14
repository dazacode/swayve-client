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
  });

  /// The flat background. Saturated, mid-light, and used full-bleed.
  final Color field;

  /// Type and controls on that field — black or white, whichever actually
  /// reads. Never a grey compromise between them.
  final Color ink;

  /// Secondary text on the field: the same ink, stepped back. Derived rather
  /// than fixed so it follows the ink onto a dark field as readily as a light
  /// one.
  final Color inkSoft;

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
  );

  /// A poster whose colour is a deterministic hash of [seed].
  ///
  /// This is what a release with no artwork gets — never [neutral] — so a
  /// song with a missing cover still reads as *that song's* colour rather
  /// than as an inert grey box indistinguishable from every other one.
  static PosterPalette seeded(String seed) =>
      fromTint(ArtworkPalette.seedColor(seed));

  /// Builds a poster from a tint produced by [ArtworkPalette].
  static PosterPalette fromTint(Color? tint) {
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
    // Lightness is pushed to the middle rather than made bright: a field at 55%
    // takes black type cleanly, and one at 75% starts to look like a pastel,
    // which is a different design language altogether.
    final field = _legibleField(
      hsl.hue,
      (hsl.saturation * 1.5).clamp(0.62, 0.92),
      _lightnessFor(hsl.hue),
    );

    final ink = _inkFor(field);
    return PosterPalette(
      field: field,
      ink: ink,
      // 0.76, not 0.66. Dark ink stepped back on a light field stays
      // comfortable, but *white* ink at the same alpha over a mid-dark field
      // lands near 3:1 — fine for a caption, thin for the artist line under
      // every track title. The higher figure costs a little of the step
      // between primary and secondary and buys back the legibility.
      inkSoft: ink.withValues(alpha: 0.76),
    );
  }

  /// Resolves the poster for a cover already in the tint cache.
  ///
  /// Synchronous and null when nothing has been computed yet, so a screen can
  /// paint the right field on its first frame when returning to it.
  static PosterPalette? cached(String? artworkPath) {
    final tint = ArtworkPalette.cached(artworkPath);
    return tint == null ? null : fromTint(tint);
  }

  /// Resolves the poster for [artworkPath], decoding the cover if this is the
  /// first time it has been asked for.
  ///
  /// With no path at all, this still resolves — to [seeded], through
  /// [ArtworkPalette]'s own fallback — rather than answering [neutral]. A
  /// missing cover is not the same fact as a genuinely monochrome one, and
  /// only the latter should read as grey.
  static Future<PosterPalette> resolve(String? artworkPath,
      {String seed = ''}) async {
    final tint = await ArtworkPalette.resolve(artworkPath, seed: seed);
    return fromTint(tint);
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
  static Color _legibleField(double hue, double saturation, double lightness) {
    var value = lightness;
    var field = HSLColor.fromAHSL(1, hue, saturation, value).toColor();

    // Which way to walk: if the dark ink is already the better of the two, the
    // field is on the light side of the crossover and lightening it further
    // improves matters. Decided once, so every step strictly improves and the
    // loop cannot oscillate around the middle.
    final goLighter =
        contrastRatio(_inkDark, field) > contrastRatio(_inkLight, field);

    for (var step = 0; step < 16; step++) {
      if (_bestContrast(field) >= _minContrast) break;
      value = goLighter
          ? math.min(value + 0.03, 0.94)
          : math.max(value - 0.03, 0.08);
      field = HSLColor.fromAHSL(1, hue, saturation, value).toColor();
    }
    return field;
  }

  /// The contrast [field] offers whichever ink suits it better.
  static double _bestContrast(Color field) => math.max(
        contrastRatio(_inkDark, field),
        contrastRatio(_inkLight, field),
      );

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
      other.inkSoft == inkSoft;

  @override
  int get hashCode => Object.hash(field, ink, inkSoft);
}

/// Carries the current [PosterPalette] down to whatever is drawn on it.
///
/// Type, controls and dividers inside a poster region all need the same ink,
/// and threading three colours through every constructor is how one widget ends
/// up drawing white text on a yellow field.
class PosterSurface extends InheritedWidget {
  const PosterSurface({
    required this.palette,
    required super.child,
    super.key,
  });

  final PosterPalette palette;

  /// The enclosing poster, or null on an ordinary dark page.
  static PosterPalette? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<PosterSurface>()
      ?.palette;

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

  @override
  bool updateShouldNotify(PosterSurface oldWidget) =>
      oldWidget.palette != palette;
}
