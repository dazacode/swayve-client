import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/explore/library_detail_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// Songs and uploads, kept apart on a library's own page.
///
/// A source with both is two catalogues wearing one name. The songs are
/// licensed releases — an album behind each, a square sleeve, a credited
/// artist. The uploads are videos: a 16:9 frame, a title somebody typed by
/// hand, no release, and frequently the same recording as a song three rows up
/// posted by somebody else. Sorted together by title they interleave, and the
/// page reads as a library with duplicates and broken artwork in it rather than
/// as two different things that were both asked for.
///
/// The split is driven by [Track.isVideo], which is a fact about the row rather
/// than about where it came from — so these use an ordinary paired library,
/// which keeps the test about the page instead of about plugin machinery.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late MobileController mobile;

  const deviceId = 'studio-pc';

  Track song(String id, {required String title, required bool isVideo}) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: 'Aster Vale',
      albumArtist: 'Aster Vale',
      album: 'Long Way Home',
      duration: const Duration(minutes: 3),
      format: 'm4a',
      fileSize: 4096,
      isVideo: isVideo,
      originDeviceId: deviceId,
      syncState: SyncState.remote,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );
  }

  const theLibrary = MusicLibrary(
    id: deviceId,
    name: 'Studio PC',
    kind: LibraryKind.myComputer,
    trackCount: 3,
  );

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_videos_pill_');
    final paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    db = AppDatabase.open(paths.databaseFile);
    db
      ..upsertTracks([
        song('s1', title: 'Nightdrive', isVideo: false),
        song('s2', title: 'Harbour Lights', isVideo: false),
        song('v1', title: 'Nightdrive (live at the pier)', isVideo: true),
      ])
      ..upsertDevice(
        PairedDevice(
          id: deviceId,
          name: 'Studio PC',
          token: 'token',
          pairedAt: DateTime(2026),
        ),
      );

    library = LibraryStore(db);
    player = PlayerController(library: library, database: db);
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    library.reload();
    await mobile.loadDevices();
  });

  tearDown(() {
    player.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Widget host(MusicLibrary of) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.mobile),
        Provider<AppDatabase>.value(value: db),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<MobileController>.value(value: mobile),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(420, 900)),
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: LibraryDetailScreen(library: of),
        ),
      ),
    );
  }

  testWidgets('a library with uploads in it offers the two separately', (
    tester,
  ) async {
    await tester.pumpWidget(host(theLibrary));
    await tester.pump();

    expect(find.textContaining('Songs (2)'), findsOneWidget);
    expect(find.textContaining('Videos (1)'), findsOneWidget);
  });

  testWidgets('songs are what it opens on', (tester) async {
    await tester.pumpWidget(host(theLibrary));
    await tester.pump();

    expect(find.text('Nightdrive'), findsOneWidget);
    expect(
      find.text('Nightdrive (live at the pier)'),
      findsNothing,
      reason:
          'The catalogue is what somebody came for. An upload of the same '
          'recording listed beside it reads as a duplicate, which is the thing '
          'this separation exists to stop.',
    );
  });

  testWidgets('the other pill shows the uploads and nothing else', (
    tester,
  ) async {
    await tester.pumpWidget(host(theLibrary));
    await tester.pump();

    await tester.tap(find.textContaining('Videos (1)'));
    await tester.pumpAndSettle();

    expect(find.text('Nightdrive (live at the pier)'), findsOneWidget);
    expect(find.text('Nightdrive'), findsNothing);
    expect(find.text('Harbour Lights'), findsNothing);
  });

  testWidgets('the heading agrees with the pill', (tester) async {
    await tester.pumpWidget(host(theLibrary));
    await tester.pump();

    // The section heading is set in the product's utility register — uppercase,
    // with the count after a slash — so it is matched on its own casing, which
    // is also what keeps these finders off the sentence-case pills above it.
    expect(find.textContaining('SONGS', findRichText: true), findsOneWidget);
    expect(find.textContaining('VIDEOS', findRichText: true), findsNothing);

    await tester.tap(find.textContaining('Videos (1)'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('VIDEOS', findRichText: true),
      findsOneWidget,
      reason:
          'A header saying "Songs" over a list of videos is the half of '
          'the disagreement nobody would think to doubt.',
    );
    expect(find.textContaining('SONGS', findRichText: true), findsNothing);
  });

  testWidgets('a library with no uploads is not asked to choose', (
    tester,
  ) async {
    db.deleteTracks(['v1']);
    library.reload();

    await tester.pumpWidget(host(theLibrary));
    await tester.pump();

    expect(
      find.textContaining('Videos ('),
      findsNothing,
      reason:
          'A paired computer holds a music folder and nothing else. A '
          'control with one real answer in it teaches somebody to stop reading '
          'controls.',
    );
    expect(find.text('Nightdrive'), findsOneWidget);
  });
}
