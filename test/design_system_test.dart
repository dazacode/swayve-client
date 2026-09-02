import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/design/design.dart';

/// Guards on the design language itself.
///
/// A design system is only a system if its rules keep holding after the tenth
/// screen has been written against it. These are the rules that are cheap to
/// break by accident and expensive to notice by eye — a shape that stops
/// meaning what it meant, a status that starts relying on colour alone, a
/// current track that is only marked once.
void main() {
  Widget host(Widget child, {Size size = const Size(400, 800)}) {
    return MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(body: child),
      ),
    );
  }

  Track track({
    String title = 'Squabble Up',
    String artist = 'Kendrick Lamar',
    String album = 'GNX',
  }) {
    final now = DateTime(2026, 1, 1);
    return Track(
      id: title,
      hash: 'h',
      title: title,
      artist: artist,
      albumArtist: artist,
      album: album,
      duration: const Duration(minutes: 2),
      format: 'flac',
      fileSize: 1000,
      dateAdded: now,
      lastModified: now,
    );
  }

  group('shape carries meaning', () {
    test('an album is square, an artist is a circle', () {
      // The album radius is proportional and capped, so a row thumbnail and a
      // hero cover read as the same treatment rather than the same number.
      final smallAlbum = ArtworkShape.album.radius(44).topLeft.x;
      final largeAlbum = ArtworkShape.album.radius(320).topLeft.x;
      expect(smallAlbum, lessThan(largeAlbum));
      expect(largeAlbum, lessThanOrEqualTo(6.0));

      // An artist is a true circle at every size.
      expect(ArtworkShape.artist.radius(44).topLeft.x, 22.0);
      expect(ArtworkShape.artist.radius(320).topLeft.x, 160.0);

      // A collection sits between the two.
      expect(
        ArtworkShape.collection.radius(160).topLeft.x,
        greaterThan(ArtworkShape.album.radius(160).topLeft.x),
      );
    });
  });

  group('typography', () {
    test('only weights that exist as files are asked for', () {
      // Geist ships 400/500/600/700/900. Anything else gets synthesised by the
      // engine, which smears at display sizes.
      // Not a const set: FontWeight has no primitive equality, so the compiler
      // refuses to build one.
      final shipped = <FontWeight>{
        FontWeight.w400,
        FontWeight.w500,
        FontWeight.w600,
        FontWeight.w700,
        FontWeight.w900,
      };
      final styles = <String, TextStyle>{
        'hero': AppType.hero,
        'display': AppType.display,
        'heading': AppType.heading,
        'section': AppType.section,
        'title': AppType.title,
        'body': AppType.body,
        'metadata': AppType.metadata,
        'caption': AppType.caption,
        'utility': AppType.utility,
        'mono': AppType.mono,
        'monoSmall': AppType.monoSmall,
      };
      for (final entry in styles.entries) {
        expect(
          shipped.contains(entry.value.fontWeight),
          isTrue,
          reason:
              '${entry.key} asks for ${entry.value.fontWeight}, '
              'which is not a bundled weight',
        );
      }
    });

    test('the hero scales down rather than overflowing a small phone', () {
      expect(
        AppType.heroFor(320).fontSize!,
        lessThan(AppType.heroFor(800).fontSize!),
      );
      expect(
        AppType.heroFor(1400).fontSize!,
        greaterThan(AppType.heroFor(800).fontSize!),
      );
    });

    testWidgets('the bundled face reaches the widget tree', (tester) async {
      await tester.pumpWidget(host(const Text('GNX', style: AppType.display)));
      final text = tester.widget<Text>(find.text('GNX'));
      expect(text.style!.fontFamily, 'Geist');
      // Latin-only face; CJK has to fall through to the platform.
      expect(text.style!.fontFamilyFallback, isNotEmpty);
    });
  });

  group('utility labels', () {
    testWidgets('uppercase happens in the component, not at the call site', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(const UtilityLabel('Recently added', trailing: '12')),
      );
      final widget = tester.widget<Text>(find.byType(Text));
      expect(widget.textSpan!.toPlainText(), contains('RECENTLY ADDED'));
      expect(widget.textSpan!.toPlainText(), contains('12'));
    });
  });

  group('quality badges stay out of the way', () {
    testWidgets(
      'an unknown spec collapses instead of drawing an empty outline',
      (tester) async {
        await tester.pumpWidget(host(const QualityBadge(AudioSpec.unknown)));
        expect(find.byType(Container), findsNothing);
      },
    );

    testWidgets('lossless says so in words, not only in colour', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const QualityBadge(
            AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
          ),
        ),
      );
      expect(find.text('HI-RES'), findsOneWidget);
    });

    testWidgets('the full detail line is uppercase and slash-separated', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const QualityBadge(
            AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
            detail: QualityDetail.full,
          ),
        ),
      );
      expect(find.text('FLAC / 24-BIT / 96 KHZ'), findsOneWidget);
    });
  });

  group('the current track is marked twice', () {
    testWidgets('accent type and an equaliser glyph, not colour alone', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          MusicTrackRow(
            track: track(),
            isCurrent: true,
            isPlaying: true,
            onTap: () {},
          ),
        ),
      );

      // The second mark: a glyph, which survives being unable to tell the
      // accent from the surrounding text.
      expect(find.byType(EqualizerGlyph), findsOneWidget);

      // The first mark: the title takes the now-playing colour.
      final title = tester.widget<Text>(find.text('Squabble Up'));
      expect(title.style!.color, MusicTheme.dark.nowPlaying);
    });

    testWidgets('a row that is not current carries neither mark', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(MusicTrackRow(track: track(), onTap: () {})),
      );
      expect(find.byType(EqualizerGlyph), findsNothing);
      final title = tester.widget<Text>(find.text('Squabble Up'));
      expect(title.style!.color, AppColors.textPrimary);
    });

    testWidgets('an album list drops the artwork but keeps the number', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          MusicTrackRow(
            track: track(),
            showArtwork: false,
            index: 3,
            onTap: () {},
          ),
        ),
      );
      expect(find.byType(MusicArtwork), findsNothing);
      expect(find.text('3'), findsOneWidget);
    });
  });

  group('artwork', () {
    testWidgets('a missing cover gets initials rather than a generic glyph', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const MusicArtwork(
            size: 80,
            shape: ArtworkShape.album,
            label: 'To Pimp A Butterfly',
          ),
        ),
      );
      expect(find.text('TP'), findsOneWidget);
    });

    testWidgets('a label with no Latin letters falls back to a glyph', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const MusicArtwork(
            size: 80,
            shape: ArtworkShape.album,
            label: '君の名は',
          ),
        ),
      );
      expect(find.byType(Icon), findsOneWidget);
    });
  });

  group('shelves reserve the height they actually paint', () {
    // A shelf has to declare its height before its children are laid out, so
    // the label block is computed rather than measured. Getting that arithmetic
    // fractionally wrong is invisible in code review and extremely visible on
    // screen: the first build of this system reserved 17.55pt for a line the
    // painter drew at 18, and every tile in every shelf wore a yellow-and-black
    // overflow stripe.
    for (final scale in <double>[1.0, 1.15, 1.3]) {
      testWidgets('no overflow at text scale $scale', (tester) async {
        final album = Album(
          key: 'gnx',
          name: 'An Album Title Long Enough To Need Its Ellipsis',
          artist: 'Kendrick Lamar',
          tracks: [track()],
        );

        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(900, 600),
              textScaler: TextScaler.linear(scale),
            ),
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                body: MediaShelf(
                  itemCount: 4,
                  itemBuilder: (context, index, width) =>
                      AlbumTile(album: album, onTap: () {}, width: width),
                ),
              ),
            ),
          ),
        );

        // A RenderFlex overflow surfaces as a thrown exception in tests.
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('empty states speak in type', () {
    testWidgets('the headline is stacked and shouted, the message is not', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const EmptyState(
            headline: 'Nothing\nhere yet.',
            message: 'Add music on your PC and it will appear here.',
          ),
        ),
      );
      expect(find.text('NOTHING\nHERE YET.'), findsOneWidget);
      expect(
        find.text('Add music on your PC and it will appear here.'),
        findsOneWidget,
      );
    });
  });

  group('poster fields stay readable', () {
    // The whole point of a poster field is that the background is a strong
    // colour rather than a safe dark one, which puts the legibility of every
    // word on the screen on one decision: black ink or white. This is the test
    // that decision has to pass.
    test('ink clears AA on a field taken from any hue', () {
      for (var hue = 0; hue < 360; hue += 10) {
        final tint = HSLColor.fromAHSL(1, hue.toDouble(), 0.5, 0.3).toColor();
        final poster = PosterPalette.fromTint(tint);
        final ratio = contrastRatio(poster.ink, poster.field);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason:
              'hue $hue produced ${ratio.toStringAsFixed(2)}:1 — '
              'a field its own ink cannot be read on',
        );
      }
    });

    test('a yellow sleeve takes black ink, a blue one takes white', () {
      // The case a lightness threshold gets wrong: saturated yellow sits at
      // moderate HSL lightness while being one of the brightest colours there
      // is, and a naive test happily puts white on it.
      final yellow = PosterPalette.fromTint(
        HSLColor.fromAHSL(1, 55, 0.6, 0.3).toColor(),
      );
      expect(yellow.ink.computeLuminance(), lessThan(0.2));

      final blue = PosterPalette.fromTint(
        HSLColor.fromAHSL(1, 235, 0.6, 0.3).toColor(),
      );
      expect(blue.ink.computeLuminance(), greaterThan(0.8));
    });

    test('a monochrome sleeve gets graphite, not an invented hue', () {
      // The extractor answers hue 240 at 5% saturation for a greyscale cover.
      // Enlarging that would put fake blue behind a black-and-white record.
      final poster = PosterPalette.fromTint(
        HSLColor.fromAHSL(1, 240, 0.05, 0.3).toColor(),
      );
      expect(poster, PosterPalette.neutral);
    });

    test('no artwork is neutral rather than a guess', () {
      expect(PosterPalette.fromTint(null), PosterPalette.neutral);
    });

    testWidgets('a poster hands its ink to plain text inside it', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const PosterField(
            fallback: PosterPalette(
              field: Color(0xFFF2D024),
              ink: Color(0xFF0A0A0A),
              inkSoft: Color(0xAA0A0A0A),
              inkFaint: Color(0x770A0A0A),
            ),
            child: Text('Go Ghost'),
          ),
        ),
      );
      await tester.pump();

      final text = tester.widget<Text>(find.text('Go Ghost'));
      final resolved = DefaultTextStyle.of(
        tester.element(find.text('Go Ghost')),
      ).style.merge(text.style);
      expect(resolved.color, const Color(0xFF0A0A0A));
    });
  });

  group('motion is reducible', () {
    testWidgets('every duration collapses when animations are disabled', (
      tester,
    ) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(AppMotion.of(captured, AppMotion.standard), Duration.zero);
      expect(AppMotion.of(captured, AppMotion.expressive), Duration.zero);
    });
  });

  group('the accent is legible where it is used as text', () {
    test('Signal Blue clears AA against the canvas', () {
      // Still worth asserting now that the accent is usually the record's
      // colour rather than this one. Signal Blue is what the interface wears
      // with nothing playing, on a monochrome sleeve, and for anybody who has
      // turned the artwork accent off — so it is a colour that ships, not a
      // constant nobody sees. Every *other* accent the product can wear is
      // swept by `accent_palette_test.dart`, which holds the same 4.5:1 floor
      // for the same reason: the accent is set as text on the current row and
      // on active navigation, not merely as a control.
      final ratio = contrastRatio(AppColors.accent, AppColors.canvas);
      expect(ratio, greaterThanOrEqualTo(4.5));
    });

    test('secondary text clears AA and disabled text clears large-text AA', () {
      expect(
        contrastRatio(AppColors.textSecondary, AppColors.canvas),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(AppColors.textDisabled, AppColors.canvas),
        greaterThanOrEqualTo(3.0),
      );
    });
  });

  group('both grounds are legible, not just the one we designed on', () {
    // The dark ground has been measured since the first commit. The light one
    // is new, and the failure it invites is specific: a light palette assembled
    // by eye lands two or three points of contrast below its dark twin
    // everywhere at once, and because every individual grey "looks fine" nobody
    // can say afterwards which value did it. These are the same assertions the
    // dark ground has always carried, applied to both.
    for (final ground in const <GroundPalette>[
      GroundPalette.dark,
      GroundPalette.light,
    ]) {
      final name = ground.brightness == Brightness.dark ? 'dark' : 'light';

      test('$name: text clears its threshold on the canvas', () {
        expect(
          contrastRatio(ground.textPrimary, ground.canvas),
          greaterThanOrEqualTo(7.0),
        );
        expect(
          contrastRatio(ground.textSecondary, ground.canvas),
          greaterThanOrEqualTo(4.5),
        );
        // Large-text AA. Deliberately not used for anything that has to be
        // read, and deliberately still held to a floor: "de-emphasised" is not
        // a licence to be invisible.
        expect(
          contrastRatio(ground.textDisabled, ground.canvas),
          greaterThanOrEqualTo(3.0),
        );
      });

      test('$name: status says its piece in colour as well as in words', () {
        // Status is never colour alone — every one of these travels with a
        // word — but the word is set *in* the colour, so an unreadable status
        // colour is an unreadable status. This is the assertion that forced the
        // light ground to darken all three: `#3ECF7E` measures 9.89:1 on black
        // and 1.83:1 on `#F4F4F5`.
        for (final entry in {
          'positive': ground.positive,
          'caution': ground.caution,
          'negative': ground.negative,
        }.entries) {
          final ratio = contrastRatio(entry.value, ground.canvas);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '$name ${entry.key} ${entry.value} measures '
                '${ratio.toStringAsFixed(2)}:1 on the canvas',
          );
        }
      });

      test('$name: every surface in the ramp is distinguishable from its '
          'neighbours', () {
        // The ramp is the only thing separating a panel from the page — this
        // design uses no shadow and, on most surfaces, no outline. Two slots
        // that collapse to the same value do not throw and do not fail any
        // colour test; they produce a dialog with no edge.
        expect(ground.surface, isNot(ground.canvas));
        expect(ground.surfaceRaised, isNot(ground.surface));
        expect(ground.surfaceRaised, isNot(ground.canvas));

        // And the hairline has to be visible on all three of them, which is
        // the check that moved the light divider off its first value: at
        // `#E4E4E7` it measured 1.05:1 against `surfaceRaised`, so the rule
        // round a menu was gone.
        for (final entry in {
          'canvas': ground.canvas,
          'surface': ground.surface,
          'surfaceRaised': ground.surfaceRaised,
        }.entries) {
          final ratio = contrastRatio(ground.divider, entry.value);
          expect(
            ratio,
            greaterThanOrEqualTo(1.08),
            reason:
                '$name divider on ${entry.key} measures '
                '${ratio.toStringAsFixed(3)}:1 — a hairline nobody can see',
          );
        }
      });
    }

    test('the dark ground is byte-for-byte the palette that shipped', () {
      // The one hard requirement of this whole change. A light theme that also
      // quietly restyled the dark one would make every visual regression in it
      // impossible to attribute, and the dark build is what almost everybody is
      // looking at.
      const dark = GroundPalette.dark;
      expect(dark.canvas, AppColors.canvas);
      expect(dark.surface, AppColors.surface);
      expect(dark.surfaceRaised, AppColors.surfaceRaised);
      expect(dark.divider, AppColors.divider);
      expect(dark.dividerStrong, AppColors.dividerStrong);
      expect(dark.textPrimary, AppColors.textPrimary);
      expect(dark.textSecondary, AppColors.textSecondary);
      expect(dark.textDisabled, AppColors.textDisabled);
      expect(dark.hoverOverlay, AppColors.hoverOverlay);
      expect(dark.pressOverlay, AppColors.pressOverlay);
      expect(dark.artworkPlaceholder, AppColors.artworkPlaceholder);
      expect(dark.artworkPlaceholderMark, AppColors.artworkPlaceholderMark);
      expect(dark.scrim, AppColors.scrim);
      expect(dark.positive, AppColors.positive);
      expect(dark.caution, AppColors.caution);
      expect(dark.negative, AppColors.negative);
    });

    test('the two washes are the same wash with the ink flipped', () {
      // Not a formality. The instinct on meeting a light theme is to re-tune
      // the overlay alphas by eye, and the measurement says there is nothing to
      // tune: 5% white on `#090909` is a 1.110:1 step and 5% black on `#F4F4F5`
      // is 1.114:1. Asserting the alphas match is how that stays true.
      expect(
        GroundPalette.light.hoverOverlay.a,
        GroundPalette.dark.hoverOverlay.a,
      );
      expect(
        GroundPalette.light.pressOverlay.a,
        GroundPalette.dark.pressOverlay.a,
      );

      // And the ink genuinely is flipped, rather than the light ground having
      // inherited a white wash that does nothing on a white page.
      expect(
        relativeLuminance(GroundPalette.dark.hoverOverlay.withValues(alpha: 1)),
        greaterThan(0.9),
      );
      expect(
        relativeLuminance(
          GroundPalette.light.hoverOverlay.withValues(alpha: 1),
        ),
        lessThan(0.1),
      );
    });
  });

  group('type tokens describe type and nothing else', () {
    test('no style carries a colour', () {
      // The sweep that made a light theme possible turned on this: a
      // `const TextStyle` cannot hold two colours, and roughly a hundred and
      // eighty call sites were passing one of these to a `Text` as though it
      // could. Re-adding a `color:` to any of them would not fail to compile,
      // would not fail a widget test on the dark ground, and would paint
      // near-white type on a white page.
      final styles = <String, TextStyle>{
        'hero': AppType.hero,
        'display': AppType.display,
        'heading': AppType.heading,
        'section': AppType.section,
        'title': AppType.title,
        'body': AppType.body,
        'control': AppType.control,
        'metadata': AppType.metadata,
        'caption': AppType.caption,
        'utility': AppType.utility,
        'mono': AppType.mono,
        'monoSmall': AppType.monoSmall,
        'heroFor': AppType.heroFor(800),
        'displayFor': AppType.displayFor(800),
      };
      for (final entry in styles.entries) {
        expect(
          entry.value.color,
          isNull,
          reason:
              '${entry.key} has taken a colour back on, which pins it to '
              'one ground',
        );
      }
    });

    testWidgets('a plain Text still comes out the ground\'s own colour', (
      tester,
    ) async {
      // The other half of the same decision: colours were removed from the
      // tokens on the promise that the theme would put them back through
      // `DefaultTextStyle`. If that stopped being true the type would not be
      // uncoloured, it would be Flutter's debug red-on-yellow.
      for (final theme in [AppTheme.dark(), AppTheme.light()]) {
        final ground = GroundPalette.of(theme.brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(body: Text('GNX')),
          ),
        );
        // `MaterialApp` lerps a theme change, so the second pass through this
        // loop starts on the previous ground and travels. Settling is what
        // makes the assertion about the destination rather than about the
        // first frame of the cross-fade — and the fact that it is needed at
        // all is the ground riding on `MusicTheme.lerp` working as intended.
        await tester.pumpAndSettle();
        final resolved = DefaultTextStyle.of(
          tester.element(find.text('GNX')),
        ).style;
        expect(resolved.color, ground.textPrimary);
      }
    });
  });
}
