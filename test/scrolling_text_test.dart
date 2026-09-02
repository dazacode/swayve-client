import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/design/design.dart';

/// What a caption too long for its column does about it.
///
/// The whole point of [ScrollingText] is that a title the reader cannot finish
/// is worse than a title that moves, so these guard the two halves of that
/// bargain: the words really do get the room to travel, and everything that
/// already fits is left exactly as it was. The second half is the one that is
/// easy to break by accident — a clip, a shader and a ticker on every row of an
/// ordinary library costs something for nothing.
///
/// Every glyph in the test font is a square of the font size, so the widths
/// below are exact rather than approximate: the long title is 49 characters at
/// 14 points, which is 686, in a column of 120.
void main() {
  const style = TextStyle(fontSize: 14, height: 1.3);
  const column = 120.0;
  const columnKey = Key('column');

  const long = 'A very long title indeed that will not fit at all';
  const short = 'Short';
  const overflow = 686.0 - column;

  // The cycle the widget builds for exactly this overflow, restated so that a
  // change to the timings has to be made deliberately in two places rather than
  // silently in one. 566 points at 34 a second is past the 14 second cap, so
  // the outward leg is the cap; the return is 0.62 of it.
  const restAtStart = 2200;
  const travel = 14000;
  const restAtEnd = 1400;
  const back = 8680;

  Widget host(Widget child, {bool reduceMotion = false}) {
    return MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(key: columnKey, width: column, child: child),
        ),
      ),
    );
  }

  /// How far the words have walked from where they started.
  double walked(WidgetTester tester) =>
      tester.getTopLeft(find.text(long)).dx -
      tester.getTopLeft(find.byKey(columnKey)).dx;

  group('a line that fits is left alone', () {
    testWidgets('no clip, no shader, no ticker', (tester) async {
      await tester.pumpWidget(host(const ScrollingText(short, style: style)));

      expect(find.byType(ShaderMask), findsNothing);
      expect(find.byType(OverflowBox), findsNothing);
      expect(
        tester.widget<Text>(find.text(short)).overflow,
        TextOverflow.ellipsis,
      );
      // Nothing is animating, so nothing has asked for another frame.
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('a line that does not fit walks', () {
    testWidgets('the words are given their full width', (tester) async {
      await tester.pumpWidget(host(const ScrollingText(long, style: style)));

      // The paragraph is laid out at its natural width inside a column a fifth
      // of that — which is precisely what this widget failed to do when the
      // inner box was a [SizedBox]: the constraint won, the text was clipped to
      // its own edge, and sliding it left revealed blank space where the rest
      // of the title should have been.
      expect(tester.getSize(find.text(long)).width, 686.0);
      expect(tester.widget<Text>(find.text(long)).overflow, TextOverflow.clip);
      // Faded at both edges, because on the return leg the words leave at the
      // left and a single trailing fade would look like a rendering fault.
      expect(find.byType(ShaderMask), findsOneWidget);
    });

    testWidgets('it rests at the start first', (tester) async {
      await tester.pumpWidget(host(const ScrollingText(long, style: style)));
      expect(walked(tester), 0);

      await tester.pump(const Duration(milliseconds: restAtStart - 200));
      expect(walked(tester), 0);
    });

    testWidgets('it walks far enough to show the end of the title', (
      tester,
    ) async {
      await tester.pumpWidget(host(const ScrollingText(long, style: style)));

      await tester.pump(
        const Duration(milliseconds: restAtStart + travel ~/ 2),
      );
      final midway = walked(tester);
      expect(midway, lessThan(0));
      expect(midway, greaterThan(-overflow));

      await tester.pump(const Duration(milliseconds: travel ~/ 2));
      // The last character of the title now sits against the right edge of the
      // column: the reader has been shown all of it.
      expect(walked(tester), closeTo(-overflow, 0.5));
      expect(
        tester.getTopRight(find.text(long)).dx,
        closeTo(tester.getTopRight(find.byKey(columnKey)).dx, 0.5),
      );
    });

    testWidgets('it comes back and rests at the start again', (tester) async {
      await tester.pumpWidget(host(const ScrollingText(long, style: style)));

      await tester.pump(
        const Duration(
          milliseconds: restAtStart + travel + restAtEnd + back ~/ 2,
        ),
      );
      final returning = walked(tester);
      expect(returning, greaterThan(-overflow));
      expect(returning, lessThan(0));

      await tester.pump(const Duration(milliseconds: back ~/ 2));
      // Not a ticker: the resting state of the screen is the front of the
      // title, so a glance at any moment is most likely to catch it.
      expect(walked(tester), closeTo(0, 0.5));
    });

    testWidgets('a long line is exactly as tall as a short one', (
      tester,
    ) async {
      await tester.pumpWidget(host(const ScrollingText(short, style: style)));
      final still = tester.getSize(find.byType(ScrollingText)).height;

      await tester.pumpWidget(host(const ScrollingText(long, style: style)));
      // A row that changes height by a fraction of a point when its title gets
      // long is a row that ripples the list it sits in.
      expect(tester.getSize(find.byType(ScrollingText)).height, still);
    });
  });

  group('movement can be declined', () {
    testWidgets('reduced motion falls back to the ellipsis it replaced', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(const ScrollingText(long, style: style), reduceMotion: true),
      );

      expect(find.byType(ShaderMask), findsNothing);
      expect(
        tester.widget<Text>(find.text(long)).overflow,
        TextOverflow.ellipsis,
      );
      expect(tester.getSize(find.text(long)).width, column);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('a caller can hold one line still', (tester) async {
      await tester.pumpWidget(
        host(const ScrollingText(long, style: style, active: false)),
      );

      expect(find.byType(ShaderMask), findsNothing);
      expect(
        tester.widget<Text>(find.text(long)).overflow,
        TextOverflow.ellipsis,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('a line held still and then let go walks', (tester) async {
      await tester.pumpWidget(
        host(const ScrollingText(long, style: style, active: false)),
      );
      expect(find.byType(ShaderMask), findsNothing);

      // The controller is built from layout rather than from the constructor,
      // so a line that was never measured has to start measuring itself the
      // moment it is allowed to move.
      await tester.pumpWidget(host(const ScrollingText(long, style: style)));
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(tester.getSize(find.text(long)).width, 686.0);
    });
  });

  group('tile captions', () {
    Widget tile({required bool scrolling}) {
      return MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 132,
              child: MediaTileLabel(
                title: 'A record with a name nobody could fit on a tile',
                subtitle: 'An artist with a name every bit as long as that',
                scrolling: scrolling,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('a shelf caption walks on both lines', (tester) async {
      await tester.pumpWidget(tile(scrolling: true));
      // The artist moves on the same terms as the record. Holding one still
      // under the other reads as one of the two lines being broken.
      expect(find.byType(ShaderMask), findsNWidgets(2));
    });

    testWidgets('a grid caption holds still', (tester) async {
      await tester.pumpWidget(tile(scrolling: false));
      // A shelf shows two and a half tiles at a time and a wall of them shows a
      // dozen, and a dozen sliding captions is an aquarium rather than a page.
      expect(find.byType(ShaderMask), findsNothing);
    });
  });

  group('a tile asks the thing it is standing in', () {
    final album = Album(
      key: 'k',
      name: 'A record with a name nobody could fit on a tile',
      artist: 'An artist with a name every bit as long as that',
      tracks: [
        Track(
          id: 't',
          hash: 'h',
          title: 'A song',
          artist: 'An artist with a name every bit as long as that',
          albumArtist: 'An artist with a name every bit as long as that',
          album: 'A record with a name nobody could fit on a tile',
          duration: const Duration(minutes: 3),
          format: 'flac',
          fileSize: 1000,
          dateAdded: DateTime(2026),
          lastModified: DateTime(2026),
        ),
      ],
    );

    Widget screen(Widget child) => MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(body: child),
    );

    testWidgets('a tile in a shelf walks', (tester) async {
      await tester.pumpWidget(
        screen(
          MediaShelf(
            itemCount: 1,
            itemBuilder: (context, index, width) =>
                AlbumTile(album: album, width: width, onTap: () {}),
          ),
        ),
      );

      expect(find.byType(ShaderMask), findsNWidgets(2));
    });

    testWidgets('a tile in a grid does not', (tester) async {
      // The bug this replaces: the tile decided from its own `width`, whose doc
      // says a shelf sets it and a grid leaves it null — but [EditorialGrid]
      // measures a column and passes that, so every tile on the albums screen
      // answered "shelf". A gridful of them then never stopped moving, which is
      // also why `pumpAndSettle` on that screen never returned.
      await tester.pumpWidget(
        screen(
          Center(
            child: SizedBox(
              width: 132,
              child: AlbumTile(album: album, width: 132, onTap: () {}),
            ),
          ),
        ),
      );

      expect(find.byType(ShaderMask), findsNothing);
      // And so a screen full of them can settle. This line is the regression
      // itself: against the previous rule it did not return.
      await tester.pumpAndSettle();
    });
  });
}
