import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/app/app.dart' show ReinforcedGround;
import 'package:music_sync/design/design.dart';

/// The reinforced grounds, and the switch that selects them.
///
/// Flutter 3.47 started answering `MediaQuery.highContrastOf` on Android as
/// well as on Apple's platforms, which is what made this worth building: the
/// setting was previously readable on a minority of the devices this app runs
/// on, and a palette nobody could reach was not worth measuring.
///
/// Two kinds of guard live here and they fail in completely different ways.
/// The palette assertions fail as an interface that is *technically* in high
/// contrast and still cannot be read — a divider at 1.21:1 does not throw. The
/// wiring assertions fail as a set of beautifully measured colours that never
/// leave `ground_palette.dart`, which is the more likely of the two and the one
/// nothing else in this suite would notice.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Each reinforced ground beside the one it reinforces.
  const pairs = <(String, GroundPalette, GroundPalette)>[
    ('dark', GroundPalette.dark, GroundPalette.darkHighContrast),
    ('light', GroundPalette.light, GroundPalette.lightHighContrast),
  ];

  for (final (name, plain, hc) in pairs) {
    group('the reinforced $name ground', () {
      test('type clears AAA on both the canvas and the surface', () {
        // AAA rather than AA, because AA is what the plain grounds already
        // hold — `textSecondary` measures 6.40:1 on dark and 6.51:1 on light,
        // both comfortably past the 4.5:1 floor. A high-contrast mode that
        // landed on the same numbers would be a setting that does nothing.
        for (final (slot, colour) in [
          ('textPrimary', hc.textPrimary),
          ('textSecondary', hc.textSecondary),
        ]) {
          for (final (where, against) in [
            ('canvas', hc.canvas),
            ('surface', hc.surface),
          ]) {
            final ratio = contrastRatio(colour, against);
            expect(
              ratio,
              greaterThanOrEqualTo(7),
              reason:
                  '$slot on the $name $where measures '
                  '${ratio.toStringAsFixed(2)}:1',
            );
          }
        }
      });

      test('even the de-emphasised text clears AA', () {
        // `textDisabled` is the one slot the plain grounds deliberately leave
        // below the reading threshold — 3.12:1 on dark, 3.11:1 on light — on
        // the argument that nothing a reader must make out is ever painted
        // with it. That argument is a judgement about who is reading, and it
        // is exactly the judgement somebody overrules by turning this setting
        // on.
        for (final (where, against) in [
          ('canvas', hc.canvas),
          ('surface', hc.surface),
        ]) {
          final ratio = contrastRatio(hc.textDisabled, against);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                'textDisabled on the $name $where measures '
                '${ratio.toStringAsFixed(2)}:1',
          );
        }
      });

      test('a hairline becomes a rule that can actually be seen', () {
        // The assertion this whole ground exists for. This design separates
        // with a single rule and a gap rather than with card outlines and
        // shadows, so the divider is not decoration — it is the only thing
        // saying where one track row ends and the next begins. On the plain
        // grounds it sits at 1.21:1 and 1.32:1, which is a deliberate choice
        // and an unreadable one for anybody who asked for this.
        //
        // 3:1 is the WCAG floor for a non-text element, and it is checked
        // against all three surfaces a rule gets drawn on rather than against
        // the one that flatters it. `divider` on the plain light ground is a
        // cautionary tale: it was set at `#E4E4E7`, which is right on white
        // and vanishes on `surfaceRaised`, and the bug it produced was a menu
        // with no edge.
        for (final (where, against) in [
          ('canvas', hc.canvas),
          ('surface', hc.surface),
          ('surfaceRaised', hc.surfaceRaised),
        ]) {
          for (final (slot, colour) in [
            ('divider', hc.divider),
            ('dividerStrong', hc.dividerStrong),
          ]) {
            final ratio = contrastRatio(colour, against);
            expect(
              ratio,
              greaterThanOrEqualTo(3),
              reason:
                  '$slot on the $name $where measures '
                  '${ratio.toStringAsFixed(2)}:1',
            );
          }
        }
      });

      test('the status trio stops being the ground that loses', () {
        // The plain light ground gives up here and says so in its own
        // documentation: there is no green that is both recognisably green and
        // readable as 11px type on white, so `positive` sits at 4.99:1 and the
        // product accepts it. High contrast is where that stops being
        // acceptable — a "SYNCING" label is a word somebody is trying to read.
        for (final (slot, colour) in [
          ('positive', hc.positive),
          ('caution', hc.caution),
          ('negative', hc.negative),
        ]) {
          final ratio = contrastRatio(colour, hc.canvas);
          expect(
            ratio,
            greaterThanOrEqualTo(7),
            reason:
                '$slot on the $name canvas measures '
                '${ratio.toStringAsFixed(2)}:1',
          );
        }
      });

      test('the glyph in a missing cover is one', () {
        // 1.51:1 and 1.56:1 on the plain grounds. A blank in the grid is
        // supposed to read as a deliberate blank rather than as a hole, and
        // the initials inside it are what say so.
        final ratio = contrastRatio(
          hc.artworkPlaceholderMark,
          hc.artworkPlaceholder,
        );
        expect(
          ratio,
          greaterThanOrEqualTo(3),
          reason:
              'the placeholder mark on the $name ground measures '
              '${ratio.toStringAsFixed(2)}:1',
        );
      });

      test('every separation is wider than the one it replaces', () {
        // Stated as a comparison rather than as absolute figures so that a
        // future change to either palette cannot quietly close the gap. The
        // one slot excluded is `textPrimary`, which goes from 18.01:1 to
        // 17.64:1 on the light ground because the ink went to a true black
        // while the canvas darkened to buy `divider` its 4.50:1 — a third of a
        // point at the top of an eighteen-point ratio, spent on something
        // visible.
        for (final (slot, hcColour, plainColour) in [
          ('textSecondary', hc.textSecondary, plain.textSecondary),
          ('textDisabled', hc.textDisabled, plain.textDisabled),
          ('positive', hc.positive, plain.positive),
          ('caution', hc.caution, plain.caution),
          ('negative', hc.negative, plain.negative),
        ]) {
          expect(
            contrastRatio(hcColour, hc.canvas),
            greaterThan(contrastRatio(plainColour, plain.canvas)),
            reason: '$slot did not gain contrast on the $name ground',
          );
        }

        for (final (slot, hcColour, plainColour) in [
          ('divider', hc.divider, plain.divider),
          ('dividerStrong', hc.dividerStrong, plain.dividerStrong),
        ]) {
          expect(
            contrastRatio(hcColour, hc.surface),
            greaterThan(contrastRatio(plainColour, plain.surface)),
            reason: '$slot did not gain contrast on the $name ground',
          );
        }
      });

      test('the accent answers with the rest of the type', () {
        // The accent is the current row's title, the progress line and the
        // equaliser glyph — it is type as often as it is a mark. Leaving it at
        // the 4.6:1 floor while `textSecondary` climbed to 14:1 around it would
        // produce a page where the one colour meaning "this is the live thing"
        // is the hardest thing on it to see.
        //
        // The whole wheel, because the accent comes off album artwork and the
        // question "which colours must this survive" has no shorter answer.
        for (var hue = 0; hue < 360; hue += 5) {
          for (final saturation in const [0.2, 0.5, 0.85, 1.0]) {
            final seed = HSLColor.fromAHSL(
              1,
              hue.toDouble(),
              saturation,
              0.5,
            ).toColor();
            final accent = AccentPalette.from(seed, ground: hc);
            final ratio = contrastRatio(accent.base, hc.canvas);
            expect(
              ratio,
              greaterThanOrEqualTo(7),
              reason:
                  'accent ${accent.base} from $seed measures '
                  '${ratio.toStringAsFixed(2)}:1 on the reinforced $name canvas',
            );
          }
        }
      });

      test('and it is still the record\'s own hue', () {
        // The reinforced floor costs vividness and is allowed to. What it is
        // not allowed to cost is identity: a walk that cleared 7:1 by drifting
        // red towards orange would pass every check above and still have
        // stopped following the music.
        for (var hue = 0; hue < 360; hue += 5) {
          final source = HSLColor.fromAHSL(1, hue.toDouble(), 0.85, 0.5);
          final result = HSLColor.fromColor(
            AccentPalette.from(source.toColor(), ground: hc).base,
          );
          final delta = (source.hue - result.hue).abs() % 360;
          expect(
            delta > 180 ? 360 - delta : delta,
            lessThan(2),
            reason: 'hue ${source.hue} came back as ${result.hue}',
          );
        }
      });

      test('it is a different ground, not the same one relabelled', () {
        // `GroundPalette` is compared by value and `AppTheme` rebuilds when it
        // changes, so a `highContrast` flag left out of `operator ==` would
        // make the two variants of a brightness equal — and the theme rebuild
        // that fires when somebody flips the system setting would be skipped
        // as a no-op.
        expect(hc, isNot(plain));
        expect(hc.highContrast, isTrue);
        expect(plain.highContrast, isFalse);
        expect(hc.brightness, plain.brightness);
      });
    });
  }

  group('GroundPalette.of', () {
    test('routes to all four grounds', () {
      expect(GroundPalette.of(Brightness.dark), GroundPalette.dark);
      expect(GroundPalette.of(Brightness.light), GroundPalette.light);
      expect(
        GroundPalette.of(Brightness.dark, highContrast: true),
        GroundPalette.darkHighContrast,
      );
      expect(
        GroundPalette.of(Brightness.light, highContrast: true),
        GroundPalette.lightHighContrast,
      );
    });

    test('the dozen call sites that never heard of this are untouched', () {
      // The parameter is defaulted rather than required precisely so that
      // every existing caller — the Fluent theme, the poster register, the
      // component gallery — keeps meaning what it meant.
      expect(GroundPalette.of(Brightness.dark).highContrast, isFalse);
      expect(GroundPalette.of(Brightness.light).highContrast, isFalse);
    });
  });

  group('the switch actually gets thrown', () {
    /// Pumps [ReinforcedGround] under a theme and a `MediaQuery` that either
    /// does or does not ask for high contrast, and hands back a context from
    /// inside it — the only place the question can be asked.
    Future<BuildContext> pump(
      WidgetTester tester, {
      required ThemeData theme,
      required bool highContrast,
      Color? seed,
    }) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: highContrast),
              child: ReinforcedGround(
                seed: seed,
                child: Builder(
                  builder: (context) {
                    captured = context;
                    return const SizedBox();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      // The swap cross-fades rather than cutting, so the first frame is still
      // the old ground. Settle, or this reads the theme it was supposed to
      // replace and passes for the wrong reason.
      await tester.pumpAndSettle();
      return captured;
    }

    testWidgets('a system asking for high contrast gets the reinforced dark', (
      tester,
    ) async {
      final context = await pump(
        tester,
        theme: AppTheme.dark(),
        highContrast: true,
      );

      final music = context.music;
      expect(music.canvas, GroundPalette.darkHighContrast.canvas);
      expect(music.textSecondary, GroundPalette.darkHighContrast.textSecondary);
      expect(music.divider, GroundPalette.darkHighContrast.divider);

      // And genuinely the other one rather than a coincidence of two slots.
      expect(music.canvas, isNot(AppColors.canvas));
      expect(music.divider, isNot(AppColors.divider));

      // The Material half has to come along, or every stock control the
      // product has not restyled stays on the un-reinforced values.
      expect(
        Theme.of(context).scaffoldBackgroundColor,
        GroundPalette.darkHighContrast.canvas,
      );
      expect(
        Theme.of(context).colorScheme.onSurface,
        GroundPalette.darkHighContrast.textPrimary,
      );
    });

    testWidgets('and the reinforced light when the lights are on', (
      tester,
    ) async {
      // Brightness is read from the theme above rather than from an argument,
      // which is what keeps this honest under `ThemeMode.system`. A version
      // that assumed dark would put a near-black page in front of somebody
      // whose machine has been set to light all along.
      final context = await pump(
        tester,
        theme: AppTheme.light(),
        highContrast: true,
      );

      expect(context.music.canvas, GroundPalette.lightHighContrast.canvas);
      expect(
        context.music.textPrimary,
        GroundPalette.lightHighContrast.textPrimary,
      );
      expect(Theme.of(context).brightness, Brightness.light);
    });

    testWidgets('and nothing at all when the system has not asked', (
      tester,
    ) async {
      // The other half, and the one that matters more: this widget sits above
      // every screen in the product, so a version that reinforced
      // unconditionally would ship high contrast to everybody.
      final context = await pump(
        tester,
        theme: AppTheme.dark(),
        highContrast: false,
      );

      expect(context.music.canvas, AppColors.canvas);
      expect(context.music.textSecondary, AppColors.textSecondary);
      expect(context.music.divider, AppColors.divider);
    });

    testWidgets('the record it is playing still comes through', (tester) async {
      // The seed is normalised a third time here, against the reinforced
      // ground, and that is the point rather than an accident: the floor moves
      // from 4.6:1 to 7:1, so the same record genuinely has to produce a
      // different colour. A regression that passed the un-reinforced accent
      // through would leave the one thing on the page meaning "live" sitting
      // below the bar everything around it just cleared.
      const crimson = Color(0xFFE5484D);
      final context = await pump(
        tester,
        theme: AppTheme.dark(
          accent: AccentPalette.from(crimson, ground: GroundPalette.dark),
        ),
        highContrast: true,
        seed: crimson,
      );

      final accent = context.music.accent;
      expect(
        accent,
        AccentPalette.from(
          crimson,
          ground: GroundPalette.darkHighContrast,
        ).base,
      );
      expect(
        accent,
        isNot(AccentPalette.from(crimson, ground: GroundPalette.dark).base),
      );
      expect(
        contrastRatio(accent, GroundPalette.darkHighContrast.canvas),
        greaterThanOrEqualTo(7),
      );
    });

    testWidgets('nothing playing is still the brand, walked further', (
      tester,
    ) async {
      final context = await pump(
        tester,
        theme: AppTheme.dark(),
        highContrast: true,
      );

      final signal = AccentPalette.signalFor(GroundPalette.darkHighContrast);
      expect(context.music.accent, signal.base);
      // Signal Blue measures 4.61:1 on the shipped canvas — it was chosen to
      // sit a hundredth over the old line — so it cannot survive the new one
      // unchanged, and the brand gives up lightness rather than hue.
      expect(signal.base, isNot(AppColors.accent));
      expect(
        contrastRatio(signal.base, GroundPalette.darkHighContrast.canvas),
        greaterThanOrEqualTo(7),
      );
      // The fill is a fact about the brand rather than about the page, so it
      // does not move.
      expect(signal.field, AppColors.accent);
    });
  });

  group('the poster answers the switch too', () {
    /// Pumps a [PosterField] under a `MediaQuery` and hands back the palette it
    /// actually resolved, read from inside the field where `PosterSurface` can
    /// be found.
    Future<PosterPalette> pumpPoster(
      WidgetTester tester, {
      required bool highContrast,
      String seed = 'a record with a colour',
    }) async {
      late PosterPalette resolved;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: highContrast),
              child: PosterField(
                // No artwork, so the colour is the deterministic hash of the
                // seed — a real field, and the same one both times, which is
                // what makes the two runs comparable.
                seed: seed,
                child: Builder(
                  builder: (context) {
                    resolved = PosterSurface.maybeOf(context)!;
                    return const SizedBox();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return resolved;
    }

    testWidgets('a record page reaches 7:1 when the system asks', (
      tester,
    ) async {
      // This is the gap the poster shipped with. `AccentPalette` has moved its
      // floor from 4.6 to 7 for as long as the light ground has existed, and
      // `PosterPalette` held one constant — so the album page, the artist page
      // and Now Playing were the only surfaces in the product that ignored the
      // setting, and nothing in this suite noticed.
      final poster = await pumpPoster(tester, highContrast: true);

      expect(poster.highContrast, isTrue);
      expect(contrastRatio(poster.ink, poster.field), greaterThanOrEqualTo(7));
      expect(
        contrastRatio(poster.inkSoft, poster.field),
        greaterThanOrEqualTo(7),
      );
    });

    testWidgets('and stays at the ordinary floor when it does not', (
      tester,
    ) async {
      final poster = await pumpPoster(tester, highContrast: false);

      expect(poster.highContrast, isFalse);
      expect(
        contrastRatio(poster.ink, poster.field),
        greaterThanOrEqualTo(4.6),
      );
    });

    testWidgets('the reinforced field is a different colour', (tester) async {
      // Over a handful of records rather than one, because a field that
      // already clears 7:1 is *supposed* to stay where it is — the walk stops
      // as soon as it is legible. Asserting movement on a single seed would
      // fail whenever that seed happened to be a dark one, which is the test
      // being flaky rather than the code being wrong.
      final seeds = [
        'a record with a colour',
        'another record',
        'third',
        'fourth',
        'fifth',
      ];

      var moved = 0;
      for (final seed in seeds) {
        final plain = await pumpPoster(tester, highContrast: false, seed: seed);
        final reinforced = await pumpPoster(
          tester,
          highContrast: true,
          seed: seed,
        );
        // Whatever else is true, the reinforced one must clear the high floor.
        expect(
          contrastRatio(reinforced.ink, reinforced.field),
          greaterThanOrEqualTo(7),
          reason: seed,
        );
        if (reinforced.field != plain.field) moved++;
      }

      expect(
        moved,
        greaterThan(0),
        reason:
            'the flag reaches the palette but changes no colour, which '
            'is what a build that threaded it nowhere would also do',
      );
    });
  });
}
