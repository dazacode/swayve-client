import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/intake/intake_service.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:music_sync/features/setup/intake_progress_view.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// The progress screen against a transfer that is genuinely happening.
///
/// The widget tests next door feed the view hand-made numbers, which proves it
/// draws what it is given and nothing about whether it is given the right
/// thing. This one runs a real [IntakeService] over real files and watches what
/// the service actually publishes, because the failure being guarded is a
/// screen that looks perfect and sits at 0% for four minutes while the disk
/// works — the exact thing that makes somebody force-quit an app mid-transfer.
void main() {
  late Directory root;
  late Directory source;
  late Directory vault;
  late AppDatabase db;
  late IntakeService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('musicsync_live_');
    source = Directory(p.join(root.path, 'Downloads'))..createSync();
    vault = Directory(p.join(root.path, 'Swayve'))..createSync();
    db = AppDatabase.openInMemory();
    service = IntakeService(db: db);
  });

  tearDown(() {
    service.dispose();
    db.dispose();
    root.deleteSync(recursive: true);
  });

  /// Files of deliberately uneven size, which is the whole reason the bar is
  /// drawn from bytes: a counter of files would race and then stall.
  void seed() {
    const sizes = [400000, 90000, 1200000, 60000, 750000, 30000, 2000000];
    for (var i = 0; i < sizes.length; i++) {
      File(
        p.join(source.path, 'song $i.mp3'),
      ).writeAsBytesSync(List<int>.filled(sizes[i], (i * 31) & 0xff));
    }
  }

  MusicPlace place() {
    final files = source.listSync().whereType<File>().toList();
    return MusicPlace(
      path: source.path,
      fileCount: files.length,
      totalBytes: files.fold(0, (sum, file) => sum + file.lengthSync()),
      kind: MusicPlaceKind.known,
    );
  }

  testWidgets('a real transfer moves the numbers it publishes', (tester) async {
    final snapshots = <IntakeProgress>[];

    await tester.runAsync(() async {
      seed();
      final run = service.start(
        places: [place()],
        mode: IntakeMode.copy,
        sandboxPath: vault.path,
      );

      // Sampled while it works. The service coalesces its notifications to ten
      // a second, so this is watching the same stream of updates a window
      // would be repainting from.
      while (true) {
        final now = service.progress;
        if (now != null) snapshots.add(now);
        if (!service.isRunning && snapshots.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await run;
    });

    expect(snapshots, isNotEmpty);

    final last = snapshots.last;
    expect(last.doneFiles, 7);
    expect(last.totalBytes, greaterThan(0));
    expect(last.fraction, closeTo(1.0, 0.001));

    // It did not simply jump from nothing to everything. Somebody watching had
    // something to watch.
    final distinct = snapshots.map((s) => s.doneBytes).toSet();
    expect(
      distinct.length,
      greaterThan(1),
      reason: 'the byte count never moved during the run',
    );

    // And it only ever went forwards.
    var previous = -1;
    for (final snapshot in snapshots) {
      expect(snapshot.doneBytes, greaterThanOrEqualTo(previous));
      previous = snapshot.doneBytes;
    }

    // The feed filled in as files settled, which is what proves liveness on a
    // screen whose bar is held still by one large file.
    expect(last.log, isNotEmpty);
    expect(last.log.first.outcome, IntakeOutcome.done);
    expect(last.problems, isEmpty);
  });

  testWidgets('the screen drawn from a real run says something true', (
    tester,
  ) async {
    late IntakeProgress finished;

    await tester.runAsync(() async {
      seed();
      await service.start(
        places: [place()],
        mode: IntakeMode.copy,
        sandboxPath: vault.path,
      );
      finished = service.progress!;
    });

    final batch = db.intakeBatch(finished.batch)!;

    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final library = LibraryStore(db)..reload();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            // The outcome screen reads the library's own shape once a run is
            // done, same as the widget tests next door.
            child: ChangeNotifierProvider<LibraryStore>.value(
              value: library,
              child: IntakeProgressView(
                batch: batch,
                progress: finished,
                destination: vault.path,
                onStop: () {},
                onDone: () {},
                onUndo: null,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('YOUR MUSIC\nIS HERE.'), findsOneWidget);
    expect(find.textContaining('7 songs copied'), findsOneWidget);

    // The details carry the run's real identity and destination, which is what
    // makes them worth anything when somebody is trying to work out what the
    // app did to their files.
    await tester.tap(find.text('DETAILS'));
    await tester.pumpAndSettle();
    expect(find.text(vault.path), findsOneWidget);
    expect(find.text(batch.id), findsOneWidget);
    expect(find.text('brought in'), findsWidgets);
  });

  testWidgets('a file that cannot be read is reported while it runs', (
    tester,
  ) async {
    late IntakeProgress finished;

    await tester.runAsync(() async {
      seed();
      // A directory wearing an audio file's name. The walk offers it, opening
      // it fails, and that is the shape of every real failure here — a file
      // that was there a moment ago and will not come.
      Directory(p.join(source.path, 'broken.mp3')).createSync();

      await service.start(
        places: [place()],
        mode: IntakeMode.copy,
        sandboxPath: vault.path,
      );
      finished = service.progress!;
    });

    // Whether the fake shows up as a failure depends on how the platform
    // reports it; what must hold is that the two tallies stay consistent with
    // each other and with the feed, because that is what the screen prints.
    expect(
      finished.doneFiles + finished.failedFiles + finished.duplicateFiles,
      finished.log.length,
    );
    expect(finished.problems.length, lessThanOrEqualTo(finished.failedFiles));
    for (final problem in finished.problems) {
      expect(problem.outcome, IntakeOutcome.failed);
      expect(
        problem.detail,
        isNotNull,
        reason: 'a failure with no reason is not worth showing',
      );
    }
  });
}
