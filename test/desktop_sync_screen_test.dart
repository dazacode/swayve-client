import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/app/theme/platform.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/sync/desktop_sync_screen.dart';
import 'package:provider/provider.dart';

/// Two disconnects the redesigned Sync screen adds, neither of which existed
/// before: a confirmation in front of "Forget" (a paired-in device), and any
/// way at all to leave a computer this one connected out to.
///
/// Every dialog interaction is gated on `AppPlatform.isMacDevice`, the same
/// way `adaptive_menu_presentation_test.dart` gates its own — only the branch
/// the machine running this suite actually takes is reachable, and the other
/// two are exercised by that file's own coverage on their own machines.
void main() {
  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_desktop_sync_');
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
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  Widget host() => MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryStore>.value(value: library),
      ChangeNotifierProvider<DesktopController>.value(value: desktop),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: const Scaffold(body: DesktopSyncScreen()),
    ),
  );

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
  }

  testWidgets('forgetting a paired-in device asks first, and Cancel keeps it', (
    tester,
  ) async {
    if (!AppPlatform.isMacDevice) return;

    db.upsertDevice(
      PairedDevice(
        id: 'phone-1',
        name: "Sean's iPhone",
        token: 'tok',
        pairedAt: DateTime.now(),
      ),
    );

    await pumpScreen(tester);
    expect(find.text("Sean's iPhone"), findsOneWidget);

    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();

    // The confirm dialog is up; the device is untouched until it is answered.
    expect(find.text("Forget Sean's iPhone?"), findsOneWidget);
    expect(desktop.pairedDevices, hasLength(1));

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(desktop.pairedDevices, hasLength(1));
    expect(find.text("Sean's iPhone"), findsOneWidget);

    // Asking again and actually confirming this time does forget it.
    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget').last);
    await tester.pumpAndSettle();

    expect(desktop.pairedDevices, isEmpty);
    expect(find.text("Sean's iPhone"), findsNothing);
  });

  testWidgets(
    'a computer connected out to shows up, and Disconnect leaves it',
    (tester) async {
      if (!AppPlatform.isMacDevice) return;

      db.upsertRemoteComputer(
        PairedDevice(
          id: 'peer-1',
          name: "Sean's PC",
          token: 'tok',
          host: '192.168.1.20',
          port: 45777,
          pairedAt: DateTime.now(),
        ),
      );
      await desktop.remoteComputers.loadDevices();

      await pumpScreen(tester);
      // `SectionHeader(expressive: false)` renders its title through
      // `UtilityLabel`, which uppercases it and appends the count as a
      // sibling span (" / 1") in the same `Text.rich` — see
      // `UtilityLabel.build` — so this checks a substring of the flattened
      // rich text rather than an exact match.
      expect(
        find.textContaining("LIBRARIES YOU'RE CONNECTED TO"),
        findsOneWidget,
      );
      expect(find.text("Sean's PC"), findsOneWidget);

      await tester.tap(find.text("Sean's PC"));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsOneWidget);

      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(find.text("Disconnect Sean's PC?"), findsOneWidget);

      await tester.tap(find.text('Disconnect').last);
      await tester.pumpAndSettle();

      expect(desktop.remoteComputers.devices, isEmpty);
      expect(find.text("Sean's PC"), findsNothing);
      expect(
        find.text(
          "Not connected to another computer's library yet. Connect to "
          'one to browse and stream its music from here.',
        ),
        findsOneWidget,
      );
    },
  );
}
