// Return and Escape in the setup flow.
//
// Setup and the introduction are the two screens a stranger meets before the
// shell exists, and until now only one of them answered a key. On a Mac that
// is not a missing nicety: Apple's guidance treats the default button
// responding to Return and Escape backing out as a floor, Full Keyboard Access
// makes every control Tab-reachable with a ring around it, and VoiceOver
// navigates by focus. A first-run screen that ignores all three visibly fails
// to participate in what the rest of the machine is doing.
//
// What is worth testing here is not that a key is bound — it is the two places
// the binding has to *disagree* with the obvious version. Return must do
// nothing when the stage's button is disabled, or the keyboard reaches a state
// the pointer cannot. And Escape must cancel a sweep but must not stop a
// transfer, because files are moving and a key pressed by somebody who meant
// to dismiss something else would abandon it half way.
//
// One mechanical note that shapes every test below: `testWidgets` runs its
// body in a fake-async zone, and `SetupController.review` plans an intake by
// actually reading the chosen folders. Real `dart:io` futures never complete
// under fake async, so anything that crosses into the consent stage has to go
// through `tester.runAsync` — otherwise the stage simply never changes and the
// test reads as a broken binding rather than as a stalled plan.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/theme/app_theme.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/desktop/intake/music_finder.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:music_sync/features/setup/setup_controller.dart';
import 'package:music_sync/features/setup/setup_screen.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// A sweep that reports what it is told to and then, if asked, never ends.
///
/// The unending mode is the whole reason this is not the stub next door in
/// `setup_flow_test.dart`: "Escape while a sweep is running" needs a sweep that
/// is still running when the key is pressed, and a stub that completes on its
/// own has already finished by the time the widget tree settles.
class _HeldFinder implements MusicFinder {
  _HeldFinder(this.found, {this.hold = false});

  final List<MusicPlace> found;
  final bool hold;

  @override
  int get maxDepth => 12;
  @override
  int get minFilesPerPlace => 10;
  @override
  int get maxPlaces => 30;

  @override
  Stream<FindProgress> sweep({
    String? sandboxPath,
    Set<String> skipPaths = const {},
    bool includeDrives = true,
    List<String>? searchRoots,
    List<String>? sweptRoots,
  }) {
    final progress = FindProgress(
      currentPath: '/music',
      filesSoFar: found.fold(0, (sum, place) => sum + place.fileCount),
      places: found,
      done: !hold,
    );
    if (!hold) return Stream<FindProgress>.value(progress);

    // A controller rather than an `async*` that awaits forever, and the
    // difference is the whole point of the held mode. Cancelling a generator
    // suspended on a future that never completes never completes either, so
    // `stopSweep` would hang on its own `cancel()` — the test would fail on a
    // stub's shape rather than on anything the app does. A controller's
    // subscription cancels immediately, which is how a real sweep behaves when
    // somebody stops it.
    //
    // Never closed: the stream stays open, which is what "still sweeping"
    // means, and the buffered event is delivered on the first listen.
    final controller = StreamController<FindProgress>();
    controller.add(progress);
    return controller.stream;
  }
}

/// Waits for a condition on the real clock, bounded.
///
/// Only ever called inside `tester.runAsync`, where real futures run — see the
/// note at the top of the file.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory root;
  late Directory vault;
  late AppDatabase db;
  late DesktopController desktop;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('musicsync_setup_keys_');
    vault = Directory(p.join(root.path, 'Swayve'));
    final paths = await AppPaths.forRoot(
      Directory(p.join(root.path, 'storage')),
    );
    db = AppDatabase.openInMemory();
    desktop = DesktopController(
      database: db,
      library: LibraryStore(db),
      identity: const DeviceIdentity(id: 'pc', name: 'Test Mac'),
      paths: paths,
    );
    // Pinned inside the temp directory for `setup_flow_test.dart`'s reason:
    // left to suggest one itself the controller picks a real folder on this
    // machine, and a test that moves files there writes to somebody's actual
    // disk.
    desktop.adoptSandbox(vault.path);
  });

  tearDown(() {
    desktop.dispose();
    root.deleteSync(recursive: true);
  });

  MusicPlace place(String name, int count) {
    final folder = Directory(p.join(root.path, name))..createSync();
    for (var i = 0; i < count; i++) {
      File(
        p.join(folder.path, 'song $i.mp3'),
      ).writeAsBytesSync(List<int>.filled(2048, i & 0xff));
    }
    return MusicPlace(
      path: folder.path,
      fileCount: count,
      totalBytes: count * 2048,
      kind: MusicPlaceKind.known,
    );
  }

  /// The screen, under a navigator that records whether it was left.
  ///
  /// A real `Navigator` rather than a stub because Escape's answer in two of
  /// the four stages is `maybePop`, and what has to be proven is that the
  /// route actually goes — not that a callback was reached.
  Future<SetupController> pump(
    WidgetTester tester, {
    required List<MusicPlace> found,
    bool hold = false,
  }) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final setup = SetupController(
      desktop: desktop,
      database: db,
      finder: _HeldFinder(found, hold: hold),
    );
    addTearDown(setup.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        ChangeNotifierProvider<SetupController>.value(
                          value: setup,
                          child: const SetupScreen(),
                        ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return setup;
  }

  testWidgets('Escape leaves the flow when there is nothing to cancel', (
    tester,
  ) async {
    await pump(tester, found: []);
    expect(find.byType(SetupScreen), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(SetupScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('Escape stops a running sweep instead of leaving', (
    tester,
  ) async {
    final setup = await pump(tester, found: [place('a', 12)], hold: true);

    unawaited(setup.sweep());
    await tester.pump();
    expect(setup.isSweeping, isTrue);

    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      // `stopSweep` awaits the subscription's own `cancel()`, which is stream
      // plumbing rather than widget work — the real zone, like the plan above.
      await _until(() => !setup.isSweeping);
    });
    // Pumped rather than settled: a sweep in progress draws an indeterminate
    // progress indicator, and `pumpAndSettle` waits for animations to stop,
    // which one that repeats forever never does.
    await tester.pump();

    // Cancelled, and still here. Apple's own order — Escape cancels what is
    // running before it dismisses what is showing — and a sweep of a whole
    // drive is precisely the long operation somebody wants a key for.
    expect(setup.isSweeping, isFalse);
    expect(find.byType(SetupScreen), findsOneWidget);
  });

  testWidgets('Return does nothing while nothing is chosen', (tester) async {
    final found = place('a', 12);
    final setup = await pump(tester, found: [found]);
    await setup.sweep();
    await tester.pumpAndSettle();

    // A sweep selects everything it found, so getting to "nothing chosen"
    // means turning the one result off — which is a state somebody reaches by
    // unticking the last box, and the state the Continue button is greyed in.
    setup.toggle(found);
    await tester.pumpAndSettle();
    expect(setup.chosen, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    // The stage's Continue button is disabled in this state, so Return has to
    // be too. A Return that moved on regardless is the keyboard reaching a
    // stage the pointer cannot get to — the specific failure this pairing
    // exists to prevent.
    expect(setup.stage, SetupStage.find);
  });

  testWidgets('Return continues once something is chosen', (tester) async {
    final found = place('a', 12);
    final setup = await pump(tester, found: [found]);
    await setup.sweep();
    await tester.pumpAndSettle();

    // Selected by the sweep itself, which is the ordinary state somebody
    // arrives in rather than one this test has to arrange.
    expect(setup.chosen, isNotEmpty);

    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // Return starts a plan that reads the folders. See the note at the top
      // of the file: it is real I/O and needs the real clock.
      await _until(() => setup.stage == SetupStage.consent);
    });
    await tester.pumpAndSettle();

    expect(setup.stage, SetupStage.consent);
  });

  testWidgets('Escape from the consent stage goes back rather than out', (
    tester,
  ) async {
    final found = place('a', 12);
    final setup = await pump(tester, found: [found]);
    await setup.sweep();
    await tester.pumpAndSettle();
    await tester.runAsync(() => setup.review());
    await tester.pumpAndSettle();
    expect(setup.stage, SetupStage.consent);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // A stage back, not out of the flow: consent is the middle of a decision
    // somebody has already put work into, and the view's own corner offers
    // exactly this.
    expect(setup.stage, SetupStage.find);
    expect(find.byType(SetupScreen), findsOneWidget);
  });

  testWidgets('the content stops at the measure the rest of the app uses', (
    tester,
  ) async {
    await pump(tester, found: []);

    // Setup runs before the shell exists, so nothing had ever wrapped it in
    // the constraint every other screen inherits, and the found-folders list
    // ran the full width of the window with one word on each line.
    final box = tester.renderObject<RenderBox>(
      find.descendant(
        of: find.byType(SetupScreen),
        matching: find.byType(Scaffold),
      ),
    );
    final stage = tester.renderObject<RenderBox>(
      find.descendant(
        of: find.byType(SetupScreen),
        matching: find.byType(Column).first,
      ),
    );

    expect(stage.size.width, lessThan(box.size.width));
  });
}
