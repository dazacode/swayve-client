import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:path/path.dart' as p;

/// How the controller talks to the interface while a scan runs.
///
/// A scan reports every file it reads. Turning each of those into a listener
/// notification rebuilds the whole window faster than it can paint, so the
/// controller coalesces them — and a scan asked for while one is already
/// running has to be honoured rather than dropped, or music copied in during
/// the startup scan stays invisible.
void main() {
  late Directory sandbox;
  late Directory music;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController controller;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_notify_');
    music = Directory(p.join(sandbox.path, 'music'))..createSync();
    final paths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'storage')),
    );

    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    controller = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
      paths: paths,
    );
  });

  tearDown(() {
    controller.dispose();
    sandbox.deleteSync(recursive: true);
  });

  void seed(int count) {
    for (var i = 0; i < count; i++) {
      File(
        p.join(music.path, 'track $i.mp3'),
      ).writeAsBytesSync(List<int>.filled(2048, i & 0xff));
    }
  }

  test('a scan notifies far less often than it reads files', () async {
    seed(200);

    var notifications = 0;
    controller.addListener(() => notifications++);

    await controller.setMusicFolder(music.path);

    expect(library.trackCount, 200, reason: 'the library should be indexed');
    // Two hundred files would once have meant at least forty notifications and
    // a full window rebuild for each. The exact number depends on how long the
    // scan takes, so this asserts the order of magnitude, not a fixed count.
    expect(
      notifications,
      lessThan(40),
      reason: 'progress notifications were not coalesced ($notifications sent)',
    );
  });

  test('the finished count is published once the scan ends', () async {
    seed(5);

    var sawFinalCount = false;
    library.addListener(() {
      if (library.trackCount == 5) sawFinalCount = true;
    });

    await controller.setMusicFolder(music.path);

    expect(
      sawFinalCount,
      isTrue,
      reason: 'the library never announced the imported tracks',
    );
    expect(controller.isScanning, isFalse);
  });

  test(
    'a rescan asked for mid-scan runs afterwards instead of vanishing',
    () async {
      seed(40);
      await controller.setMusicFolder(music.path);

      // Count the passes rather than the files: the point is that the second
      // request is honoured at all, not which pass happens to notice a file.
      var scansStarted = 0;
      var wasScanning = false;
      controller.addListener(() {
        if (controller.isScanning && !wasScanning) scansStarted++;
        wasScanning = controller.isScanning;
      });

      // `rescan` marks itself busy before its first await, so by the time this
      // future is handed back a scan is genuinely in flight.
      final inFlight = controller.rescan();
      expect(controller.isScanning, isTrue);

      // What the folder watcher does when an album is copied in mid-scan.
      // Content distinct from every seeded file: identity follows bytes, so a
      // duplicate would be adopted as the same track rather than a new one.
      File(
        p.join(music.path, 'late arrival.mp3'),
      ).writeAsBytesSync(List<int>.filled(4096, 0xab));
      await controller.rescan(reason: ScanReason.watcher);

      await inFlight;
      // The queued pass is launched from the first one's tail, so let it finish.
      while (controller.isScanning) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(scansStarted, 2, reason: 'the queued rescan never ran');
      expect(
        library.trackCount,
        41,
        reason: 'the file added mid-scan was never picked up',
      );
    },
  );
}
