import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/albums/albums_screen.dart';
import 'package:provider/provider.dart';

/// Liking a record, and liking a song without opening anything first.
///
/// An album has no like of its own to store — the database, the wire and
/// "Liked songs" are all about recordings — so liking one means liking its
/// songs. That makes two things easy to get wrong, and both are here:
///
/// * A part-liked album must not be clearable by one tap. Somebody who liked
///   four songs off a record over a month, then pressed the album's heart twice
///   out of curiosity, would otherwise lose all four.
/// * The album's heart has to answer from something that is still true after a
///   like. The `Track` objects inside an [Album] are the ones it was grouped
///   with, and their like state goes stale the moment anything is hearted —
///   regrouping the whole library on every tap being the cost this store exists
///   to avoid.
void main() {
  Track song(String id, {required String album, String? title}) => Track(
    id: id,
    hash: 'hash-$id',
    title: title ?? 'Song $id',
    artist: 'Kendrick Lamar',
    albumArtist: 'Kendrick Lamar',
    album: album,
    duration: const Duration(minutes: 3),
    format: 'flac',
    fileSize: 4096,
    sourcePath: '/music/$id.flac',
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  late AppDatabase db;
  late LibraryStore library;

  Album gnx() => library.albums.firstWhere((a) => a.name == 'GNX');

  setUp(() {
    db = AppDatabase.openInMemory();
    db.upsertTracks([
      song('a1', album: 'GNX', title: 'wacced out murals'),
      song('a2', album: 'GNX', title: 'squabble up'),
      song('a3', album: 'GNX', title: 'luther'),
      song('b1', album: 'DAMN.', title: 'DNA.'),
    ]);
    library = LibraryStore(db)..reload();
  });

  tearDown(() => db.dispose());

  group('how much of a record is liked', () {
    test('nothing, some, all', () {
      expect(library.albumLike(gnx()), LikeState.none);

      library.setLiked('a1', true);
      expect(library.albumLike(gnx()), LikeState.some);

      library
        ..setLiked('a2', true)
        ..setLiked('a3', true);
      expect(library.albumLike(gnx()), LikeState.all);
    });

    test('answers from hashes, not from the objects the album is holding', () {
      // The staleness this guards. `setLiked` replaces entries in the track
      // list without regrouping, so the `Track` objects inside `gnx()` are the
      // ones it was built with and still say `liked == false`. Reading the
      // album's like off them would leave the heart hollow over a record that
      // had just been liked, until something unrelated reloaded the library.
      final before = gnx();
      library.setAlbumLiked('kendrick lamar gnx', true);

      expect(
        before.tracks.every((t) => t.liked),
        isFalse,
        reason: 'the fixture is only meaningful while the objects are stale',
      );
      expect(library.albumLike(before), LikeState.all);
    });

    test('an empty run of songs is not liked', () {
      expect(library.likeStateOf(const []), LikeState.none);
    });
  });

  group('liking a record', () {
    test('likes every song on it, and only it', () {
      library.setAlbumLiked('kendrick lamar gnx', true);

      expect(
        library.likedTracks.map((t) => t.id),
        containsAll(['a1', 'a2', 'a3']),
      );
      expect(library.likedCount, 3);
      expect(library.isLiked('b1'), isFalse);
    });

    test('survives being closed and reopened', () {
      library.setAlbumLiked('kendrick lamar gnx', true);

      // Through the database, not the in-memory list: a like written only to
      // the objects on screen is a like that vanishes on the next launch.
      final reopened = LibraryStore(db)..reload();
      expect(
        reopened.albumLike(reopened.albums.firstWhere((a) => a.name == 'GNX')),
        LikeState.all,
      );
    });

    test('fills in a part-liked record rather than clearing it', () {
      library.setLiked('a1', true);
      library.toggleAlbumLiked(gnx());

      expect(library.albumLike(gnx()), LikeState.all);
      expect(library.likedCount, 3);
    });

    test('takes them all back when the heart is already full', () {
      library
        ..setAlbumLiked('kendrick lamar gnx', true)
        ..toggleAlbumLiked(gnx());

      expect(library.albumLike(gnx()), LikeState.none);
      expect(library.likedCount, 0);
    });

    test('does nothing at all when there is nothing to change', () {
      var notifications = 0;
      library.addListener(() => notifications++);

      library.setAlbumLiked('kendrick lamar gnx', false);
      expect(
        notifications,
        0,
        reason:
            'unliking an unliked record must not touch the database, '
            'rebuild the lists, or send anything to a computer',
      );
    });

    test('tells the sync about each song once, not once per row', () {
      final published = <String, bool>{};
      library.likeSink = (track, liked) {
        expect(
          published.containsKey(track.hash),
          isFalse,
          reason: 'a hash published twice is a queue entry written twice',
        );
        published[track.hash] = liked;
      };

      library.setAlbumLiked('kendrick lamar gnx', true);
      expect(
        published.keys,
        unorderedEquals(['hash-a1', 'hash-a2', 'hash-a3']),
      );
      expect(published.values, everyElement(isTrue));
    });

    test('notifies once for the whole record', () {
      var notifications = 0;
      library.addListener(() => notifications++);

      library.setAlbumLiked('kendrick lamar gnx', true);
      expect(
        notifications,
        1,
        reason:
            'one per song would rebuild every list in the app three '
            'times for one tap',
      );
    });

    test('a second copy of the same recording is liked with it', () {
      // A like is keyed by content, so a song filed under two albums is one
      // like — and the row in the other album has to show it.
      final duplicate = Track(
        id: 'dupe',
        hash: 'hash-a1',
        title: 'wacced out murals',
        artist: 'Kendrick Lamar',
        albumArtist: 'Kendrick Lamar',
        album: 'Greatest Hits',
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 4096,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
      );
      db.upsertTrack(duplicate);
      library.reload();

      library.setAlbumLiked('kendrick lamar gnx', true);
      expect(library.isLikedHash('hash-a1'), isTrue);
      expect(library.trackById('dupe')!.liked, isTrue);
    });
  });

  group('the heart on an album tile', () {
    Widget host(Widget child) => MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.desktop),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(
          value: PlayerController(library: library, database: db),
        ),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(1100, 800)),
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: child),
        ),
      ),
    );

    testWidgets('likes the whole record without opening it', (tester) async {
      await tester.pumpWidget(host(const AlbumsScreen(embedded: true)));

      // Two records, so two hearts, and none of them filled yet.
      expect(find.byIcon(Icons.favorite_border_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);

      // The point of the whole feature: nothing was opened and nothing was
      // played to get here.
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('GNX'),
            matching: find.byType(AlbumTile),
          ),
          matching: find.byIcon(Icons.favorite_border_rounded),
        ),
      );
      await tester.pumpAndSettle();

      expect(library.albumLike(gnx()), LikeState.all);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    });

    testWidgets('a screen reader can hear it and press it', (tester) async {
      // The tile is one excluded semantics node, and an excluded node swallows
      // its children's labels and actions. The heart has to stand outside it:
      // there is no overflow menu on a tile and no long-press behind it, so a
      // swallowed heart would be a control only sighted people have.
      final handle = tester.ensureSemantics();
      library.setLiked('a1', true);
      await tester.pumpWidget(host(const AlbumsScreen(embedded: true)));

      final heart = tester
          .widgetList<Semantics>(find.byType(Semantics))
          .where(
            (node) =>
                node.properties.label ==
                'Like the album GNX, '
                    'some songs liked',
          )
          .single;
      expect(heart.properties.onTap, isNotNull);
      expect(heart.properties.toggled, isFalse);
      handle.dispose();
    });
  });
}
