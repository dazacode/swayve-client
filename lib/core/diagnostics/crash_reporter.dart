import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../app_info.dart';
import 'log.dart';
import 'log_event.dart';
import 'redaction.dart';

/// The four ways this app can die, written down before it does.
///
/// ## Why this exists at all
///
/// Before Beta 1 a crash left no evidence. `main()` caught startup failures
/// and showed a friendly screen, but a framework exception, an uncaught async
/// error or a failure on a background isolate was gone the moment the process
/// ended — which on a phone somebody else is holding means gone for good. The
/// tester says "it closed", and that is the whole bug report.
///
/// ## Why the crashes are not just log events
///
/// They *are* also log events — every crash goes through [Log.fatal] so it
/// shows up in the event stream and in the counts, where the Diagnostics
/// screen can see it. But they get their own file as well, for two reasons.
/// The event log rotates, so a crash from twenty minutes and ten thousand
/// events ago is already gone; crashes are rare enough to keep all of them.
/// And a crash on its own is rarely readable — what makes it diagnosable is
/// the run-up — so each entry here carries the last [_contextEvents] events
/// after it, in order, as the story of how the app got there. That is a
/// deliberate duplication of bytes in exchange for a file that explains
/// itself.
///
/// ## The four sources
///
/// [FlutterError.onError] catches synchronous failures inside the framework —
/// build, layout, paint. [PlatformDispatcher.instance.onError] catches
/// uncaught asynchronous errors on the root isolate. The current isolate's
/// error listener catches anything that escapes on a background isolate,
/// which in this app is where scanning and tag reading run. The fourth is not
/// installed here: the zone guard belongs to `main()`, which is the only place
/// that can wrap `runApp`, and it calls [report].
abstract final class CrashReporter {
  /// Installs the handlers. Idempotent, and safe to call before `runApp`.
  ///
  /// Deliberately does not require a directory. Crashes recorded before
  /// [Log.attachFile] has run are held in memory and written out as soon as
  /// there is somewhere to write them, because the crashes worth catching
  /// most are the ones during bootstrap — the window where storage is exactly
  /// what has not been resolved yet.
  static void install() {
    if (_installed) return;
    _installed = true;

    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      _record(
        details.exception,
        details.stack ?? StackTrace.current,
        origin: 'flutter',
        context: details.context?.toDescription(),
        library: details.library,
      );
      // The red screen and the console dump are how a developer notices this
      // at all during development, and replacing them with a silent file write
      // would trade a loud bug for a quiet one.
      if (!kReleaseMode) {
        if (previous != null) {
          previous(details);
        } else {
          FlutterError.presentError(details);
        }
      }
    };

    PlatformDispatcher.instance.onError = (error, stack) {
      _record(error, stack, origin: 'async');
      // True: handled. The alternative is the platform's default, which is to
      // print and continue anyway — this just makes the record first.
      return true;
    };

    _listenToIsolate();
  }

  /// Records a failure caught somewhere this class did not install a handler.
  ///
  /// This is what `main()`'s `runZonedGuarded` should call. It is also the
  /// right thing for any `catch` that has decided the app cannot continue.
  static void report(
    Object error,
    StackTrace stack, {
    String origin = 'zone',
  }) =>
      _record(error, stack, origin: origin);

  /// The crash file as one string, newest session last. Empty when none.
  static Future<String> read() async {
    await _drain();
    final directory = Log.directory;
    final buffer = StringBuffer();

    if (directory != null) {
      try {
        final file = File(p.join(directory.path, fileName));
        if (file.existsSync()) buffer.write(await file.readAsString());
      } catch (_) {
        // Unreadable is reported as empty; there is nothing a person could do
        // with an exception thrown by the thing that reports exceptions.
      }
    }

    // Anything still waiting for a directory is shown too, so the Diagnostics
    // screen is never blank about a crash that demonstrably just happened.
    buffer.write(_pending.toString());
    return buffer.toString();
  }

  /// How many crashes are on record.
  ///
  /// Counted from the file rather than from a session counter, because the
  /// number the Diagnostics screen wants is "how many times has this install
  /// died", and the interesting answer to that is always from before this run.
  static Future<int> count() async {
    final text = await read();
    if (text.isEmpty) return 0;
    return _marker.allMatches(text).length;
  }

  static Future<void> clear() async {
    _pending.clear();
    final directory = Log.directory;
    if (directory == null) return;
    await _writes;
    try {
      final file = File(p.join(directory.path, fileName));
      if (file.existsSync()) await file.delete();
    } catch (_) {
      // See [read]: a file the platform will not let go of is not worth an
      // exception here.
    }
  }

  /// Test seam: forget the handlers were installed and drop what is buffered.
  ///
  /// The handlers themselves are not uninstalled — `flutter_test` owns
  /// [FlutterError.onError] during a test and putting something else back
  /// would break the harness's own error reporting.
  @visibleForTesting
  static void resetForTest() {
    _installed = false;
    _pending.clear();
    _writes = Future<void>.value();
  }

  /// Where crashes are written, next to the event log.
  static const String fileName = 'crashes.log';

  /// How much of the run-up each crash carries with it.
  ///
  /// Forty events is a screenful — enough to show the sequence that led here
  /// without turning a one-line stack into a page. The events are taken at
  /// [LogLevel.debug] and above so that a verbose session records everything
  /// it knew, and a normal one simply has fewer to give.
  static const int _contextEvents = 40;

  /// The ceiling on the crash file, in bytes.
  ///
  /// Smaller than the event log's, because crashes should be rare and a file
  /// that has grown past this is evidence of something looping rather than
  /// evidence worth keeping. When it is passed the file is started again with
  /// a note saying so, rather than rotated: a second crash file is a second
  /// thing to remember to attach.
  static const int _maxFileBytes = 256 * 1024;

  static bool _installed = false;
  static final StringBuffer _pending = StringBuffer();
  static Future<void> _writes = Future<void>.value();
  static RawReceivePort? _isolatePort;

  static final RegExp _marker = RegExp(r'^=== crash ', multiLine: true);

  /// Subscribes to failures on this isolate that nothing else caught.
  ///
  /// A no-op on web, where there are no isolates in this sense and
  /// `Isolate.current` is a stub. This app has no web target, so the guard is
  /// belt and braces — as is the `catch`, which covers the platforms where the
  /// call exists but the embedder refuses it.
  static void _listenToIsolate() {
    if (kIsWeb) return;
    try {
      final port = RawReceivePort((dynamic message) {
        // The framework sends a two-element list of [error, stackTraceString],
        // both already converted to strings because an arbitrary error object
        // cannot cross an isolate boundary.
        if (message is! List || message.length < 2) return;
        final error = message[0]?.toString() ?? 'unknown isolate error';
        final trace = message[1]?.toString() ?? '';
        _record(
          error,
          trace.isEmpty ? StackTrace.empty : StackTrace.fromString(trace),
          origin: 'isolate',
        );
      });
      _isolatePort = port;
      Isolate.current.addErrorListener(port.sendPort);
    } catch (_) {
      _isolatePort?.close();
      _isolatePort = null;
    }
  }

  /// The one path every crash takes.
  ///
  /// Order matters: the event goes through [Log.fatal] first, so that the
  /// context block gathered immediately after ends with the crash itself and
  /// reads as the last thing that happened rather than as something missing
  /// from its own story.
  static void _record(
    Object error,
    StackTrace stack, {
    required String origin,
    String? context,
    String? library,
  }) {
    try {
      Log.fatal(
        LogSubsystem.app,
        'Uncaught $origin error',
        data: {
          'origin': origin,
          'library': ?library,
          'while': ?context,
        },
        error: error,
        stack: stack,
      );

      final entry = StringBuffer()
        ..writeln()
        ..writeln('=== crash ${DateTime.now().toIso8601String()} '
            '· $origin · Swayve $kBuildLabel ===')
        ..writeln(redact(error.toString()));
      if (context != null) entry.writeln('while ${redact(context)}');
      entry.writeln(redact(stack.toString().trimRight()));

      entry.writeln('--- leading up to it ---');
      final leadUp = Log.recent(
        minimum: LogLevel.debug,
        limit: _contextEvents,
      ).reversed;
      for (final event in leadUp) {
        entry.writeln(event.line);
      }

      _pending.write(entry.toString());
      unawaited(_drain());
    } catch (_) {
      // The crash reporter throwing during a crash would replace a diagnosable
      // failure with an undiagnosable one.
    }
  }

  /// Writes whatever is buffered, if there is anywhere to write it yet.
  static Future<void> _drain() {
    final next = _writes.then((_) => _flush());
    _writes = next.catchError((Object _) {});
    return _writes;
  }

  static Future<void> _flush() async {
    final directory = Log.directory;
    if (directory == null || _pending.isEmpty) return;

    final text = _pending.toString();
    _pending.clear();

    try {
      final file = File(p.join(directory.path, fileName));
      if (file.existsSync() && await file.length() > _maxFileBytes) {
        await file.writeAsString(
          '=== earlier crashes dropped: the crash log passed its ceiling ===\n',
        );
      }
      await file.writeAsString(text, mode: FileMode.append, flush: true);
    } catch (_) {
      // Same reasoning as `Log._write`: the batch is lost rather than retried
      // forever into a buffer that only grows.
    }
  }
}
