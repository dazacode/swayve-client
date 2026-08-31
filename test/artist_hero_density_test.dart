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
import 'package:music_sync/features/artists/artist_detail_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// One song by the artist every fixture here is about.
///
/// Every one of them is on the same record, so a fixture's two variables — how
/// many songs and how many albums — move together in the only way this suite
/// cares about: the page gets longer and nothing else changes. In particular
/// no album shelf is ever drawn, which is what makes the first [MusicArtwork]
/// in the tree the portrait itself.
Track song(int i) => Track(
      id: 't$i',
      hash: 'hash-t$i',
      title: 'song $i',
      artist: 'Lost Frog Productions',
      albumArtist: 'Lost Frog Productions',
      album: 'CCS3 LOUNGE',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: '/phone/t$i.flac',
      syncState: SyncState.downloaded,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );

/// One artist's library, on disk, ready to be put on screen.
///
/// Held as an object because this suite needs two of them at once — a thin
/// discography and a deep one — and every piece of it is built from real
/// files. The construction is deliberately kept out of the test body: a
/// `testWidgets` callback runs inside the harness's own async zone, where a
/// database open and a device load are timers nobody is pumping, and the test
/// simply stops until it is killed for taking ten minutes.
class _Fixture {
  _Fixture._(
    this.songs,
    this.sandbox,
    this.paths,
    this.db,
    this.library,
    this.player,
    this.mobile,
  );

  final int songs;
  final Directory sandbox;
  final AppPaths paths;
  final AppDatabase db;
  final LibraryStore library;
  final PlayerController player;
  final MobileController mobile;

  static Future<_Fixture> open(int songs) async {
    final sandbox = Directory.systemTemp.createTempSync('musicsync_density_');
    final paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    final db = AppDatabase.open(paths.databaseFile);
    db.upsertTracks([for (var i = 0; i < songs; i++) song(i)]);

    final library = LibraryStore(db)..reload();
    // This artist has no wordmark, recorded as an answer rather than left
    // unasked — see `ArtistWordmarks`. It keeps the header on its text path,
    // which is what this suite measures around, and it keeps a layout test
    // from reaching MusicBrainz to find that out.
    db.saveArtistLogo(ArtistLogo(key: library.artists.single.key));
    final player = PlayerController(library: library, database: db);
    final mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    await mobile.loadDevices();

    return _Fixture._(songs, sandbox, paths, db, library, player, mobile);
  }

  void close() {
    mobile.dispose();
    player.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  }
}

/// How much of the screen an artist's hero is allowed to take.
///
/// An artist page is a portrait over a list, and the portrait is only worth
/// its height when there is a list under it. Somebody with one record and one
/// song used to get the same hero a forty-song discography does — the poster
/// filled the phone, the single song sat below the fold, and the page read as
/// a picture with nothing hanging under it. So the circle is sized against how
/// much follows it.
///
/// This is the one behavioural rule in that layout, and it is exactly the kind
/// that regresses silently: a portrait that has stopped responding still looks
/// perfectly reasonable on the dense artist somebody happens to be testing
/// with. The size is measured off the laid-out widget rather than read back
/// from the ratio, so it covers the clamp against [HeroArtwork.portrait] as
/// well as the ramp itself.
///
/// The last test is the other half of the rule and matters just as much. A
/// layout input that tracks a library live is a hero that resizes under the
/// reader's thumb when a plugin's answer lands, and every row on screen moves
/// with it. The measurement is taken once per visit, and this proves it.
void main() {
  const phone = Size(390, 844);

  late _Fixture thin;
  late _Fixture deep;

  setUp(() async {
    thin = await _Fixture.open(1);
    deep = await _Fixture.open(24);
  });

  tearDown(() {
    thin.close();
    deep.close();
  });

  /// Puts [fixture]'s artist on a phone and measures the portrait.
  ///
  /// Keyed on the fixture, because the hero's measurement is latched for the
  /// life of one [State] and two fixtures pumped into the same slot would
  /// otherwise share it — which is the very behaviour the last test pins, and
  /// would silently make the first test compare a number against itself.
  ///
  /// The exception is drained for the same reason `hero_artwork_centering_test`
  /// drains it: a widget test draws with a stand-in font whose glyphs are wider
  /// than the app's, and a one-line control under the portrait overflows its
  /// row by a few points under it.
  Future<double> portraitDiameter(
    WidgetTester tester,
    _Fixture fixture,
  ) async {
    tester.view.physicalSize = phone * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<AppRole>.value(value: AppRole.mobile),
          Provider<AppDatabase>.value(value: fixture.db),
          ChangeNotifierProvider<LibraryStore>.value(value: fixture.library),
          ChangeNotifierProvider<PlayerController>.value(value: fixture.player),
          ChangeNotifierProvider<MobileController>.value(value: fixture.mobile),
          Provider<ArtistWordmarks>(
            create: (_) => ArtistWordmarks(
              database: fixture.db,
              paths: fixture.paths,
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(size: phone),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: ArtistDetailScreen(
              key: ValueKey(fixture.songs),
              artistKey: fixture.library.artists.single.key,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final diameter = tester.getSize(find.byType(MusicArtwork).first).width;
    tester.takeException();
    return diameter;
  }

  testWidgets('a thin discography gets a smaller portrait than a deep one',
      (tester) async {
    final small = await portraitDiameter(tester, thin);
    final large = await portraitDiameter(tester, deep);

    // A difference worth the mechanism. Anything under a section step would be
    // a rule nobody could see, which is a rule not worth having.
    expect(large, greaterThan(small + AppSpace.lg));
  });

  testWidgets('a compressed portrait is still a portrait', (tester) async {
    // The ramp bottoms out clear of the legibility floor rather than being
    // quietly held up by it — a share tuned until the clamp does the work is a
    // share that has stopped responding without anybody noticing.
    final small = await portraitDiameter(tester, thin);

    expect(small, greaterThan(HeroArtwork.portrait.floor));
    expect(small, lessThan(HeroArtwork.portrait.ceiling));
  });

  testWidgets('the portrait does not resize while the page is being read',
      (tester) async {
    final before = await portraitDiameter(tester, thin);

    // The library grows under the open page, which is what a plugin's reposts
    // and likes answering a few seconds late looks like from here.
    thin.db.upsertTracks([for (var i = 1; i < 32; i++) song(i)]);
    thin.library.reload();
    await tester.pump();

    expect(tester.getSize(find.byType(MusicArtwork).first).width, before);
    tester.takeException();
  });
}
