import 'dart:ui' show Brightness;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/accent_controller.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/theme/accent_palette.dart';
import 'package:music_sync/design/theme/ground_palette.dart';
import 'package:music_sync/design/theme/contrast.dart';
import 'package:music_sync/design/theme/poster_palette.dart';
import 'package:music_sync/design/tokens/app_colors.dart';

/// Every hue on the wheel, at the saturations a real cover produces.
///
/// The accent is derived from artwork, so "which colours does this have to
/// survive" is not a question with a short answer — it is the whole circle.
Iterable<Color> _wheel() sync* {
  for (var hue = 0; hue < 360; hue += 5) {
    for (final saturation in const [0.2, 0.5, 0.85, 1.0]) {
      for (final lightness in const [0.15, 0.3, 0.5, 0.7, 0.85]) {
        yield HSLColor.fromAHSL(
          1,
          hue.toDouble(),
          saturation,
          lightness,
        ).toColor();
      }
    }
  }
}

void main() {
  // `PlayerController` builds an `AudioPlayer`, which reaches for a platform
  // channel the moment it is constructed.
  TestWidgetsFlutterBinding.ensureInitialized();

  // Both grounds, every test, because the product now has two of them and the
  // interesting failures are the ones that are correct on one and inverted on
  // the other. The legibility walk used to lift lightness unconditionally,
  // which is right against near-black and exactly backwards against white: a
  // yellow record "normalised" upward on a light page ends up brighter than the
  // page it is drawn on. Nothing in the old suite could have caught that,
  // because the old suite only ever had one ground to ask about.
  for (final ground in const <GroundPalette>[
    GroundPalette.dark,
    GroundPalette.light,
  ]) {
    final name = ground.brightness == Brightness.dark ? 'dark' : 'light';

    group('AccentPalette on the $name ground', () {
      test('every hue it can be handed stays legible on the canvas', () {
        // The accent is set as 11px type in places — a utility label, a
        // duration on the current row — so it has to clear the small-text
        // threshold and not merely the 3:1 that non-text UI would allow.
        // Anything short of this and a record with a deep blue sleeve produces
        // an interface whose live parts cannot be read.
        for (final seed in _wheel()) {
          final accent = AccentPalette.from(seed, ground: ground);
          final ratio = contrastRatio(accent.base, ground.canvas);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                'accent ${accent.base} from $seed measures '
                '${ratio.toStringAsFixed(2)}:1 on the $name canvas',
          );
        }
      });

      test('what is written on the accent can be read on it', () {
        for (final seed in _wheel()) {
          final accent = AccentPalette.from(seed, ground: ground);
          final ratio = contrastRatio(accent.onAccent, accent.base);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '${accent.onAccent} on ${accent.base} measures '
                '${ratio.toStringAsFixed(2)}:1',
          );
        }
      });

      test('the hue survives the trip', () {
        // The whole point is that the interface turns *the record's* colour. A
        // legibility pass that quietly walked red to orange would clear every
        // contrast check above and still be wrong. This is the guarantee the
        // light ground puts under the most strain: clearing 4.6:1 on white
        // means walking a yellow sleeve down to a dark olive, and the promise
        // is only that it is still *that record's* hue, not that it is still
        // vivid.
        for (final seed in _wheel()) {
          final source = HSLColor.fromColor(seed);
          if (source.saturation < 0.12) continue;

          final result = HSLColor.fromColor(
            AccentPalette.from(seed, ground: ground).base,
          );
          final delta = (source.hue - result.hue).abs() % 360;
          final distance = delta > 180 ? 360 - delta : delta;
          expect(
            distance,
            lessThan(2),
            reason: 'hue ${source.hue} came back as ${result.hue}',
          );
        }
      });

      test(
        'a monochrome cover keeps the brand colour rather than inventing one',
        () {
          // The extractor answers a near-grey for a genuinely black-and-white
          // sleeve. Enlarging that would put a grey play button on screen, which
          // signals nothing at all.
          for (final grey in const [
            Color(0xFF000000),
            Color(0xFF808080),
            Color(0xFFFFFFFF),
            Color(0xFF2E2E33),
          ]) {
            expect(
              AccentPalette.from(grey, ground: ground),
              AccentPalette.signalFor(ground),
            );
          }
        },
      );

      test('hover lifts off the page and pressed sinks into it', () {
        // Stated as distance from the ground rather than as "hover is
        // lighter", which is what it used to say and which is only true on
        // one of the two. Lighter means *more* prominent on a black page and
        // *less* on a white one, so a rule phrased in lightness would have
        // shipped a light-mode hover that made the control recede at the exact
        // moment it was being pointed at.
        for (final seed in _wheel()) {
          final accent = AccentPalette.from(seed, ground: ground);
          expect(
            contrastRatio(accent.hover, ground.canvas),
            greaterThan(contrastRatio(accent.pressed, ground.canvas)),
            reason: 'hover and pressed collapsed together for $seed',
          );
        }
      });

      test('nothing playing is the brand colour', () {
        expect(
          AccentPalette.fromTint(null, ground: ground),
          AccentPalette.signalFor(ground),
        );
      });

      test(
        'the brand colour itself clears the bar it sets for everyone else',
        () {
          // Signal Blue is `#4D6BFF`, which measures 4.61:1 on the dark canvas —
          // it was chosen to sit a hundredth over the line — and 3.96:1 on the
          // light one. The brand colour fails its own rule the moment the lights
          // come on, so the light ground gets the same hue walked down until it
          // clears rather than a second blue picked by eye.
          final signal = AccentPalette.signalFor(ground);
          final ratio = contrastRatio(signal.base, ground.canvas);
          expect(
            ratio,
            greaterThanOrEqualTo(4.6),
            reason:
                'Signal Blue on the $name ground is ${signal.base} at '
                '${ratio.toStringAsFixed(2)}:1',
          );
        },
      );
    });
  }

  group('the accent as a filled area', () {
    test('a filled area is painted the colour of that poster card', () {
      // The property the whole split exists for. The phone's mini player is
      // filled with the accent and sits directly beneath a shelf of cards each
      // painted with `PosterPalette`'s field — taken from the same artwork. If
      // these two are merely *similar* the pair reads as a mistake, which is
      // exactly what shipped: on the light ground the bar was a pine and the
      // card above it a mint, 0.29 of lightness apart.
      //
      // Asserted on both grounds because the field must not move when the
      // lights come on: a poster card is the record's colour and not a tint of
      // the page, and the thing filled with the accent has to agree with it.
      for (final seed in _wheel()) {
        if (HSLColor.fromColor(seed).saturation < 0.12) continue;
        final poster = PosterPalette.fromTint(seed);
        for (final ground in [GroundPalette.dark, GroundPalette.light]) {
          final accent = AccentPalette.from(seed, ground: ground);
          expect(accent.field, poster.field, reason: 'seed $seed on $ground');
          expect(accent.onField, poster.ink, reason: 'seed $seed on $ground');
        }
      }
    });

    test('what is written on a filled area can be read on it', () {
      // `onField` is computed rather than assumed white for the same reason
      // `onAccent` is: half the library produces a field that black type
      // belongs on.
      for (final seed in _wheel()) {
        final accent = AccentPalette.from(seed);
        final ratio = contrastRatio(accent.onField, accent.field);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason:
              '${accent.onField} on ${accent.field} measures '
              '${ratio.toStringAsFixed(2)}:1',
        );
      }
    });

    test('hover and pressed sit either side of the fill, not of the mark', () {
      // Every control that reads these is a filled one. Stepping them from the
      // mark would have a hovered play button jump to a colour a third of the
      // page away from its own resting fill — invisible on the dark ground,
      // where mark and fill nearly coincide, and glaring on the light one.
      for (final ground in [GroundPalette.dark, GroundPalette.light]) {
        for (final seed in _wheel()) {
          final a = AccentPalette.from(seed, ground: ground);
          final fill = relativeLuminance(a.field);
          final hover = relativeLuminance(a.hover);
          final pressed = relativeLuminance(a.pressed);
          final away = ground.brightness == Brightness.dark;
          expect(
            away ? hover > fill : hover < fill,
            isTrue,
            reason: 'hover did not lift off the page for $seed on $ground',
          );
          expect(
            away ? pressed < fill : pressed > fill,
            isTrue,
            reason: 'pressed did not sink into the page for $seed on $ground',
          );
        }
      }
    });

    test('the brand fills with the brand colour on either ground', () {
      // Signal Blue was authored as a fill — it is what the play button has
      // been filled with for the product's whole life — so unlike a record's
      // accent it needs no adapting. And nothing is waiting to match it: the
      // brand stands in when a sleeve is monochrome, and a monochrome sleeve's
      // poster is graphite rather than blue.
      for (final ground in [GroundPalette.dark, GroundPalette.light]) {
        expect(AccentPalette.signalFor(ground).field, AppColors.accent);
        expect(AccentPalette.signalFor(ground).onField, AppColors.textOnAccent);
      }
    });
  });

  group('AccentPalette defaults', () {
    test('the dark ground is what an unqualified call still means', () {
      // Roughly four hundred call sites predate the light theme and none of
      // them pass a ground. The default has to be the ground the product
      // shipped with, or every one of them silently changes colour.
      expect(
        AccentPalette.from(const Color(0xFFE5484D)),
        AccentPalette.from(const Color(0xFFE5484D), ground: GroundPalette.dark),
      );
      expect(AccentPalette.fromTint(null), AccentPalette.signal);
    });

    test('the same record produces two different accents', () {
      // Not a tautology worth skipping: the whole reason `app.dart` normalises
      // the seed twice is that one answer cannot serve both grounds. A
      // regression that made `ground` a no-op would leave every light-mode
      // accent at its dark-mode lightness, which is legible on black and
      // frequently invisible on white — and would break nothing else.
      const seed = Color(0xFFE7B23C);
      expect(
        AccentPalette.from(seed, ground: GroundPalette.light).base,
        isNot(AccentPalette.from(seed, ground: GroundPalette.dark).base),
      );
    });
  });

  group('AccentController', () {
    late AppDatabase db;
    late PlayerController player;

    setUp(() {
      db = AppDatabase.openInMemory();
      player = PlayerController(library: LibraryStore(db), database: db);
    });

    tearDown(() {
      player.dispose();
      db.dispose();
    });

    test('follows the music until told to hold a colour', () {
      final accent = AccentController(player: player, database: db);
      addTearDown(accent.dispose);

      expect(accent.source, AccentSource.artwork);

      accent.chooseColor(const Color(0xFFE5484D));
      // Choosing is also switching. A swatch that sets a colour but leaves the
      // interface following the music reads as a control that does nothing.
      expect(accent.source, AccentSource.fixed);
      expect(accent.seed, const Color(0xFFE5484D));

      accent.setSource(AccentSource.artwork);
      expect(
        accent.chosenColor,
        const Color(0xFFE5484D),
        reason: 'the chosen colour survives switching away from it',
      );
    });

    test('the choice outlives the process', () {
      final first = AccentController(player: player, database: db)
        ..chooseColor(const Color(0xFF3ECF7E));
      first.dispose();

      final second = AccentController(player: player, database: db);
      addTearDown(second.dispose);

      expect(second.source, AccentSource.fixed);
      expect(second.chosenColor, const Color(0xFF3ECF7E));
    });
  });
}
