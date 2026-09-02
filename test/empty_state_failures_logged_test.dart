import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:path/path.dart' as p;

/// Failures on the computer that used to reach nobody at all.
///
/// [DesktopController.warning] is a string, and until Beta 1 it was a string no
/// widget in the product read. Nine separate `catch` blocks wrote a carefully
/// worded sentence into it and that was the end of them — on the one machine
/// that owns everybody's music, a folder that vanished, a watcher that died and
/// a scan that threw were all equally invisible, and invisible in a way that
/// did not survive the app being closed either.
///
/// These tests do not claim the warnings are *shown*. They claim the weaker
/// thing that actually had to be true before a beta: that a caught failure on
/// the desktop leaves evidence somewhere a diagnostics export can find it, and
/// that routing it there did not cost the sentence a person would be shown.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController controller;

  setUp(() async {
    Log.resetForTest();
    sandbox = Directory.systemTemp.createTempSync('musicsync_warned_');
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
    db.dispose();
    sandbox.deleteSync(recursive: true);
    Log.resetForTest();
  });

  /// The events this run produced, newest first.
  List<LogEvent> warnings() => Log.recent(minimum: LogLevel.warn);

  test('a music folder that is gone is written down, not just noted', () async {
    await controller.setMusicFolder(p.join(sandbox.path, 'not-here'));

    // The person's half is unchanged: whatever eventually reads this field
    // still gets the sentence it always should have had.
    expect(controller.warning, 'That folder no longer exists.');

    // The developer's half is the part that did not exist. One clause, filed
    // under the subsystem somebody scanning a log would look in.
    final logged = warnings();
    expect(logged, isNotEmpty, reason: 'the failure reached no log at all');
    expect(logged.first.message, 'Music folder is gone');
    expect(logged.first.subsystem, LogSubsystem.storage);
  });

  test(
    'intake asked for before a library has a home is written down',
    () async {
      final batch = await controller.bringIn(
        places: const [],
        mode: IntakeMode.copy,
      );

      expect(batch, isNull);
      expect(
        controller.warning,
        'Choose where your library should live first.',
      );

      final logged = warnings();
      expect(logged, isNotEmpty);
      expect(
        logged.first.message,
        'Intake asked for before a library folder was chosen',
      );
    },
  );

  test('nothing is logged when nothing went wrong', () async {
    final music = Directory(p.join(sandbox.path, 'music'))..createSync();
    File(
      p.join(music.path, 'song.mp3'),
    ).writeAsBytesSync(List<int>.filled(2048, 7));

    await controller.setMusicFolder(music.path);

    // A scan that reads a folder it can read is not an event. This is the
    // property that keeps the log worth reading: if an ordinary startup filled
    // it with warnings, the one that mattered would be lost in them.
    expect(controller.warning, isNull);
    expect(warnings(), isEmpty);
  });
}
