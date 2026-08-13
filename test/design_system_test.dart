import 'dart:math' as math;

import 'package:flutter/material.dart';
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
          reason: '${entry.key} asks for ${entry.value.fontWeight}, '
              'which is not a bundled weight',
        );
      }
    });

    test('the hero scales down rather than overflowing a small phone', () {
      expect(AppType.heroFor(320).fontSize!,
          lessThan(AppType.heroFor(800).fontSize!));
      expect(AppType.heroFor(1400).fontSize!,
          greaterThan(AppType.heroFor(800).fontSize!));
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
    testWidgets('uppercase happens in the component, not at the call site',
        (tester) async {
      await tester.pumpWidget(
        host(const UtilityLabel('Recently added', trailing: '12')),
      );
      final widget = tester.widget<Text>(find.byType(Text));
      expect(widget.textSpan!.toPlainText(), contains('RECENTLY ADDED'));
      expect(widget.textSpan!.toPlainText(), contains('12'));
    });
  });

  group('quality badges stay out of the way', () {
    testWidgets('an unknown spec collapses instead of drawing an empty outline',
        (tester) async {
      await tester.pumpWidget(host(const QualityBadge(AudioSpec.unknown)));
      expect(find.byType(Container), findsNothing);
    });

    testWidgets('lossless says so in words, not only in colour', (tester) async {
      await tester.pumpWidget(
        host(const QualityBadge(
          AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
        )),
      );
      expect(find.text('HI-RES'), findsOneWidget);
    });

    testWidgets('the full detail line is uppercase and slash-separated',
        (tester) async {
      await tester.pumpWidget(
        host(const QualityBadge(
          AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
          detail: QualityDetail.full,
        )),
      );
      expect(find.text('FLAC / 24-BIT / 96 KHZ'), findsOneWidget);
    });
  });

  group('the current track is marked twice', () {
    testWidgets('accent type and an equaliser glyph, not colour alone',
        (tester) async {
      await tester.pumpWidget(
        host(MusicTrackRow(
          track: track(),
          isCurrent: true,
          isPlaying: true,
          onTap: () {},
        )),
      );

      // The second mark: a glyph, which survives being unable to tell the
      // accent from the surrounding text.
      expect(find.byType(EqualizerGlyph), findsOneWidget);

      // The first mark: the title takes the now-playing colour.
      final title = tester.widget<Text>(find.text('Squabble Up'));
      expect(title.style!.color, MusicTheme.dark.nowPlaying);
    });

    testWidgets('a row that is not current carries neither mark',
        (tester) async {
      await tester.pumpWidget(
        host(MusicTrackRow(track: track(), onTap: () {})),
      );
      expect(find.byType(EqualizerGlyph), findsNothing);
      final title = tester.widget<Text>(find.text('Squabble Up'));
      expect(title.style!.color, AppColors.textPrimary);
    });

    testWidgets('an album list drops the artwork but keeps the number',
        (tester) async {
      await tester.pumpWidget(
        host(MusicTrackRow(
          track: track(),
          showArtwork: false,
          index: 3,
          onTap: () {},
        )),
      );
      expect(find.byType(MusicArtwork), findsNothing);
      expect(find.text('3'), findsOneWidget);
    });
  });

  group('artwork', () {
    testWidgets('a missing cover gets initials rather than a generic glyph',
        (tester) async {
      await tester.pumpWidget(
        host(const MusicArtwork(
          size: 80,
          shape: ArtworkShape.album,
          label: 'To Pimp A Butterfly',
        )),
      );
      expect(find.text('TP'), findsOneWidget);
    });

    testWidgets('a label with no Latin letters falls back to a glyph',
        (tester) async {
      await tester.pumpWidget(
        host(const MusicArtwork(
          size: 80,
          shape: ArtworkShape.album,
          label: '君の名は',
        )),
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
    testWidgets('the headline is stacked and shouted, the message is not',
        (tester) async {
      await tester.pumpWidget(
        host(const EmptyState(
          headline: 'Nothing\nhere yet.',
          message: 'Add music on your PC and it will appear here.',
        )),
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
        final ratio = _contrast(poster.ink, poster.field);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason: 'hue $hue produced ${ratio.toStringAsFixed(2)}:1 — '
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

    testWidgets('a poster hands its ink to plain text inside it',
        (tester) async {
      await tester.pumpWidget(
        host(
          const PosterField(
            fallback: PosterPalette(
              field: Color(0xFFF2D024),
              ink: Color(0xFF0A0A0A),
              inkSoft: Color(0xAA0A0A0A),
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
    testWidgets('every duration collapses when animations are disabled',
        (tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Builder(builder: (context) {
              captured = context;
              return const SizedBox();
            }),
          ),
        ),
      );
      expect(AppMotion.of(captured, AppMotion.standard), Duration.zero);
      expect(AppMotion.of(captured, AppMotion.expressive), Duration.zero);
    });
  });

  group('the accent is legible where it is used as text', () {
    test('Signal Blue clears AA against the canvas', () {
      // Signal Blue is used as *text* on the current row and on active
      // navigation, so it has to clear 4.5:1 rather than the 3:1 that would be
      // enough for a control.
      final ratio = _contrast(AppColors.accent, AppColors.canvas);
      expect(ratio, greaterThanOrEqualTo(4.5));
    });

    test('secondary text clears AA and disabled text clears large-text AA', () {
      expect(_contrast(AppColors.textSecondary, AppColors.canvas),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(AppColors.textDisabled, AppColors.canvas),
          greaterThanOrEqualTo(3.0));
    });
  });
}

/// WCAG relative-luminance contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

double _luminance(Color color) {
  double channel(double value) {
    return value <= 0.03928
        ? value / 12.92
        : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  }

  final r = channel(color.r);
  final g = channel(color.g);
  final b = channel(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
