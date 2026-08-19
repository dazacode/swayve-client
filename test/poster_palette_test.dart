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
}
