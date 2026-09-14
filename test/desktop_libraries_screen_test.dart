import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/explore/libraries_screen.dart';
import 'package:provider/provider.dart';

import 'support/fake_plugin.dart';

/// [LibrariesScreen], reached from the desktop shell rather than from
/// mobile's Explore tab.
///
/// Before this the screen only knew `MobileController`, so `DesktopShell` had
/// nowhere to route "Libraries" to at all — a user who paired nothing and
/// installed a plugin had no way on desktop to see it listed the way Explore
/// already lists it on the phone. These prove the desktop half of
/// `LibrariesData` composes the same picture from `DesktopController`,
/// `LibraryStore` and `PluginCatalog` instead: this computer's own folder,
/// plus whichever plugins are active.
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
    tempRoot = Directory.systemTemp.createTempSync('swayve_desktop_libraries_');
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

  Widget host() => MultiProvider(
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
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: LibrariesScreen(embedded: true)),
      ),
    ),
  );

  testWidgets(
    'lists this computer and an active plugin, without a MobileController',
    (tester) async {
      await tester.pumpWidget(host());
      await tester.pump();

      expect(find.text('Test PC'), findsOneWidget);
      expect(find.text('Wavelength'), findsOneWidget);
      // This computer plus one plugin: the same "N libraries connected"
      // sentence `MobileController` builds, said from `LibrariesData.ofDesktop`
      // instead.
      expect(find.text('2 libraries connected'), findsOneWidget);
    },
  );

  testWidgets('disabling the plugin drops it from the list, live', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.pump();
    expect(find.text('Wavelength'), findsOneWidget);

    await plugins.setEnabled(pluginId, false);
    await tester.pump();

    expect(find.text('Wavelength'), findsNothing);
    expect(find.text('1 library connected'), findsOneWidget);
  });

  testWidgets(
    'a connected computer joins this computer and the plugin in the list',
    (tester) async {
      db.upsertRemoteComputer(
        PairedDevice(
          id: 'other-pc',
          name: "Windows PC",
          token: 'tok',
          host: '192.168.1.30',
          port: 45777,
          pairedAt: DateTime.now(),
          lastSeen: DateTime.now(),
          trackCount: 40,
          platform: 'windows',
        ),
      );
      await desktop.remoteComputers.loadDevices();

      await tester.pumpWidget(host());
      await tester.pump();

      expect(find.text('Test PC'), findsOneWidget);
      expect(find.text('Wavelength'), findsOneWidget);
      expect(find.text('Windows PC'), findsOneWidget);
      // This computer, the connected PC (unreachable — nothing probed it in
      // this test) and one plugin; only the plugin and this computer count
      // toward "connected" until something actually answers.
      expect(find.text('2 libraries connected'), findsOneWidget);
    },
  );

  testWidgets('hiding a connected computer takes it out of the browsing list', (
    tester,
  ) async {
    db.upsertRemoteComputer(
      PairedDevice(
        id: 'other-pc',
        name: "Windows PC",
        token: 'tok',
        pairedAt: DateTime.now(),
      ),
    );
    await desktop.remoteComputers.loadDevices();

    await tester.pumpWidget(host());
    await tester.pump();
    expect(find.text('Windows PC'), findsOneWidget);

    await desktop.remoteComputers.setLibraryHidden('other-pc', true);
    expect(
      desktop.remoteComputers.registeredDevice('other-pc')!.hidden,
      isTrue,
      reason: 'the flag itself should already be set before any rebuild',
    );
    await tester.pump();

    // Hidden, not gone: it moves out of the browsing list and into its own
    // section, still by name — see `RemoteLibraryConnections.setLibraryHidden`.
    // "Hidden" shows twice once this fires — the section header (as a
    // `UtilityLabel`, uppercase, with the count folded into the same text
    // run) and the row's own status badge — so this only checks it appears,
    // not how many times.
    expect(find.textContaining('HIDDEN'), findsWidgets);
  });
}
