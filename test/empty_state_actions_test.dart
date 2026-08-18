import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/albums/albums_screen.dart';
import 'package:music_sync/features/artists/artists_screen.dart';
import 'package:provider/provider.dart';

/// Empty listings that offer the way out of being empty.
///
/// Albums and Artists are both derived shelves: nothing puts a record on one
/// except songs arriving, so an empty one has exactly one useful next step and
/// it is not on this screen. Both pages used to explain that albums are grouped
/// from tags and then stop, which on a phone that has never held any music is a
/// fact handed to somebody with no way to act on it — and on a fresh install
/// these are first-session screens, not edge cases.
///
/// What is being pinned here is the pairing of the two: that the copy says why
/// the page is empty, *and* that the button beside it goes somewhere that
/// exists on the machine being used. The second half is the part a test has to
/// hold, because the two roles reach music by genuinely different routes and
/// the failure mode of getting it wrong — a phone tab index selected in a
/// Windows sidebar — is silent.
void main() {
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

  Widget host(Widget child, {required AppRole role}) => MultiProvider(
        providers: [
          Provider<AppRole>.value(value: role),
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
        child: MediaQuery(
          data: const MediaQueryData(size: Size(900, 800)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(body: child),
          ),
        ),
      );

  group('an empty albums listing', () {
    testWidgets('says why it is empty and offers the way out', (tester) async {
      await tester.pumpWidget(
        host(const AlbumsScreen(embedded: true), role: AppRole.mobile),
      );

      expect(find.text('NO ALBUMS\nYET.'), findsOneWidget);
      expect(
        find.textContaining('Albums group themselves out of your songs'),
        findsOneWidget,
      );
      // The half that was missing. A written next step with no way to take it
      // is the bug this screen had.
      expect(find.text('Find music'), findsOneWidget);
    });

    testWidgets('offers the computer its own errand instead', (tester) async {
      await tester.pumpWidget(
        host(const AlbumsScreen(embedded: true), role: AppRole.desktop),
      );

      // Explore is a phone tab and the computer has no such thing. Offering it
      // here would select whichever sidebar destination happened to share that
      // index, which is a button that appears to work.
      expect(find.text('Find music'), findsNothing);
      expect(find.text('Find my music'), findsOneWidget);
    });

    testWidgets('goes away the moment there is a record', (tester) async {
      db.upsertTrack(_song('t1'));
      library.reload();

      await tester.pumpWidget(
        host(const AlbumsScreen(embedded: true), role: AppRole.mobile),
      );

      expect(find.text('NO ALBUMS\nYET.'), findsNothing);
      expect(find.text('Find music'), findsNothing);
    });
  });

  group('an empty artists listing', () {
    testWidgets('says why it is empty and offers the way out', (tester) async {
      await tester.pumpWidget(
        host(const ArtistsScreen(embedded: true), role: AppRole.mobile),
      );

      expect(find.text('NO ARTISTS\nYET.'), findsOneWidget);
      expect(
        find.textContaining('Artists group themselves out of your songs'),
        findsOneWidget,
      );
      expect(find.text('Find music'), findsOneWidget);
    });

    testWidgets('offers the computer its own errand instead', (tester) async {
      await tester.pumpWidget(
        host(const ArtistsScreen(embedded: true), role: AppRole.desktop),
      );

      expect(find.text('Find music'), findsNothing);
      expect(find.text('Find my music'), findsOneWidget);
    });
  });
}

Track _song(String id) => Track(
      id: id,
      hash: 'hash-$id',
      title: 'Squabble Up',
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
