@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/desktop/intake/intake_service.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:music_sync/features/setup/intake_progress_view.dart';
import 'package:music_sync/features/setup/setup_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// Whether somebody watching an intake can tell it is happening.
///
/// The screen next door was already careful â€” a bar drawn from bytes, a rate,
/// a feed of files as they settle â€” and for the whole of a five-minute transfer
/// it showed none of it, because nothing ever rebuilt it. `SetupController`
/// cannot notify during a run: the run is one long `await` inside `begin()`.
/// Everything that moves is on `IntakeService`, which publishes ten times a
/// second to listeners the screen did not have.
///
/// So there are two failures being guarded here, and they are not the same one:
///
/// * The service saying nothing while it works â€” no phase, no progress object
///   at all until a batch exists, which is minutes into a large library.
/// * The screen not listening to the service that is saying it.
///
/// Either one on its own produces exactly the reported symptom: a window that
/// sits still while the disk works.
void main() {
  late Directory root;
  late Directory sandbox;
  late Directory music;
  late AppDatabase db;
  late IntakeService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('musicsync_vis_');
    sandbox = Directory(p.join(root.path, 'library'))..createSync();
    music = Directory(p.join(root.path, 'somewhere'))..createSync();
    db = AppDatabase.openInMemory();
    service = IntakeService(db: db);
  });

  tearDown(() {
    service.dispose();
    db.dispose();
    try {
      root.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle for a moment after the last close.
    }
  });

  void seed(int count, {int bytes = 4096}) {
    for (var i = 0; i < count; i++) {
      File(p.join(music.path, 'song $i.mp3'))
          .writeAsBytesSync(List<int>.filled(bytes + i, i & 0xff));
    }
  }

  MusicPlace placeOf(Directory directory) => MusicPlace(
        path: directory.path,
        fileCount: 0,
        totalBytes: 0,
        kind: MusicPlaceKind.chosen,
      );

  group('the service says what it is doing', () {
    test('it is running, and reporting, before there is a batch', () async {
      seed(4);

      final beforeBatch = <IntakeProgress>[];
      service.addListener(() {
        final now = service.progress;
        if (now != null && now.batch.isEmpty) beforeBatch.add(now);
      });

      expect(service.progress, isNull, reason: 'nothing has been asked for');

      await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      // The walk is where a large library spends its first stretch, and it used
      // to be invisible: `progress` was null until the plan had been written
      // down, so the screen had nothing to draw but a spinner.
      expect(beforeBatch, isNotEmpty);
      expect(beforeBatch.first.phase, IntakePhase.preparing);
      expect(beforeBatch.every((p) => p.phase == IntakePhase.preparing), isTrue);

      // And the count is published while the phase it belongs to is still the
      // one being drawn. Updates during the walk go through the same ten-a-
      // second coalescer as everything else, so without a deliberate flush at
      // the end the final figure would be overwritten by the phase change
      // before any screen had seen it — which on a fast folder means the
      // number never appears at all.
      expect(beforeBatch.last.foundFiles, 4);
    });

    test('every phase is announced, in order', () async {
      seed(4);

      final phases = <IntakePhase>[];
      service.addListener(() {
        final now = service.progress;
        if (now == null) return;
        if (phases.isEmpty || phases.last != now.phase) phases.add(now.phase);
      });

      await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(
        phases,
        containsAllInOrder([
          IntakePhase.preparing,
          IntakePhase.checking,
          IntakePhase.transferring,
          IntakePhase.indexing,
        ]),
      );
    });

    test('a run with nothing to do stops running again', () async {
      // No files, so no batch is ever opened. The flags this sets on the way in
      // have to come back off, or the next attempt is refused with "an intake
      // is already running" and the screen is stuck on a phase forever.
      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(batch, isNull);
      expect(service.isRunning, isFalse);

      // And it can be asked again.
      seed(1);
      expect(
        await service.start(
          places: [placeOf(music)],
          mode: IntakeMode.copy,
          sandboxPath: sandbox.path,
        ),
        isNotNull,
      );
    });

    test('a cancelled run still finishes reporting', () async {
      // Stop leaves the service idle and the phase settled, so the screen shows
      // an outcome rather than a transfer that never ends. The flags set on the
      // way in have to come off on every path out, not just the happy one.
      seed(6, bytes: 64 * 1024);
      service.afterCopy = (_) => service.cancel();

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(batch!.state, IntakeState.cancelled);
      expect(service.isRunning, isFalse);
      expect(service.progress!.currentPath, isNull);
      expect(service.progress!.currentBytes, 0);
    });
  });

  group('the screen draws the phase it is in', () {
    late AppDatabase visibilityDb;
    late LibraryStore visibilityLibrary;

    setUp(() {
      visibilityDb = AppDatabase.openInMemory();
      visibilityLibrary = LibraryStore(visibilityDb)..reload();
    });

    tearDown(() => visibilityDb.dispose());

    IntakeBatch batchOf(IntakeState state) => IntakeBatch(
          id: 'b1',
          mode: IntakeMode.copy,
          state: state,
          roots: const [r'D:\Music'],
          startedAt: DateTime(2026, 8, 14),
          totalFiles: 100,
          totalBytes: 100 << 20,
          doneFiles: 0,
          doneBytes: 0,
        );

    IntakeProgress progressIn(
      IntakePhase phase, {
      int found = 0,
      String? current,
      int currentBytes = 0,
      int currentTotalBytes = 0,
    }) =>
        IntakeProgress(
          batch: 'b1',
          phase: phase,
          foundFiles: found,
          mode: IntakeMode.copy,
          startedAt: DateTime(2026, 8, 14),
          totalFiles: 100,
          totalBytes: 100 << 20,
          doneFiles: 0,
          doneBytes: 0,
          duplicateFiles: 0,
          failedFiles: 0,
          skippedFiles: 0,
          currentPath: current,
          currentBytes: currentBytes,
          currentTotalBytes: currentTotalBytes,
        );

    Future<void> pump(
      WidgetTester tester, {
      required IntakeProgress progress,
      IntakeState state = IntakeState.running,
      bool indexing = false,
      int indexed = 0,
      int indexTotal = 0,
    }) async {
      tester.view.physicalSize = const Size(1100, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              // The outcome screen reads the library's own shape once a run
              // is done — see `intake_progress_test.dart`'s host for the
              // same wiring.
              child: ChangeNotifierProvider<LibraryStore>.value(
                value: visibilityLibrary,
                child: IntakeProgressView(
                  batch: batchOf(state),
                  progress: progress,
                  destination: r'D:\Swayve',
                  indexing: indexing,
                  indexedFiles: indexed,
                  indexTotal: indexTotal,
                  onStop: () {},
                  onDone: () {},
                  onUndo: null,
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('counting says what it is counting and how far it has got',
        (tester) async {
      await pump(
        tester,
        progress: progressIn(IntakePhase.preparing, found: 3481),
      );

      expect(find.text('Looking through the folders you chose.'), findsOneWidget);
      expect(find.text('3481 songs found so far'), findsOneWidget);
      // No percentage, because there is nothing yet to be a percentage of.
      // A bar at zero here would be claiming a total that has not been counted.
      expect(find.text('0%'), findsNothing);
      expect(find.textContaining('Nothing has been moved yet'), findsOneWidget);
    });

    testWidgets('a large file shows its own progress, not just the library\'s',
        (tester) async {
      // The moment the screen looks stuck: the main bar is drawn from the whole
      // library, so one 60 MB track moves it by a hair and then holds it there
      // for several seconds. This line is what is visibly climbing meanwhile.
      await pump(
        tester,
        progress: progressIn(
          IntakePhase.transferring,
          current: r'D:\Music\In Rainbows\07 Reckoner.flac',
          currentBytes: 24 << 20,
          currentTotalBytes: 60 << 20,
        ),
      );

      expect(find.text(r'D:\Music\In Rainbows\07 Reckoner.flac'), findsOneWidget);
      expect(find.text('24.0 MB of 60.0 MB'), findsOneWidget);
    });

    testWidgets('checking says why it is taking a moment', (tester) async {
      await pump(tester, progress: progressIn(IntakePhase.checking));

      expect(find.text('Checking what your library already has.'),
          findsOneWidget);
      expect(find.textContaining('brought in twice'), findsOneWidget);
    });

    testWidgets('the scan afterwards is part of the same screen',
        (tester) async {
      // The transfer is over and the app is reading its own folder. This used
      // to say "YOUR MUSIC IS HERE" over a button, while the disk went on
      // working for another two minutes.
      await pump(
        tester,
        progress: progressIn(IntakePhase.indexing),
        state: IntakeState.done,
        indexing: true,
        indexed: 120,
        indexTotal: 400,
      );

      expect(find.text('SETTING UP\nYOUR LIBRARY.'), findsOneWidget);
      expect(find.text('Reading your library.'), findsOneWidget);
      expect(find.text('120 of 400 songs'), findsOneWidget);
      expect(find.textContaining('already where it belongs'), findsOneWidget);
      expect(find.text('Tidy up my library'), findsNothing);
    });

    testWidgets('and gives way to the outcome once it is genuinely done',
        (tester) async {
      await pump(
        tester,
        progress: progressIn(IntakePhase.indexing),
        state: IntakeState.done,
      );

      expect(find.text('YOUR MUSIC\nIS HERE.'), findsOneWidget);
      expect(find.text('Tidy up my library'), findsOneWidget);
    });
  });

  group('the screen is wired to what moves', () {
    test('the setup controller passes on the run it is not doing itself',
        () async {
      // The regression the whole file exists for, at the level it lives at.
      //
      // `SetupController.begin()` is one long await: nothing it owns changes
      // between the transfer starting and the transfer ending, and `_batch` is
      // null throughout. A screen watching only this object is therefore built
      // exactly twice, however many minutes pass in between â€” and the live
      // numbers it reads off the intake service are read into a widget nothing
      // will repaint. That is what "no proper progress screen" was.
      //
      // Counted rather than eyeballed: two notifications is the broken shape,
      // and the service alone publishes ten a second.
      final paths =
          await AppPaths.forRoot(Directory(p.join(root.path, 'storage')));
      final library = LibraryStore(db);
      final desktop = DesktopController(
        database: db,
        library: library,
        identity: const DeviceIdentity(id: 'pc', name: 'Test PC'),
        paths: paths,
      );
      addTearDown(desktop.dispose);
      await desktop.adoptSandbox(sandbox.path);

      final setup = SetupController(desktop: desktop, database: db);
      addTearDown(setup.dispose);

      seed(12, bytes: 64 * 1024);

      var notifications = 0;
      setup.addListener(() => notifications++);

      // Straight to the transfer, without the sweep: what is under test is
      // whether news of the run reaches this object, not how places are found.
      await desktop.bringIn(places: [placeOf(music)], mode: IntakeMode.copy);

      expect(
        notifications,
        greaterThan(2),
        reason: 'the run published nothing this controller passed on, so a '
            'screen watching it would have been built once and left',
      );
    });

  });
}
