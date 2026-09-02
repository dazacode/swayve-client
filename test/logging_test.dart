import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/diagnostics/crash_reporter.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:path/path.dart' as p;

/// The logger, against a real directory on a real disk.
///
/// Two properties are being defended here and they pull in opposite
/// directions. The first is that the log must hold enough to diagnose a bug
/// somebody else hit — hence the ring, the file, the rotation and the crash
/// context. The second is that it must never be the reason the app misbehaves
/// — hence the unwritable-directory test, which is the one test in this file
/// that would have caught the worst possible bug in it.
///
/// Rotation is tested by actually rotating: the ceiling is written past with
/// real bytes rather than by reaching in and setting a size, because the thing
/// that can break is the rename-and-delete dance on a platform where a file is
/// still open, and only real files can be wrong about that.
void main() {
  late Directory sandbox;

  setUp(() {
    Log.resetForTest();
    CrashReporter.resetForTest();
    sandbox = Directory.systemTemp.createTempSync('swayve_log_');
  });

  tearDown(() {
    Log.resetForTest();
    CrashReporter.resetForTest();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // A file the platform still holds open is not this test's problem.
    }
  });

  group('the ring', () {
    test('keeps events in the order they happened', () {
      Log.info(LogSubsystem.app, 'first');
      Log.warn(LogSubsystem.playback, 'second');

      expect(Log.events.map((e) => e.message), ['first', 'second']);
      expect(Log.events.first.subsystem, LogSubsystem.app);
    });

    test('never grows past its capacity, and evicts the oldest', () {
      for (var i = 0; i < Log.ringCapacity + 25; i++) {
        Log.info(LogSubsystem.app, 'event $i');
      }

      final events = Log.events;
      expect(events, hasLength(Log.ringCapacity));
      expect(
        events.first.message,
        'event 25',
        reason: 'The first 25 must have been evicted, oldest first.',
      );
      expect(events.last.message, 'event ${Log.ringCapacity + 24}');
    });

    test('counts are session totals, not what is left in the ring', () {
      for (var i = 0; i < Log.ringCapacity + 10; i++) {
        Log.info(LogSubsystem.app, 'event $i');
      }
      Log.warn(LogSubsystem.app, 'a warning');

      expect(Log.counts[LogLevel.info], Log.ringCapacity + 10);
      expect(Log.counts[LogLevel.warn], 1);
      expect(
        Log.counts[LogLevel.fatal],
        0,
        reason: 'Every level is present so a caller never null-checks.',
      );
    });
  });

  group('verbose', () {
    test('drops debug events at the door by default', () {
      Log.debug(LogSubsystem.scanner, 'read a tag');
      expect(Log.events, isEmpty);
      expect(Log.counts[LogLevel.debug], 0);
    });

    test('keeps them once it is on', () {
      Log.verbose = true;
      Log.debug(LogSubsystem.scanner, 'read a tag');
      expect(Log.events.single.message, 'read a tag');
    });
  });

  group('reading back', () {
    test('recent is newest first and honours the minimum level', () {
      Log.info(LogSubsystem.app, 'noise');
      Log.warn(LogSubsystem.network, 'a warning');
      Log.error(LogSubsystem.playback, 'a failure');

      final recent = Log.recent();
      expect(recent.map((e) => e.message), ['a failure', 'a warning']);

      expect(Log.recent(minimum: LogLevel.error).map((e) => e.message), [
        'a failure',
      ]);
      expect(Log.recent(limit: 1).single.message, 'a failure');
    });

    test('last answers "the newest failure in this subsystem"', () {
      Log.error(LogSubsystem.playback, 'first failure');
      Log.warn(LogSubsystem.playback, 'only a warning');
      Log.error(LogSubsystem.playback, 'second failure');
      Log.error(LogSubsystem.network, 'a network failure');

      expect(Log.last(LogSubsystem.playback)!.message, 'second failure');
      expect(
        Log.last(LogSubsystem.playback, minimum: LogLevel.warn)!.message,
        'second failure',
      );
      expect(Log.last(LogSubsystem.sync), isNull);
    });
  });

  group('what an event carries', () {
    test('data and errors are redacted before they are stored', () {
      Log.warn(
        LogSubsystem.network,
        'Pairing failed',
        data: {'host': '192.168.1.42', 'token': 'abc123'},
        error: const SocketException('failed for 10.0.0.5'),
      );

      final event = Log.events.single;
      expect(event.data!['host'], '«ip»');
      expect(event.data!['token'], '«redacted»');
      expect(event.error, contains('«ip»'));
      expect(event.error, contains('SocketException'));
    });

    test('a stack is kept for errors and dropped below them', () {
      Log.warn(LogSubsystem.app, 'a warning', error: 'x');
      expect(Log.events.single.stack, isNull);

      Log.resetForTest();
      Log.error(LogSubsystem.app, 'a failure', stack: StackTrace.current);
      expect(Log.events.single.stack, isNotNull);
    });

    test('a long stack is trimmed and says how much went', () {
      final long = StackTrace.fromString(
        List.generate(
          60,
          (i) => '#$i      frame$i (package:x/x.dart:1:1)',
        ).join('\n'),
      );
      Log.error(LogSubsystem.app, 'a failure', stack: long);

      final stack = Log.events.single.stack!;
      expect('\n'.allMatches(stack).length, Log.stackFrameLimit);
      expect(stack, contains('… 40 more frames'));
      expect(stack, isNot(contains('frame21 ')));
    });
  });

  group('the file sink', () {
    test('writes the ring it inherited, then everything after it', () async {
      Log.info(LogSubsystem.app, 'before the sink existed');
      await Log.attachFile(sandbox);
      Log.info(LogSubsystem.app, 'after the sink existed');
      await Log.flush();

      final text = await Log.readFile();
      expect(text, contains('before the sink existed'));
      expect(text, contains('after the sink existed'));
      expect(
        text,
        contains('=== session '),
        reason: 'The clock column only means something under a dated header.',
      );
      expect(File(p.join(sandbox.path, 'swayve.log')).existsSync(), isTrue);
    });

    test('an error does not wait for the flush timer', () async {
      await Log.attachFile(sandbox);
      Log.error(LogSubsystem.playback, 'could not reach the song');
      await Log.flush();

      final live = File(p.join(sandbox.path, 'swayve.log')).readAsStringSync();
      expect(live, contains('could not reach the song'));
    });

    test(
      'rotates at the ceiling and keeps exactly one previous file',
      () async {
        await Log.attachFile(sandbox);

        // Roughly 900 bytes an event, so this passes 512 KB comfortably and
        // rotates more than once — which is the case that must not leave three
        // files behind.
        final padding = 'x' * 900;
        for (var i = 0; i < 1400; i++) {
          Log.info(LogSubsystem.scanner, 'event $i $padding');
          if (i % 100 == 0) await Log.flush();
        }
        await Log.flush();

        final live = File(p.join(sandbox.path, 'swayve.log'));
        final rotated = File(p.join(sandbox.path, 'swayve.1.log'));
        expect(rotated.existsSync(), isTrue, reason: 'It must have rotated.');
        expect(live.lengthSync(), lessThanOrEqualTo(Log.maxFileBytes * 2));

        final names = sandbox
            .listSync()
            .map((entity) => p.basename(entity.path))
            .where((name) => name.startsWith('swayve'))
            .toList();
        expect(names, unorderedEquals(['swayve.log', 'swayve.1.log']));

        final text = await Log.readFile();
        expect(
          text.indexOf('event 1399'),
          greaterThan(text.indexOf('event 1300')),
          reason: 'readFile puts the rotated file first, so it reads in order.',
        );
      },
    );

    test('clear empties the ring and takes the files with it', () async {
      await Log.attachFile(sandbox);
      Log.error(LogSubsystem.app, 'something to forget');
      await Log.flush();

      await Log.clear();

      expect(Log.events, isEmpty);
      expect(Log.counts[LogLevel.error], 0);
      expect(await Log.readFile(), isEmpty);
    });

    test(
      'readFile is empty rather than throwing when nothing is attached',
      () async {
        Log.info(LogSubsystem.app, 'in memory only');
        expect(await Log.readFile(), isEmpty);
        expect(Log.events, hasLength(1));
      },
    );
  });

  group('it must never take the app down', () {
    test('an unwritable directory costs the file, not the logger', () async {
      // A path under a *file* can never be created, on any platform, which is
      // the most reliable way to make a directory that will not work.
      final blocker = File(p.join(sandbox.path, 'not-a-directory'))
        ..writeAsStringSync('x');
      final impossible = Directory(p.join(blocker.path, 'logs'));

      await expectLater(Log.attachFile(impossible), completes);

      Log.error(LogSubsystem.storage, 'still logging');
      await expectLater(Log.flush(), completes);

      expect(
        Log.events.single.message,
        'still logging',
        reason: 'The ring is the part that must survive a bad disk.',
      );
      expect(await Log.readFile(), isEmpty);
    });

    test('a value whose toString throws does not escape the call', () {
      expect(
        () => Log.warn(
          LogSubsystem.plugin,
          'a plugin misbehaved',
          data: {'thing': const _Hostile()},
        ),
        returnsNormally,
      );
    });
  });

  group('crash capture', () {
    test('a crash reaches the log, the crash file and the count', () async {
      await Log.attachFile(sandbox);
      Log.info(LogSubsystem.playback, 'started a song');
      Log.warn(LogSubsystem.network, 'the library went quiet');

      CrashReporter.report(
        StateError('the queue was empty'),
        StackTrace.current,
        origin: 'zone',
      );

      final text = await CrashReporter.read();
      expect(text, contains('the queue was empty'));
      expect(text, contains('=== crash '));
      expect(await CrashReporter.count(), 1);

      expect(
        Log.last(LogSubsystem.app, minimum: LogLevel.fatal)!.message,
        'Uncaught zone error',
        reason: 'A crash is an event as well as a file.',
      );
    });

    test('the crash file carries the run-up, in order', () async {
      await Log.attachFile(sandbox);
      Log.info(LogSubsystem.playback, 'started a song');
      Log.warn(LogSubsystem.network, 'the library went quiet');

      CrashReporter.report(StateError('boom'), StackTrace.current);
      final text = await CrashReporter.read();

      expect(text, contains('--- leading up to it ---'));
      final started = text.indexOf('started a song');
      final quiet = text.indexOf('the library went quiet');
      expect(started, greaterThan(0));
      expect(
        quiet,
        greaterThan(started),
        reason: 'The context is a story, so it has to be in order.',
      );
    });

    test('what the crash file says is redacted too', () async {
      await Log.attachFile(sandbox);
      CrashReporter.report(
        StateError(r'could not read C:\Users\vie4e\Music\a.flac'),
        StackTrace.current,
      );

      final text = await CrashReporter.read();
      expect(text, contains('…/a.flac'));
      expect(text, isNot(contains('vie4e')));
    });

    test('a crash before there is anywhere to write it is not lost', () async {
      CrashReporter.report(StateError('too early'), StackTrace.current);
      expect(await CrashReporter.read(), contains('too early'));

      await Log.attachFile(sandbox);
      await CrashReporter.read();

      final file = File(p.join(sandbox.path, CrashReporter.fileName));
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), contains('too early'));
    });

    test('clear takes the crashes with it', () async {
      await Log.attachFile(sandbox);
      CrashReporter.report(StateError('boom'), StackTrace.current);
      await CrashReporter.read();

      await CrashReporter.clear();

      expect(await CrashReporter.read(), isEmpty);
      expect(await CrashReporter.count(), 0);
    });

    test('install is idempotent and safe to call with no directory', () {
      // The harness owns FlutterError.onError; putting it back is what keeps
      // the rest of this file reporting its own failures normally.
      final harness = FlutterError.onError;
      addTearDown(() => FlutterError.onError = harness);

      expect(CrashReporter.install, returnsNormally);
      expect(CrashReporter.install, returnsNormally);
    });
  });
}

/// A value of the kind a plugin might hand us on its worst day.
class _Hostile {
  const _Hostile();

  @override
  String toString() => throw StateError('no');
}
