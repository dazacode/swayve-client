import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/library/liked_songs_screen.dart';
import 'package:music_sync/features/library/track_list_view.dart';
import 'package:provider/provider.dart';

/// The interface over a like.
///
/// The data layer's own guarantees are tested next door, in
/// `liked_songs_test.dart`. These are the things only the interface can get
/// wrong: a heart that cannot be pressed, a heart that does not fill, a heart
/// that fills and then goes back to being hollow because the row was holding a
/// stale copy of the song, and a collection that lists the right songs in the
/// wrong order.
void main() {
  Track song(
    String id, {
    required String hash,
    required String title,
  }) {
    return Track(
      id: id,
      hash: hash,
      title: title,
      artist: 'Kendrick Lamar',
      albumArtist: 'Kendrick Lamar',
      album: 'GNX',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      sourcePath: '/music/$id.flac',
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );
  }

  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    player = PlayerController(library: library, database: db);
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  /// The app around a screen, minus everything a like does not touch. The role
  /// is the computer's, which is what leaves [MobileController] out: on the
  /// phone every row also carries a sync affordance, and none of these tests
  /// are about that.
  Widget host(Widget child, {Size size = const Size(900, 700)}) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.desktop),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: MediaQuery(
        data: MediaQueryData(size: size),
        child: MaterialApp(theme: AppTheme.dark(), home: child),
      ),
    );
  }

  group('the heart on a row', () {
    testWidgets('is drawn without a pointer, and fills on a tap',
        (tester) async {
      // Two regressions in one test.
      //
      // The first: a heart wired to `track.liked` rather than to the store.
      // Liking replaces the `Track` object inside the store's list without
      // replacing the list, so a row holding the object it was built with would
      // fill on the next unrelated rebuild rather than on the tap — which in
      // practice means when the next song starts.
      //
      // The second: an outline that only appeared under the pointer. That was
      // a deliberate choice once — a column of empty outlines down a long list
      // is furniture rather than information — and it lost to a plainer fact.
      // There is no hover on a phone, so on the device most of this app runs on
      // the control did not exist at all.
      db.upsertTrack(song('t1', hash: 'h1', title: 'Squabble Up'));
      library.reload();

      await tester.pumpWidget(
        host(Scaffold(body: TrackListView(tracks: library.tracks))),
      );

      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      // Nothing between the glyph and the screen: no opacity gate, so the
      // hollow heart is as visible as the filled one it turns into.
      expect(
        find.ancestor(
          of: find.byIcon(Icons.favorite_border_rounded),
          matching: find.byType(AnimatedOpacity),
        ),
        findsNothing,
      );

      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pumpAndSettle();

      // Through to the store, and back out to the glyph.
      expect(library.isLiked('t1'), isTrue);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsNothing);
    });

    testWidgets('a filled heart is drawn without hovering', (tester) async {
      // The entire point of the control. A liked song has to read as liked
      // while the pointer is somewhere else on the screen — or, on a phone,
      // while there is no pointer at all.
      db.upsertTrack(song('t1', hash: 'h1', title: 'Squabble Up'));
      library.reload();
      library.setLiked('t1', true);

      await tester.pumpWidget(
        host(Scaffold(body: TrackListView(tracks: library.tracks))),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byIcon(Icons.favorite_rounded),
          matching: find.byType(AnimatedOpacity),
        ),
        findsNothing,
      );
    });

    testWidgets('the heart announces its state and carries its own tap',
        (tester) async {
      // Two failures in one assertion, both invisible on screen. A
      // `Semantics(excludeSemantics: true)` drops the gesture detector below
      // it, so a heart without an `onTap` of its own is one a screen reader can
      // read and cannot press. And a toggle that says only "Like" leaves a
      // reader to work out from the word which state it is in.
      db.upsertTrack(song('t1', hash: 'h1', title: 'Squabble Up'));
      library.reload();
      library.setLiked('t1', true);

      await tester.pumpWidget(
        host(Scaffold(body: TrackListView(tracks: library.tracks))),
      );

      final heart = tester
          .widgetList<Semantics>(find.byType(Semantics))
          .where((node) => node.properties.label == 'Like')
          .single;
      expect(heart.properties.toggled, isTrue);
      expect(heart.properties.onTap, isNotNull);
    });
  });

  group('the liked collection', () {
    testWidgets('lists what was liked, most recent first', (tester) async {
      // Written straight to the overlay with explicit times rather than through
      // two calls to `setLiked`: a test that liked both songs in the same
      // millisecond would fall through to the alphabetical tie-break and pass
      // or fail on the titles it happened to choose.
      db.upsertTrack(song('t1', hash: 'h1', title: 'Wacced Out Murals'));
      db.upsertTrack(song('t2', hash: 'h2', title: 'Squabble Up'));
      db.upsertTrack(song('t3', hash: 'h3', title: 'Luther'));
      db.setLiked('h1', true, at: DateTime(2026, 1, 1));
      db.setLiked('h2', true, at: DateTime(2026, 2, 1));
      library.reload();

      await tester.pumpWidget(host(const LikedSongsScreen()));
      await tester.pumpAndSettle();

      expect(find.text('2 songs'), findsOneWidget);
      // The song that was never liked is not here.
      expect(find.text('Luther'), findsNothing);
      // Newest first, which is the only order anybody can predict: the
      // interesting end of this list is the end you just added to.
      expect(
        tester.getTopLeft(find.text('Squabble Up')).dy,
        lessThan(tester.getTopLeft(find.text('Wacced Out Murals')).dy),
      );
    });

    testWidgets('an empty collection says what would fill it', (tester) async {
      // Not hidden until it has something in it. A collection that only appears
      // once it has been used is one nobody discovers, so the empty page is a
      // page somebody will actually arrive at and it has to be worth arriving
      // at.
      db.upsertTrack(song('t1', hash: 'h1', title: 'Squabble Up'));
      library.reload();

      await tester.pumpWidget(host(const LikedSongsScreen()));
      await tester.pumpAndSettle();

      expect(find.text('NOTHING\nLIKED YET.'), findsOneWidget);
      expect(
        find.text(
          'Songs you heart are kept here, newest first. Press the heart on '
          'any song — in a list, or in the player — and it lands here.',
        ),
        findsOneWidget,
      );
      // And the way out. The page used to name the gesture and offer nothing,
      // which on a phone with no music yet is a description handed to somebody
      // who cannot act on it. The role is the computer's here, so the label is
      // the computer's.
      expect(find.text('Find my music'), findsOneWidget);
      // No song rows, and no play button over an empty queue.
      expect(find.text('Squabble Up'), findsNothing);
      expect(find.byType(PlayButton), findsNothing);
    });
  });
}
