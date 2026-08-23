@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/widgets/adaptive.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/settings/sharing_settings_screen.dart';
import 'package:provider/provider.dart';

/// The Sharing settings screen's WebDAV toggle. Separate from
/// `webdav_settings_test.dart`'s real-socket checks — see that file's own
/// note on why a `testWidgets()` can't share a file with plain `test()`s that
/// make real HTTP calls.
void main() {
  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_webdav_screen_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    desktop = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
      paths: paths,
    );
  });

  tearDown(() {
    desktop.dispose();
    db.dispose();
    try {
      tempRoot.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle for a moment after the last close.
    }
  });

  // Mirrors the tree `app.dart` actually builds: `FluentTheme` inserted below
  // `MaterialApp` via its `builder`, which is what `AdaptiveSwitch` needs on
  // Windows — see README.md's "Windows and WinUI" section.
  Widget host() => ChangeNotifierProvider<DesktopController>.value(
        value: desktop,
        child: MaterialApp(
          theme: AppTheme.dark(),
          localizationsDelegates: const [fluent.FluentLocalizations.delegate],
          builder: (context, child) => fluent.FluentTheme(
            data: fluent.FluentThemeData(),
            child: child!,
          ),
          home: const Scaffold(body: SharingSettingsScreen()),
        ),
      );

  testWidgets('starts off, and switching it on reveals the credentials',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host());
    await tester.pump();

    expect(find.text('Username'), findsNothing);

    await tester.tap(find.byType(AdaptiveSwitch));
    await tester.pumpAndSettle();

    expect(find.text('Username'), findsOneWidget);
    expect(find.text(desktop.webdavUsername), findsOneWidget);
    expect(desktop.webdavEnabled, isTrue);
  });
}
