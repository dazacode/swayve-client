import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/explore/library_detail_screen.dart';
import 'package:provider/provider.dart';

import 'support/fake_plugin.dart';

/// [LibraryDetailScreen], opened from the desktop "Libraries" destination
/// rather than from mobile's Explore tab.
///
/// This is the actual crash the desktop "Libraries" destination shipped
/// with: `LibraryDetailScreen` read `context.watch<MobileController>()`
/// unconditionally, so tapping *any* row on the desktop sidebar — this
/// computer's own library or a plugin's — threw `ProviderNotFoundException`
/// the instant the page tried to build, before a single pixel of a real
/// library's music got drawn. `desktop_libraries_screen_test.dart` proved the
/// *list* survives without a `MobileController`; this proves the page each
/// row opens does too, for the plugin-backed case (`LibraryKind.pluginSource`)
/// that is new to desktop today.
void main() {
  const pluginId = 'app.example.plugins.wavelength';

  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;
  late PluginManager plugins;
  late PluginCatalog catalog;

  // Real I/O happens in `setUp`, outside any `testWidgets` body — see
  // `desktop_search_screen_test.dart`'s note on why an `await` on real file
  // I/O inside a test body hangs rather than fails under `flutter_test`'s
  // fake-async zone.
  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync(
      'swayve_desktop_library_detail_',
    );
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    desktop = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
      paths: paths,
    );

    FakePlugin.built.clear();
    installFakePlugin(db, id: pluginId, name: 'Wavelength');
    plugins = PluginManager(
      database: db,
      paths: paths,
      factories: FakePlugin.factories(<String, FakePlugin Function()>{
        pluginId: FakePlugin.new,
      }),
    );
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: paths,
    );
    await plugins.restore();
  });

  tearDown(() {
    desktop.dispose();
    catalog.dispose();
    plugins.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  Widget host(MusicLibrary of) => MultiProvider(
    providers: [
      Provider<AppRole>.value(value: AppRole.desktop),
      Provider<AppDatabase>.value(value: db),
      ChangeNotifierProvider<LibraryStore>.value(value: library),
      ChangeNotifierProvider<DesktopController>.value(value: desktop),
      ChangeNotifierProvider<PluginManager>.value(value: plugins),
      ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
    ],
    child: MediaQuery(
      data: const MediaQueryData(size: Size(1280, 800)),
      child: MaterialApp(theme: AppTheme.dark(), home: LibraryDetailScreen(library: of)),
    ),
  );

  testWidgets(
    'opening a plugin library on desktop does not need a MobileController',
    (tester) async {
      final wavelength = MusicLibrary.forPlugin(
        pluginId: pluginId,
        name: 'Wavelength',
        trackCount: 0,
        grant: LibraryGrant.full,
      );

      // Before the fix this threw `ProviderNotFoundException: Could not find
      // the correct Provider<MobileController>` out of `build()`, which
      // `pumpWidget` surfaces as a failed expectation rather than a caught
      // exception — so the assertion below is the regression test, not
      // incidental colour.
      await tester.pumpWidget(host(wavelength));
      await tester.pump();

      expect(find.text('Wavelength'), findsWidgets);
      // The overflow button is mobile-only today (hide/show and
      // downloads-from-library both need a `MobileController`), so it must
      // not appear rather than open onto an empty sheet.
      expect(find.bySemanticsLabel('More for Wavelength'), findsNothing);
    },
  );

  testWidgets(
    'opening this computer\'s own library on desktop does not need a '
    'MobileController',
    (tester) async {
      final thisDevice = MusicLibrary.onThisDevice(
        name: desktop.identity.name,
        trackCount: library.downloadedCount,
      );

      await tester.pumpWidget(host(thisDevice));
      await tester.pump();

      expect(find.text('Test PC'), findsWidgets);
    },
  );
}
