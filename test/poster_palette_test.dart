import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/design/theme/contrast.dart';
import 'package:music_sync/design/theme/poster_palette.dart';

/// The poster's colours, measured rather than eyeballed.
///
/// Every field here is derived from somebody's artwork, which means the input
/// is arbitrary and the output still has to be readable. Four things were true
/// before these tests existed and none of them were checked:
///
/// * `inkSoft` was an alpha with a comment noting the previous value "lands
///   near 3:1" — on the colour that sets the artist line under every track.
/// * There was no faint ink at all, so the seek bar invented one at 0.24 alpha
///   that composites to about 1.3:1.
/// * The palette had no idea high contrast existed, while `AccentPalette` had
///   answered it for as long as the light ground has shipped.
/// * The cross-fade tweened the field and cut the ink, so the type was the
///   wrong colour for its background for a third of a second per track change.
void main() {
  /// A sweep wide enough to catch the awkward hues — violet and the blue-green
  /// band are where a field is too dark for black type and too light for white.
  final hues = [for (var h = 0.0; h < 360; h += 15) h];

  PosterPalette posterFor(double hue, {bool highContrast = false}) =>
      PosterPalette.fromTint(
        HSLColor.fromAHSL(1, hue, 0.5, 0.3).toColor(),
        highContrast: highContrast,
      );

  group('every ink reads on its own field', () {
    test('the primary ink clears the body floor at every hue', () {
      for (final hue in hues) {
        final poster = posterFor(hue);
        expect(
          contrastRatio(poster.ink, poster.field),
          greaterThanOrEqualTo(4.6),
          reason: 'hue $hue',
        );
      }
    });

    test('the soft ink clears the body floor too', () {
      // It is body text — the artist line under every track title — so it takes
      // the same floor as the primary ink rather than a caption's.
      for (final hue in hues) {
        final poster = posterFor(hue);
        expect(
          contrastRatio(poster.inkSoft, poster.field),
          greaterThanOrEqualTo(4.6),
          reason: 'hue $hue',
        );
      }
    });

    test('the faint ink clears the non-text floor', () {
      for (final hue in hues) {
        final poster = posterFor(hue);
        expect(
          contrastRatio(poster.inkFaint, poster.field),
          greaterThanOrEqualTo(3.0),
          reason: 'hue $hue',
        );
      }
    });

    test('the three inks are ordered, so the hierarchy is real', () {
      for (final hue in hues) {
        final poster = posterFor(hue);
        final primary = contrastRatio(poster.ink, poster.field);
        final soft = contrastRatio(poster.inkSoft, poster.field);
        final faint = contrastRatio(poster.inkFaint, poster.field);
        expect(primary, greaterThanOrEqualTo(soft), reason: 'hue $hue');
        expect(soft, greaterThanOrEqualTo(faint), reason: 'hue $hue');
      }
    });

    test('the inks are opaque, so they can be interpolated', () {
      // An alpha cannot be lerped against a changing background without going
      // wrong halfway, which is how one slot ends up cutting while the colours
      // around it fade.
      for (final hue in hues) {
        final poster = posterFor(hue);
        expect(poster.inkSoft.a, 1.0, reason: 'hue $hue');
        expect(poster.inkFaint.a, 1.0, reason: 'hue $hue');
      }
    });
  });

  group('high contrast reaches the poster', () {
    test('every hue clears the reinforced floor when asked', () {
      for (final hue in hues) {
        final poster = posterFor(hue, highContrast: true);
        expect(
          contrastRatio(poster.ink, poster.field),
          greaterThanOrEqualTo(7.0),
          reason: 'hue $hue',
        );
        expect(
          contrastRatio(poster.inkSoft, poster.field),
          greaterThanOrEqualTo(7.0),
          reason: 'hue $hue',
        );
      }
    });

    test('it actually changes the field rather than passing silently', () {
      // The regression this guards: adding the parameter and never threading it
      // through the walk would leave every assertion above passing by luck on
      // the hues that already cleared 7:1.
      final moved = hues.where((hue) {
        return posterFor(hue).field != posterFor(hue, highContrast: true).field;
      });
      expect(moved, isNotEmpty);
    });

    test('the palette carries which floor produced it', () {
      expect(posterFor(40).highContrast, isFalse);
      expect(posterFor(40, highContrast: true).highContrast, isTrue);
    });

    test('a monochrome sleeve is neutral on either floor', () {
      final grey = HSLColor.fromAHSL(1, 240, 0.05, 0.3).toColor();
      expect(PosterPalette.fromTint(grey), PosterPalette.neutral);
      expect(
        PosterPalette.fromTint(grey, highContrast: true),
        PosterPalette.neutral,
      );
    });
  });

  group('the field answers to the ground', () {
    // A saturated red is the shape of the "it too bright" complaint this
    // guards against: the field must never reach the old 92% ceiling, on
    // either ground, and dark and light must not land on the same field.
    final tint = HSLColor.fromAHSL(1, 8, 0.6, 0.3).toColor();

    test('neither ground pushes the field back to the old ceiling', () {
      for (final brightness in Brightness.values) {
        final poster = PosterPalette.fromTint(tint, brightness: brightness);
        final saturation = HSLColor.fromColor(poster.field).saturation;
        expect(saturation, lessThanOrEqualTo(0.55), reason: '$brightness');
      }
    });

    test('dark and light lean the field in different directions', () {
      final dark = PosterPalette.fromTint(tint, brightness: Brightness.dark);
      final light = PosterPalette.fromTint(tint, brightness: Brightness.light);
      expect(dark.field, isNot(light.field));
    });

    test('every hue still clears the body floor on both grounds', () {
      for (final hue in hues) {
        for (final brightness in Brightness.values) {
          final poster = PosterPalette.fromTint(
            HSLColor.fromAHSL(1, hue, 0.5, 0.3).toColor(),
            brightness: brightness,
          );
          expect(
            contrastRatio(poster.ink, poster.field),
            greaterThanOrEqualTo(4.6),
            reason: 'hue $hue, $brightness',
          );
        }
      }
    });
  });

  group('the cross-fade stays legible the whole way across', () {
    // The worst pair there is: one field wants black type, the other white, so
    // the ink has to flip somewhere in the middle.
    final pale = PosterPalette.fromTint(
      HSLColor.fromAHSL(1, 55, 0.9, 0.5).toColor(),
    );
    final deep = PosterPalette.fromTint(
      HSLColor.fromAHSL(1, 230, 0.9, 0.2).toColor(),
    );

    test('the two ends genuinely take different inks', () {
      expect(
        pale.ink,
        isNot(deep.ink),
        reason: 'the fixture is only meaningful across an ink flip',
      );
    });

    test('ink never falls under the non-text floor mid-fade', () {
      // It cannot hold 4.6:1 at every instant — no field-to-field transition
      // can — but it must never reach the mid-grey-on-mid-field state that
      // linear interpolation of the ink itself would produce.
      for (var i = 0; i <= 20; i++) {
        final t = i / 20;
        final step = PosterPalette.lerp(pale, deep, t);
        expect(
          contrastRatio(step.ink, step.field),
          greaterThanOrEqualTo(3.0),
          reason: 't = $t',
        );
      }
    });

    test('the ink flips exactly once', () {
      var flips = 0;
      var previous = PosterPalette.lerp(pale, deep, 0).ink;
      for (var i = 1; i <= 20; i++) {
        final ink = PosterPalette.lerp(pale, deep, i / 20).ink;
        if (ink != previous) flips++;
        previous = ink;
      }
      expect(flips, 1);
    });

    test('the ends are the palettes themselves', () {
      expect(PosterPalette.lerp(pale, deep, 0).field, pale.field);
      expect(PosterPalette.lerp(pale, deep, 1).field, deep.field);
      expect(PosterPalette.lerp(pale, deep, 0).ink, pale.ink);
      expect(PosterPalette.lerp(pale, deep, 1).ink, deep.ink);
    });

    test('every slot moves, so none of them cuts', () {
      final middle = PosterPalette.lerp(pale, deep, 0.5);
      expect(middle.field, isNot(pale.field));
      expect(middle.inkSoft, isNot(pale.inkSoft));
      expect(middle.inkFaint, isNot(pale.inkFaint));
    });

    test('the reinforced floor survives the fade', () {
      final a = PosterPalette.fromTint(
        HSLColor.fromAHSL(1, 55, 0.9, 0.5).toColor(),
        highContrast: true,
      );
      final b = PosterPalette.fromTint(
        HSLColor.fromAHSL(1, 230, 0.9, 0.2).toColor(),
        highContrast: true,
      );
      expect(PosterPalette.lerp(a, b, 0.5).highContrast, isTrue);
    });
  });

  /// The veil a moving cover is read through.
  ///
  /// A canvas is arbitrary video, so nothing on it can be measured directly.
  /// What can be measured is the worst frame it could possibly contain — pure
  /// black under dark ink, pure white under light — and that is what every
  /// claim here is made against. A veil that survives the worst frame
  /// survives every other one.
  group('a veil over a moving cover', () {
    /// The composite the type is worst off against at [veil].
    Color worstGround(PosterPalette palette, double veil) => Color.lerp(
      relativeLuminance(palette.ink) > 0.5
          ? const Color(0xFFFFFFFF)
          : const Color(0xFF000000),
      palette.field,
      veil,
    )!;

    /// Every hue, so a claim is about the maths and not about one lucky
    /// colour. Both lightness ends included: they are where the ink flips,
    /// and where a veil derived from one end would be wrong at the other.
    final everywhere = <PosterPalette>[
      for (var hue = 0.0; hue < 360; hue += 15)
        for (final lightness in const [0.18, 0.42, 0.66, 0.88])
          PosterPalette.fromTint(
            HSLColor.fromAHSL(1, hue, 0.72, lightness).toColor(),
          ),
    ];

    test('the ink still clears its floor on the worst frame', () {
      // WCAG's large-text floor, which is the correct one for marks set at
      // display size — see `_minContrastLargeText`. Slightly under 3 to
      // absorb the bisection's own resolution.
      for (final palette in everywhere) {
        expect(
          contrastRatio(
            palette.ink,
            worstGround(palette, palette.backdropVeil),
          ),
          greaterThanOrEqualTo(2.99),
          reason: 'field ${palette.field} left its ink on the video',
        );
      }
    });

    test('it is the least veil that does, not a safe guess', () {
      // One step thinner has to fail, or the veil is hiding more of the
      // canvas than the contrast actually requires — which is the whole
      // defect a fixed constant had.
      for (final palette in everywhere) {
        if (palette.backdropVeil >= 0.999) continue;
        expect(
          contrastRatio(
            palette.ink,
            worstGround(palette, palette.backdropVeil - 0.01),
          ),
          lessThan(3.0),
          reason: 'field ${palette.field} veils more than it needs to',
        );
      }
    });

    test('it adapts: headroom buys a thinner veil', () {
      // A field whose ink clears the floor comfortably can afford to show
      // more video than one that scrapes past it. This is the claim a
      // constant could not make.
      final ranked = [...everywhere]
        ..sort(
          (a, b) => contrastRatio(
            a.ink,
            a.field,
          ).compareTo(contrastRatio(b.ink, b.field)),
        );
      final tightest = ranked.first;
      final roomiest = ranked.last;
      expect(
        contrastRatio(roomiest.ink, roomiest.field),
        greaterThan(contrastRatio(tightest.ink, tightest.field)),
      );
      expect(roomiest.backdropVeil, lessThan(tightest.backdropVeil));
    });

    test('asking for high contrast thickens it', () {
      for (var hue = 0.0; hue < 360; hue += 45) {
        final tint = HSLColor.fromAHSL(1, hue, 0.72, 0.5).toColor();
        final ordinary = PosterPalette.fromTint(tint);
        final reinforced = PosterPalette.fromTint(tint, highContrast: true);
        expect(
          reinforced.backdropVeil,
          greaterThanOrEqualTo(ordinary.backdropVeil),
          reason: 'high contrast let more video through at hue $hue',
        );
      }
    });

    test('the quiet ink roles are re-proved against the veil', () {
      // `inkSoft` and `inkFaint` are derived as the quietest step that still
      // clears their floor *against the field*, so they have no headroom at
      // all and are the first marks a veil costs. Over a backdrop they are
      // measured against what they are actually painted on instead, which
      // can only ever move them towards full ink — never away from it.
      for (final palette in everywhere) {
        final over = palette.overBackdrop();
        final ground = worstGround(palette, palette.backdropVeil);
        expect(
          contrastRatio(over.inkSoft, ground),
          greaterThanOrEqualTo(contrastRatio(palette.inkSoft, ground)),
          reason: 'soft ink got quieter over a video on ${palette.field}',
        );
        expect(
          contrastRatio(over.inkFaint, ground),
          greaterThanOrEqualTo(contrastRatio(palette.inkFaint, ground)),
          reason: 'faint ink got quieter over a video on ${palette.field}',
        );
      }
    });

    test('a quiet role never outlives the headroom that would justify it', () {
      // The veil holds the primary ink at exactly its floor on the worst
      // frame, so nothing quieter than the ink can also clear it. Both roles
      // therefore land on the ink itself, and the tone hierarchy this
      // surface normally carries is spent — deliberately, and only while a
      // canvas is playing. If this ever stops being true the veil has grown
      // slack that `backdropVeil` should have spent on showing more video.
      for (final palette in everywhere) {
        final over = palette.overBackdrop();
        expect(over.inkSoft, palette.ink);
        expect(over.inkFaint, palette.ink);
      }
    });

    test('it leaves the field and the primary ink where they were', () {
      // The veil is chosen so the ink survives; moving the ink as well would
      // be solving the same problem twice and would take the palette's own
      // proof with it. The scrim is made of the field, so that cannot move
      // either.
      for (final palette in everywhere) {
        final over = palette.overBackdrop();
        expect(over.field, palette.field);
        expect(over.ink, palette.ink);
        expect(over.highContrast, palette.highContrast);
      }
    });
  });
}
