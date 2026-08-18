import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/search/search_coordinator.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/explore/explore_screen.dart';
import 'package:music_sync/features/settings/title_display_controller.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:provider/provider.dart';

/// Which chips Explore offers to browse by.
///
/// Every shelf under the chip bar draws itself only when it has something on
/// it, so a chip is a promise that there is something behind it. "Genres" broke
/// that promise on the most ordinary library there is: nothing in the product
/// writes a genre — the desktop reads one from a file's tags if a tagger put it
/// there, and a plugin cannot supply one at all, since `SwayveTrack` has no
/// such field — so a library of streamed or untagged music offered a chip whose
/// only possible result was a blank page.
void main() {
  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late SearchCoordinator search;
  late MobileController mobile;
  late PluginManager plugins;
  late PluginCatalog catalog;
  late TitleDisplayController titles;

  Track song(String id, {required String title, String? genre}) => Track(
        id: id,
        hash: 'hash-$id',
        title: title,
        artist: 'Aster Vale',
        albumArtist: 'Aster Vale',
        album: 'Longwave',
        genre: genre,
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 4096,
        localPath: '/phone/$id.flac',
        syncState: SyncState.downloaded,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
      );

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_browse_chips_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    player = PlayerController(library: library, database: db);
    search = SearchCoordinator(library: library);
    plugins = PluginManager(database: db, paths: paths);
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: paths,
    );
    titles = TitleDisplayController();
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
    titles.dispose();
    catalog.dispose();
    plugins.dispose();
    search.dispose();
    player.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  Widget host() => MultiProvider(
        providers: [
          Provider<AppRole>.value(value: AppRole.mobile),
          Provider<AppDatabase>.value(value: db),
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<SearchCoordinator>.value(value: search),
          ChangeNotifierProvider<MobileController>.value(value: mobile),
          ChangeNotifierProvider<PluginManager>.value(value: plugins),
          ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
          ChangeNotifierProvider<TitleDisplayController>.value(value: titles),
        ],
        child: MediaQuery(
          data: const MediaQueryData(size: Size(390, 844)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(body: ExploreScreen()),
          ),
        ),
      );

  testWidgets('a library nobody tagged is not offered a genre chip',
      (tester) async {
    db.upsertTracks([
      song('t1', title: 'Longwave'),
      song('t2', title: 'Nightline'),
    ]);
    library.reload();

    await tester.pumpWidget(host());
    await tester.pump();

    // The music is there and can be browsed — this is not an empty library.
    expect(find.text('Artists'), findsOneWidget);
    // The chip that led nowhere.
    expect(find.text('Genres'), findsNothing);
  });

  testWidgets('one tagged song is enough to earn the chip back',
      (tester) async {
    db.upsertTracks([
      song('t1', title: 'Longwave', genre: 'Shoegaze'),
      song('t2', title: 'Nightline'),
    ]);
    library.reload();

    await tester.pumpWidget(host());
    await tester.pump();

    expect(find.text('Genres'), findsOneWidget);
  });

  testWidgets('an empty library draws no chip bar at all', (tester) async {
    await tester.pumpWidget(host());
    await tester.pump();

    // "All" on its own narrows nothing, and a control that cannot be operated
    // is worse than the space it occupies.
    expect(find.text('All'), findsNothing);
    expect(find.text('Genres'), findsNothing);
    expect(find.text('Artists'), findsNothing);
    // The ways out of an empty library are still offered.
    //
    // Asserted through [LibraryWords] rather than against the literal, because
    // what this line is protecting is that the row is *there* on an empty
    // library — not the wording, which is deliberately owned in one place and
    // has already been changed once (from "Connect a computer", which read to
    // a stranger as though the app needed a PC they did not have).
    expect(find.text(LibraryWords.connect), findsOneWidget);
  });
}
