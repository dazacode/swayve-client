import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/sync/desktop_pairing_screen.dart';
import 'package:provider/provider.dart';

/// Pairing a phone from the desktop side, as a page of its own rather than a
/// section inline in `DesktopSyncScreen`.
///
/// Two things matter here and neither is about the code itself — that is
/// unchanged `DesktopController` logic. The first is that opening the screen
/// starts a session if none is open, and leaving it closes whatever code is
/// still live, so a code nobody is looking at cannot be redeemed later. The
/// second is that the screen tells a fresh pairing apart from one that
/// happened before it opened, which is what lets it flip to the "connected"
/// page without any new signal from `DesktopController`.
///
/// `pumpAndSettle` is deliberately avoided once a session is open:
/// `DesktopController.beginPairing` starts a one-second ticker that keeps
/// calling `notifyListeners` — correct, since it is what keeps the countdown
/// and the paired-devices list live — but it also means frames never stop
/// being scheduled, and `pumpAndSettle` would spin until it gave up. Plain
/// `pump` calls, the same way the intake-progress tests handle a live
/// service, are what this screen needs instead.
void main() {
  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_desktop_pairing_');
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

  // A real screen underneath, so the pairing screen has somewhere to pop
  // back to — pushed as `home` with nothing behind it can never satisfy
  // `Navigator.maybePop`, which is the shape every other pushed-route test in
  // this repo (`intro_flow_test.dart`, `phone_import_test.dart`) avoids for
  // the same reason.
  Widget host() => MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<DesktopController>.value(value: desktop),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                // A zero-duration transition rather than the platform
                // default: this screen's own pairing ticker keeps a real
                // one-second `Timer.periodic` running once it opens, and a
                // page-transition `AnimationController` racing that timer is
                // exactly the kind of flakiness this test has no interest in
                // — what is under test is the pop, not how it animates.
                onPressed: () => Navigator.of(context).push<void>(
                  PageRouteBuilder<void>(
                    transitionDuration: Duration.zero,
                    reverseTransitionDuration: Duration.zero,
                    pageBuilder: (_, _, _) => const DesktopPairingScreen(),
                  ),
                ),
                child: const Text('Open pairing'),
              ),
            ),
          ),
        ),
      );

  /// Opens the screen and lets its deferred `beginPairing` call land.
  Future<void> openPairing(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host());
    await tester.tap(find.text('Open pairing'));
    // One frame to finish the push and run `initState`'s post-frame
    // callback, a second to draw what `beginPairing`'s `notifyListeners`
    // just asked for.
    await tester.pump();
    await tester.pump();
  }

  testWidgets('opening the screen begins a pairing session', (tester) async {
    expect(desktop.pairingSession, isNull);

    await openPairing(tester);

    expect(desktop.pairingSession, isNotNull);
    expect(find.text('OR TYPE THIS CODE'), findsOneWidget);
    expect(
      find.text(desktop.pairingSession!.code.split('').join(' ')),
      findsOneWidget,
    );
  });

  testWidgets('cancelling closes the code and leaves the screen',
      (tester) async {
    await openPairing(tester);
    expect(desktop.pairingSession, isNotNull);

    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(desktop.pairingSession, isNull);
    expect(find.byType(DesktopPairingScreen), findsNothing);
  });

  testWidgets('a phone pairing while the screen is open flips to connected',
      (tester) async {
    await openPairing(tester);
    expect(find.text('OR TYPE THIS CODE'), findsOneWidget);

    // Stands in for a phone redeeming the code over HTTP — the request
    // handler writes the device straight into the database, and this screen
    // has to notice it without any dedicated "somebody just paired" signal.
    db.upsertDevice(
      PairedDevice(
        id: 'phone-1',
        name: "Sean's iPhone",
        token: 'tok',
        pairedAt: DateTime.now(),
      ),
    );

    // `DesktopController`'s own pairing ticker notifies once a second while a
    // session is open, which is what gives this screen a live view of
    // `pairedDevices` without polling itself.
    await tester.pump(const Duration(seconds: 1));

    expect(find.text("Sean's iPhone"), findsOneWidget);
    expect(find.text('PHONE CONNECTED'), findsOneWidget);
    expect(find.text('OR TYPE THIS CODE'), findsNothing);
  });

  testWidgets('leaving after a phone connects still closes the code',
      (tester) async {
    await openPairing(tester);
    db.upsertDevice(
      PairedDevice(
        id: 'phone-1',
        name: "Sean's iPhone",
        token: 'tok',
        pairedAt: DateTime.now(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.text('Done'));
    await tester.pump();

    expect(desktop.pairingSession, isNull);
    expect(find.byType(DesktopPairingScreen), findsNothing);
  });

  testWidgets('a device paired before this screen opened is not mistaken '
      'for a fresh one', (tester) async {
    db.upsertDevice(
      PairedDevice(
        id: 'phone-old',
        name: 'Old Phone',
        token: 'tok',
        pairedAt: DateTime.now().subtract(const Duration(days: 1)),
      ),
    );
    library.reload();

    await openPairing(tester);

    expect(find.text('OR TYPE THIS CODE'), findsOneWidget);
    expect(find.text('PHONE CONNECTED'), findsNothing);
  });
}
