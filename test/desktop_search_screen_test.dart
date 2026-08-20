import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/search/plugin_catalog_gateway.dart';
import 'package:music_sync/core/search/search_coordinator.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/search/search_screen.dart';
import 'package:music_sync/features/settings/title_display_controller.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// The desktop Search screen, once a plugin can actually answer it.
///
/// Before this it searched `LibraryStore` alone — the only source a computer
/// had — so an enabled plugin sat in Settings fully wired and never once got
/// asked anything. These prove the two things that were missing: a shelf of
/// a plugin's own catalogue before anybody types, and a plugin's answer
/// showing up, attributed to it, once somebody does.
void main() {
  const pluginId = 'app.example.plugins.wavelength';

  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late SearchCoordinator search;
  late DesktopController desktop;
  late PluginManager plugins;
  late PluginCatalog catalog;
  late TitleDisplayController titles;

  // All real I/O — `AppPaths.forRoot`, `PluginManager.restore` reading the
  // plugin it just installed — happens here, outside any `testWidgets` body.
  // `testWidgets` runs its callback inside a fake-async zone that never
  // drives a real Future to completion unless something pumps it, so an
  // `await` on real file I/O placed directly in a test body hangs forever
  // rather than failing: confirmed by bisection, not a guess. `setUp` runs in
  // an ordinary zone, which is why every other test in this suite that needs
  // real I/O already does its building here.
  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_desktop_search_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    player = PlayerController(library: library, database: db);
    titles = TitleDisplayController();
    desktop = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
      paths: paths,
    );

    FakePlugin.built.clear();
    installFakePlugin(
      db,
      id: pluginId,
      name: 'Wavelength',
      capabilities: const <String>['search', 'catalog', 'streaming'],
    );
    plugins = PluginManager(
      database: db,
      paths: paths,
      factories: FakePlugin.factories(<String, FakePlugin Function()>{
        pluginId: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(
                pluginId: pluginId,
                value: 'search-1',
                title: 'Nightline',
                album: 'Longwave',
              ),
            ],
          ),
          catalog: FakeCatalogProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[
                fakePluginTrack(
                  pluginId: pluginId,
                  value: 'catalog-1',
                  title: 'Nightline',
                  album: 'Longwave',
                ),
              ],
            ],
          ),
        ),
      }),
    );
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: paths,
    );
    search = SearchCoordinator(
      library: library,
      plugins: PluginCatalogGateway(catalog),
    );
    await plugins.restore();
  });

  tearDown(() {
    desktop.dispose();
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
      Provider<AppRole>.value(value: AppRole.desktop),
      Provider<AppDatabase>.value(value: db),
      ChangeNotifierProvider<LibraryStore>.value(value: library),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<SearchCoordinator>.value(value: search),
      ChangeNotifierProvider<DesktopController>.value(value: desktop),
      ChangeNotifierProvider<PluginManager>.value(value: plugins),
      ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
      ChangeNotifierProvider<TitleDisplayController>.value(value: titles),
    ],
    child: MediaQuery(
      data: const MediaQueryData(size: Size(1280, 800)),
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: SearchScreen()),
      ),
    ),
  );

  testWidgets(
    'a plugin publishing a catalogue earns a shelf before anything is typed',
    (tester) async {
      await tester.pumpWidget(host());
      // One frame for `PluginCatalog.browse`'s post-frame callback to fire,
      // then several more for its two sequential `Future.wait` round trips
      // (the chart, then the separate new-releases fetch) to resolve and
      // publish, each of which needs its own pump to be picked up.
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }

      // `SectionHeader`'s utility register upper-cases its title.
      expect(find.textContaining('NEW FROM WAVELENGTH'), findsOneWidget);
      expect(find.text('Longwave'), findsWidgets);
    },
  );

  testWidgets(
    'typing finds a plugin result, grouped under the plugin that answered',
    (tester) async {
      await tester.pumpWidget(host());
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'nightline');
      // The 160ms typing settle, then the plugin's round trip and the frame
      // it publishes into.
      await tester.pump(const Duration(milliseconds: 200));
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }

      expect(find.text('Nightline'), findsWidgets);

      // Narrowed to Songs, which is the one section that keeps its source
      // grouping in the "All" view too — but with a single fixture that
      // matches as a song, an album and an artist all at once, "All" draws
      // that same one track under four separate headings, and only this
      // narrower view is worth asserting against.
      await tester.tap(find.text('Songs'));
      await tester.pump();

      // The source heading, in `UtilityLabel`'s upper-cased register.
      expect(find.textContaining('WAVELENGTH'), findsWidgets);
    },
  );
}
