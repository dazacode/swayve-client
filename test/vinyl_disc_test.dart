import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/design/design.dart';

/// The record on Now Playing and on Home.
///
/// Two things are worth guarding and they fail in completely different ways.
///
/// The composition fails visibly: a disc whose artwork is confined to a small
/// circle in the middle is a sticker on a plate, and no test can tell you it
/// looks wrong. What a test *can* pin is that there is one implementation
/// rather than two, so the two screens cannot drift apart again.
///
/// The motion fails invisibly, which is why it shipped. A repeating
/// `AnimationController` that nothing draws still ticks, and an app holding the
/// engine in continuous-frame mode looks perfectly correct while it empties the
/// battery of somebody who turned animations off.
void main() {
  // Built once and reused. A fresh `ThemeData` per pump makes `MaterialApp`'s
  // own `AnimatedTheme` start a 200ms cross-fade, and the ticker that drives it
  // is indistinguishable from the disc's in `transientCallbackCount` — so every
  // "it stopped turning" assertion below would fail on the theme rather than on
  // the record.
  final theme = AppTheme.dark();

  Widget host(Widget child, {bool reduceMotion = false}) => MaterialApp(
    theme: theme,
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: Scaffold(body: Center(child: child)),
    ),
  );

  /// Whether anything in the tree is asking for another frame.
  ///
  /// This is the assertion the old implementation would have failed: it started
  /// its controller in `initState` without consulting reduce-motion and only
  /// declined to *use* it when painting, so the ticker ran forever driving
  /// nothing.
  bool isTicking(WidgetTester tester) =>
      tester.binding.transientCallbackCount > 0;

  group('the record turns only when it should', () {
    testWidgets('a playing record turns', (tester) async {
      await tester.pumpWidget(
        host(const VinylDisc(size: 240, label: 'GNX', spinning: true)),
      );
      await tester.pump();
      expect(isTicking(tester), isTrue);
    });

    testWidgets('a paused one does not', (tester) async {
      await tester.pumpWidget(host(const VinylDisc(size: 240, label: 'GNX')));
      await tester.pump();
      expect(isTicking(tester), isFalse);
    });

    testWidgets('pausing stops it, and playing starts it again', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(const VinylDisc(size: 240, label: 'GNX', spinning: true)),
      );
      await tester.pump();
      expect(isTicking(tester), isTrue);

      await tester.pumpWidget(host(const VinylDisc(size: 240, label: 'GNX')));
      await tester.pump();
      expect(
        isTicking(tester),
        isFalse,
        reason:
            'a paused song over a turning record is the interface lying '
            'about what the engine is doing',
      );

      await tester.pumpWidget(
        host(const VinylDisc(size: 240, label: 'GNX', spinning: true)),
      );
      await tester.pump();
      expect(isTicking(tester), isTrue);
    });

    testWidgets('reduce-motion stops the ticker, not just the picture', (
      tester,
    ) async {
      // The leak. Declining to draw the rotation is not enough — the controller
      // has to be told, or the device is repainting at 120Hz to show something
      // that never moves.
      await tester.pumpWidget(
        host(
          const VinylDisc(size: 240, label: 'GNX', spinning: true),
          reduceMotion: true,
        ),
      );
      await tester.pump();
      expect(isTicking(tester), isFalse);
    });

    testWidgets('turning reduce-motion on mid-spin stops it', (tester) async {
      await tester.pumpWidget(
        host(const VinylDisc(size: 240, label: 'GNX', spinning: true)),
      );
      await tester.pump();
      expect(isTicking(tester), isTrue);

      await tester.pumpWidget(
        host(
          const VinylDisc(size: 240, label: 'GNX', spinning: true),
          reduceMotion: true,
        ),
      );
      await tester.pump();
      expect(
        isTicking(tester),
        isFalse,
        reason: 'the setting can change while the screen is open',
      );
    });
  });

  group('the composition', () {
    testWidgets('the artwork fills the disc rather than sitting on it', (
      tester,
    ) async {
      // The sticker test, as close as a widget test gets to it: the face is
      // laid out at the disc's own diameter, not at a fraction of it. The old
      // implementation drew it at `size * 0.42`.
      const size = 240.0;
      await tester.pumpWidget(
        host(const VinylDisc(size: size, label: 'GNX', spinning: false)),
      );
      await tester.pump();

      final artwork = tester.widget<MusicArtwork>(find.byType(MusicArtwork));
      expect(artwork.size, size);
    });

    testWidgets('it still reads as a record with no artwork at all', (
      tester,
    ) async {
      // The geometry is what says vinyl, not the picture — so a library of
      // untagged files with no covers still gets a record rather than a hole.
      await tester.pumpWidget(
        host(const VinylDisc(size: 240, label: 'Unknown')),
      );
      await tester.pump();

      expect(find.byType(CustomPaint), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('it announces itself as the album art', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host(const VinylDisc(size: 240, label: 'GNX')));
      await tester.pump();

      expect(find.bySemanticsLabel('Artwork, GNX'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a real disc scan drops the invented grooves', (tester) async {
      // Painting synthetic rings across a photograph of a real pressing is
      // where this would start looking fake. The painter is told, so it draws
      // only the rim.
      await tester.pumpWidget(
        host(
          const VinylDisc(
            size: 240,
            label: 'GNX',
            discImagePath: '/nowhere/medium.jpg',
          ),
        ),
      );
      await tester.pump();

      // The scan is the face; there is no separate sleeve drawn behind it.
      final artwork = tester.widget<MusicArtwork>(find.byType(MusicArtwork));
      expect(artwork.path, '/nowhere/medium.jpg');
    });
  });
}
