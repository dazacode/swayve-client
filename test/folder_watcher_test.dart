import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/desktop/watcher/folder_watcher.dart';
import 'package:path/path.dart' as p;

/// The watcher's job is to notice music appearing and ask for one scan. These
/// cover the case that breaks that: intake, which fills the watched folder with
/// thousands of files on purpose and must not have a scan started underneath it.
void main() {
  late Directory folder;
  late FolderWatcher watcher;
  var scans = 0;

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('musicsync_watch_');
    scans = 0;
    watcher = FolderWatcher(
      // Far below the three seconds the app runs with, so the suite stays
      // quick — but comfortably above the latency the platform's own change
      // notifications are coalesced at. macOS delivers FSEvents in batches of
      // its own choosing, and at 80ms a burst of twenty files arrived either
      // side of the quiet period and asked for two scans. That is the platform
      // behaving normally, not the debounce failing.
      quietPeriod: const Duration(milliseconds: 400),
      onChanged: () async => scans++,
    );
  });

  tearDown(() async {
    await watcher.stop();
    folder.deleteSync(recursive: true);
  });

  /// Long enough for the watcher to have settled and fired if it were going to.
  ///
  /// Three times the quiet period: one to collect the burst, one to expire, and
  /// one spare for a loaded CI runner.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 1200));

  /// Starts watching and waits for the watcher to actually be listening.
  ///
  /// `DirectoryWatcher` takes a moment to attach to the filesystem, and a file
  /// written inside that window is genuinely missed. It does not matter in the
  /// app — watching starts at launch, and music arrives later — but a test that
  /// writes the instant `watch` returns is racing the setup rather than
  /// exercising the watcher.
  Future<void> start() async {
    await watcher.watch(folder.path);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  void drop(String name) =>
      File(p.join(folder.path, name)).writeAsBytesSync([1, 2, 3]);

  test('a song appearing asks for one scan', () async {
    await start();
    drop('song.mp3');
    await settle();

    expect(scans, 1);
  });

  test('a burst of songs still asks for one scan', () async {
    await start();
    for (var i = 0; i < 20; i++) {
      drop('song$i.mp3');
    }
    await settle();

    expect(scans, 1);
  });

  test('nothing is scanned while suspended', () async {
    await start();
    watcher.suspend();

    for (var i = 0; i < 20; i++) {
      drop('song$i.mp3');
    }
    await settle();

    expect(watcher.isSuspended, isTrue);
    expect(scans, 0);
  });

  test('resuming does not fire for what it deliberately ignored', () async {
    // The changes made under suspension are genuinely unobserved — the caller
    // promised to rescan itself. Firing here would produce a second scan
    // behind theirs, over the same files, for nothing.
    await start();
    watcher.suspend();
    drop('song.mp3');
    await settle();
    watcher.resume();
    await settle();

    expect(scans, 0);
  });

  test('a change after resuming is noticed again', () async {
    await start();
    watcher.suspend();
    drop('during.mp3');
    await settle();
    watcher.resume();

    drop('after.mp3');
    await settle();

    expect(scans, 1);
  });

  test('two suspensions need two resumes', () async {
    // Otherwise the first of two overlapping operations to finish speaks for
    // both, and the second one runs with a scan racing it after all.
    await start();
    watcher
      ..suspend()
      ..suspend()
      ..resume();

    expect(watcher.isSuspended, isTrue);
    drop('song.mp3');
    await settle();
    expect(scans, 0);

    watcher.resume();
    expect(watcher.isSuspended, isFalse);
  });

  test('an unbalanced resume does not go negative', () async {
    // A stray resume must not leave the counter below zero, where the next
    // suspend would be silently cancelled out.
    await start();
    watcher
      ..resume()
      ..resume()
      ..suspend();

    expect(watcher.isSuspended, isTrue);
    drop('song.mp3');
    await settle();
    expect(scans, 0);
  });

  test('a pending scan is dropped when a suspension arrives', () async {
    // The race that matters: a file lands, the quiet period starts counting,
    // and intake begins before it elapses. The queued scan has to go with it.
    await start();
    drop('song.mp3');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    watcher.suspend();
    await settle();

    expect(scans, 0);
  });
}
