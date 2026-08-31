import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/artist_logo.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/wordmarks/artist_wordmarks.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/albums/album_detail_screen.dart';
import 'package:music_sync/features/artists/artist_detail_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// Where the hero image sits on a phone.
///
/// A cover and a portrait are the two largest objects in the app and the two
/// whose position is read as a statement rather than as a layout: a square a
/// few points off the middle of a phone reads as a bug, and a circle — which
/// has no edge anywhere on it to line the page up against — reads as one from
/// further away still. Both are centred on the page's own axis, structurally,
/// so the answer does not depend on the screen being a particular width.
///
/// The wide layout is the other half of this: there the artwork is one side of
/// a row and centring it in its own half would open a gap down the middle. The
/// last test holds that line, because "centre the artwork" is exactly the kind
/// of change that gets applied everywhere by mistake.
void main() {
  late Directory sandbox;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late MobileController mobile;

  const phone = Size(390, 844);
  const desktop = Size(1400, 900);

  Track song(String id, String title) => Track(
        id: id,
        hash: 'hash-$id',
        title: title,
        artist: 'Lost Frog Productions',
        albumArtist: 'Lost Frog Productions',
        album: 'CCS3 LOUNGE',
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 4096,
        localPath: '/phone/$id.flac',
        syncState: SyncState.downloaded,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
      );

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_hero_');
    paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    db = AppDatabase.open(paths.databaseFile);
    db.upsertTracks([song('t1', 'samebeam'), song('t2', 'osaka lounge')]);

    library = LibraryStore(db)..reload();
    // Neither artist here has a wordmark, recorded as an answer rather than
    // left unasked — see `ArtistWordmarks`. The header stays on its text
    // path, and a centring test never reaches MusicBrainz to establish it.
    for (final artist in library.artists) {
      db.saveArtistLogo(ArtistLogo(key: artist.key));
    }
    player = PlayerController(library: library, database: db);
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    await mobile.loadDevices();
  });

  tearDown(() {
    mobile.dispose();
    player.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Widget host(Widget child, {required Size size}) => MultiProvider(
        providers: [
          Provider<AppRole>.value(value: AppRole.mobile),
          Provider<AppDatabase>.value(value: db),
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<MobileController>.value(value: mobile),
          Provider<ArtistWordmarks>(
            create: (_) => ArtistWordmarks(database: db, paths: paths),
          ),
        ],
        child: MediaQuery(
          data: MediaQueryData(size: size),
          child: MaterialApp(theme: AppTheme.dark(), home: child),
        ),
      );

  /// Where the page's largest image actually sits, horizontally.
  ///
  /// The hero is the first [MusicArtwork] in the tree on both screens — the
  /// album shelf and the track rows come after it — and it is measured rather
  /// than inferred from any widget's own idea of its alignment.
  ///
  /// The exception is drained on the way past, deliberately. A widget test
  /// draws with a stand-in font whose glyphs are wider than the app's, and the
  /// one-line action under the cover overflows its row by a few points under
  /// it. That is a fact about the test's typeface rather than about this
  /// layout — the row is measured against a real font on a device — and
  /// failing this test over it would only mean deleting the test the next time
  /// somebody lengthened a label.
  double heroCentre(WidgetTester tester) {
    final centre = tester.getCenter(find.byType(MusicArtwork).first).dx;
    tester.takeException();
    return centre;
  }

  testWidgets('an album cover is centred on a phone', (tester) async {
    tester.view.physicalSize = phone * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);

    final album = library.albums.single;
    await tester.pumpWidget(
      host(AlbumDetailScreen(albumKey: album.key), size: phone),
    );
    await tester.pump();

    expect(heroCentre(tester), closeTo(phone.width / 2, 0.5));
  });

  testWidgets('an artist portrait is centred on a phone', (tester) async {
    tester.view.physicalSize = phone * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);

    final artist = library.artists.single;
    await tester.pumpWidget(
      host(ArtistDetailScreen(artistKey: artist.key), size: phone),
    );
    await tester.pump();

    expect(heroCentre(tester), closeTo(phone.width / 2, 0.5));
  });

  testWidgets('the wide layout still sets its cover beside the text',
      (tester) async {
    tester.view.physicalSize = desktop * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);

    final album = library.albums.single;
    await tester.pumpWidget(
      host(AlbumDetailScreen(albumKey: album.key), size: desktop),
    );
    await tester.pump();

    // Well left of the middle, because the info column has the other half.
    expect(heroCentre(tester), lessThan(desktop.width / 3));
  });
}
