import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_info.dart';
import 'log_event.dart';
import 'redaction.dart';

/// Where everything the app noticed goes.
///
/// ## Why a static class rather than an injected service
///
/// Everything else in `lib/core` that holds state is an object somebody owns
/// and passes down — `AppPaths`, `ThemeController`, `PlayerController`. This
/// is deliberately not that, and the reason is reach. A logger is only useful
/// if the awkward places can call it: a `catch` block three layers inside a
/// plugin host, an isolate error listener that has no widget tree above it, a
/// failure during bootstrap before any controller exists. Threading a
/// `Logger` through all of those would mean editing every constructor between
/// here and there, and the edits that did not get made would be exactly the
/// code paths nobody understands well enough to instrument. A static sink
/// costs testability, which is paid back with [resetForTest], and buys the
/// property that matters: `Log.warn(...)` compiles anywhere.
///
/// ## What it costs when nobody is watching
///
/// The design constraint is that logging must never show up in a frame
/// budget. Three things follow from that. Events land in a fixed-size ring in
/// memory, so a logging burst allocates nothing beyond the events themselves
/// and can never grow the heap. Writes are batched into a buffer and flushed
/// on a timer, so a hundred events in one frame are one file write two seconds
/// later rather than a hundred synchronous ones. And every file operation in
/// here is wrapped in a `catch` that swallows: a diagnostic that can take the
/// app down is worse than no diagnostic at all, because it turns a cosmetic
/// bug into a crash on somebody else's phone.
///
/// The exception to the batching is [LogLevel.error] and [LogLevel.fatal],
/// which flush immediately. Those are the events most likely to be followed by
/// the process ending, and an error that only exists in a buffer when the app
/// dies is an error nobody will ever read.
abstract final class Log {
  /// How many events stay in memory.
  ///
  /// A thousand at roughly 200 bytes each is a couple of hundred kilobytes —
  /// small enough to be invisible next to a single album cover, large enough
  /// that a tester who hits a bug and opens Diagnostics a minute later still
  /// has the run-up on screen. The ring is what the Diagnostics screen reads;
  /// anything older has already gone to the file, which is what the export
  /// reads.
  static const int ringCapacity = 1000;

  /// When the live file is rotated, in bytes.
  ///
  /// Two files of 512 KB is a hard ceiling of about a megabyte, chosen because
  /// it is a size a person will accept in a bug-report attachment and a size
  /// this app can afford to keep on a phone forever without ever asking. The
  /// rejected alternative — one large file trimmed from the front — costs a
  /// full read-and-rewrite every rotation, on the same disk the audio is
  /// streaming from.
  static const int maxFileBytes = 512 * 1024;

  /// How often the buffer is written out.
  ///
  /// Long enough that a burst coalesces, short enough that a person who kills
  /// the app from the switcher loses at most a couple of seconds of
  /// context — and errors do not wait for it at all.
  static const Duration flushInterval = Duration(seconds: 2);

  /// How much of a stack is kept.
  ///
  /// Twenty frames is past the framework's own plumbing and into the app's
  /// code in every trace this project has looked at, and a full Flutter trace
  /// is a hundred frames of `_rootRun` that would fill the rotation ceiling
  /// with scenery.
  static const int stackFrameLimit = 20;

  /// Whether [debug] events are kept at all. Off by default.
  ///
  /// Checked before the event is constructed, so a `Log.debug` call in a hot
  /// loop with verbose off costs an argument evaluation and a boolean test —
  /// no allocation, no ring slot, no line rendered.
  static bool verbose = false;

  static final List<LogEvent?> _ring = List<LogEvent?>.filled(
    ringCapacity,
    null,
  );
  static int _next = 0;
  static int _held = 0;

  static final Map<LogLevel, int> _counts = <LogLevel, int>{
    for (final level in LogLevel.values) level: 0,
  };

  static Directory? _directory;
  static final StringBuffer _pending = StringBuffer();
  static Timer? _timer;
  static Future<void> _writes = Future<void>.value();

  /// Whether rendered lines are also echoed to the console.
  ///
  /// True in debug so `flutter run` keeps showing what it always showed, and
  /// turned off by [resetForTest] so a test that fills the ring does not print
  /// a thousand lines into the test runner's output.
  static bool _echo = kDebugMode;

  static void debug(
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
  }) {
    if (!verbose) return;
    _add(LogLevel.debug, subsystem, message, data: data);
  }

  static void info(
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
  }) =>
      _add(LogLevel.info, subsystem, message, data: data);

  static void warn(
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
    Object? error,
  }) =>
      _add(LogLevel.warn, subsystem, message, data: data, error: error);

  static void error(
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
    Object? error,
    StackTrace? stack,
  }) =>
      _add(
        LogLevel.error,
        subsystem,
        message,
        data: data,
        error: error,
        stack: stack,
      );

  static void fatal(
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
    Object? error,
    StackTrace? stack,
  }) =>
      _add(
        LogLevel.fatal,
        subsystem,
        message,
        data: data,
        error: error,
        stack: stack,
      );

  /// Everything still in memory, oldest first.
  static List<LogEvent> get events {
    final result = <LogEvent>[];
    final start = _held < ringCapacity ? 0 : _next;
    for (var i = 0; i < _held; i++) {
      final event = _ring[(start + i) % ringCapacity];
      if (event != null) result.add(event);
    }
    return result;
  }

  /// At [minimum] or above, newest first, capped at [limit].
  ///
  /// Newest first because every screen that shows this shows the top of it,
  /// and the most recent failure is the one somebody is holding the phone
  /// about.
  static List<LogEvent> recent({
    LogLevel minimum = LogLevel.warn,
    int limit = 50,
  }) {
    if (limit <= 0) return const [];

    final result = <LogEvent>[];
    final start = _held < ringCapacity ? 0 : _next;
    for (var i = _held - 1; i >= 0; i--) {
      final event = _ring[(start + i) % ringCapacity];
      if (event == null) continue;
      if (!(event.level >= minimum)) continue;
      result.add(event);
      if (result.length >= limit) break;
    }
    return result;
  }

  /// The newest event from [subsystem] at [minimum] or above.
  ///
  /// Null when there has not been one — which the Diagnostics screen shows as
  /// "no failures", and is the answer it wants most of the time.
  static LogEvent? last(
    LogSubsystem subsystem, {
    LogLevel minimum = LogLevel.error,
  }) {
    final start = _held < ringCapacity ? 0 : _next;
    for (var i = _held - 1; i >= 0; i--) {
      final event = _ring[(start + i) % ringCapacity];
      if (event == null) continue;
      if (event.subsystem != subsystem) continue;
      if (event.level >= minimum) return event;
    }
    return null;
  }

  /// How many events of each level this session has produced.
  ///
  /// A session total, not a count of what is still in the ring: "412 warnings"
  /// is a fact about the run, and it would be a misleading one if it silently
  /// stopped at the ring's capacity. Every level is present, at zero when
  /// nothing has happened, so a caller never has to null-check a lookup.
  static Map<LogLevel, int> get counts => Map<LogLevel, int>.unmodifiable(_counts);

  /// Where the file sink is writing, if it is.
  ///
  /// Exposed for `CrashReporter`, which writes its own file into the same
  /// directory rather than being told about one separately — one call in
  /// `main()` decides where diagnostics live, and the crash log follows.
  static Directory? get directory => _directory;

  /// Starts writing to disk under [directory].
  ///
  /// Safe to never call. The ring works on its own, which is what tests and
  /// the component gallery use, and it is also what the first few milliseconds
  /// of a real launch use — [AppPaths] is not resolved yet when the earliest
  /// events happen. Whatever is already in the ring at this moment is written
  /// out behind the session header, so those early events reach the file too.
  static Future<void> attachFile(Directory directory) async {
    try {
      await directory.create(recursive: true);
      _directory = directory;

      _pending.writeln();
      _pending.writeln('=== session ${DateTime.now().toIso8601String()} '
          '· Swayve $kBuildLabel ===');
      for (final event in events) {
        _pending.writeln(event.lineWithStack);
      }

      _timer?.cancel();
      _timer = Timer.periodic(flushInterval, (_) => unawaited(flush()));

      await flush();
    } catch (_) {
      // An unwritable directory is a diagnostics feature that quietly does not
      // exist, not a launch failure. The ring keeps working either way.
      _directory = null;
    }
  }

  /// A second, minimal copy of error/fatal lines, kept independently of
  /// [attachFile]'s directory.
  ///
  /// [attachFile] writes under `getApplicationSupportDirectory()` (see
  /// `AppPaths`), which iOS's Files app cannot browse even with
  /// `UIFileSharingEnabled` set — only the Documents directory is exposed
  /// there. A launch that fails before Settings → Diagnostics is ever
  /// reachable would otherwise leave a real log sitting on the phone with no
  /// way for anyone to actually read it. This mirror is that escape hatch:
  /// severe events only (the ones already judged worth flushing immediately),
  /// in Documents, so they survive a crash the app itself never got to show.
  static Directory? _mirrorDirectory;

  /// Resolves and creates the Documents-directory mirror. Safe to never call
  /// — [_mirrorSevere] is a no-op until this has run, same as [attachFile]'s
  /// own file sink before it is attached.
  ///
  /// Deliberately resolves its own directory rather than taking one as a
  /// parameter: unlike [attachFile], which is handed `paths.root` because
  /// that choice belongs to whoever decides where the rest of the app's
  /// storage lives, this mirror's location is not a choice at all — it has to
  /// be Documents, specifically, or Files-app retrieval does not work — so
  /// there is nothing for a caller to usefully decide.
  static Future<void> attachCrashMirror() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      await directory.create(recursive: true);
      _mirrorDirectory = directory;
    } catch (_) {
      _mirrorDirectory = null;
    }
  }

  static const String _mirrorName = 'swayve-crash-log.txt';

  /// Appends one severe event to the mirror file, outside [_pending]/[flush]'s
  /// own batching.
  ///
  /// A plain, unbounded append rather than anything cleverer: this file only
  /// ever receives error and fatal events, which in every session this
  /// project has looked at is a handful of lines, not a stream — the
  /// rotation/ring-capacity machinery the main log needs has no job to do
  /// here. Each write opens, appends and flushes to disk on its own, because
  /// at this severity a write that might not land before the next crash is a
  /// worse trade than one extra synchronous-ish disk operation.
  static void _mirrorSevere(LogEvent event) {
    final directory = _mirrorDirectory;
    if (directory == null) return;
    unawaited(
      Future(() async {
        try {
          final file = File(p.join(directory.path, _mirrorName));
          await file.writeAsString(
            '${event.lineWithStack}\n',
            mode: FileMode.append,
            flush: true,
          );
        } catch (_) {
          // Same rule as everywhere else in this class: losing the mirror is
          // acceptable, taking the app down to protect it is not.
        }
      }),
    );
  }

  /// The rotated log as one string, oldest first. Empty when no file sink.
  ///
  /// The previous file comes first because "oldest first" is the only order a
  /// log can be read in, and a rotation in the middle of a session would
  /// otherwise put the run-up after the crash.
  static Future<String> readFile() async {
    final directory = _directory;
    if (directory == null) return '';

    await flush();
    final buffer = StringBuffer();
    for (final name in const [_rotatedName, _liveName]) {
      try {
        final file = File(p.join(directory.path, name));
        if (file.existsSync()) buffer.write(await file.readAsString());
      } catch (_) {
        // A half-written or locked file costs that file, not the export.
      }
    }
    return buffer.toString();
  }

  /// Writes anything buffered. Call before exporting.
  ///
  /// Writes are serialised through one chain rather than issued concurrently,
  /// because the timer, an error's immediate flush and an export can all ask
  /// at once and two overlapping appends to the same file is how a log ends up
  /// interleaved mid-line.
  static Future<void> flush() {
    final next = _writes.then((_) => _write());
    _writes = next.catchError((Object _) {});
    return _writes;
  }

  /// Empties the ring and truncates the files.
  ///
  /// Offered to the person rather than only to us: a tester who has just been
  /// asked to reproduce something wants the log to start at the reproduction,
  /// and a person who has read what is in there wants to be able to take it
  /// back.
  static Future<void> clear() async {
    _resetMemory();

    final directory = _directory;
    if (directory == null) return;

    await _writes;
    for (final name in const [_liveName, _rotatedName]) {
      try {
        final file = File(p.join(directory.path, name));
        if (file.existsSync()) await file.delete();
      } catch (_) {
        // Nothing to do about a file the platform will not let go of. The
        // next write appends to it and the rotation ceiling still holds.
      }
    }
  }

  /// Test seam: drop everything in memory and detach the file sink.
  ///
  /// Also silences the console echo and puts [verbose] back to its default, so
  /// that a test which turned either on cannot change the meaning of the next
  /// test in the file.
  static void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _directory = null;
    _mirrorDirectory = null;
    _writes = Future<void>.value();
    _echo = false;
    verbose = false;
    _resetMemory();
  }

  static const String _liveName = 'swayve.log';
  static const String _rotatedName = 'swayve.1.log';

  static void _resetMemory() {
    _ring.fillRange(0, ringCapacity, null);
    _next = 0;
    _held = 0;
    _pending.clear();
    for (final level in LogLevel.values) {
      _counts[level] = 0;
    }
  }

  /// The single path every level funnels through.
  ///
  /// Wrapped whole in a `catch` rather than only around the file work: a
  /// caller's `toString` can throw, a `data` map can hold something exotic,
  /// and none of that is worth an exception propagating out of a logging call
  /// into code that was already handling a failure.
  static void _add(
    LogLevel level,
    LogSubsystem subsystem,
    String message, {
    Map<String, Object?>? data,
    Object? error,
    StackTrace? stack,
  }) {
    try {
      final severe = level >= LogLevel.error;
      final event = LogEvent(
        time: DateTime.now(),
        level: level,
        subsystem: subsystem,
        message: message,
        data: (data == null || data.isEmpty) ? null : redactMap(data),
        error: error == null ? null : redact(_describe(error)),
        // A stack below error level is forty lines of noise attached to a fact
        // that was never in doubt.
        stack: severe ? _trim(stack) : null,
      );

      _ring[_next] = event;
      _next = (_next + 1) % ringCapacity;
      if (_held < ringCapacity) _held++;
      _counts[level] = (_counts[level] ?? 0) + 1;

      if (_echo) debugPrint(event.lineWithStack);

      if (_directory != null) {
        _pending.writeln(event.lineWithStack);
        if (severe) unawaited(flush());
      }
      if (severe) _mirrorSevere(event);
    } catch (_) {
      // Deliberately empty. See the class comment: this is the one call in the
      // app that is allowed to lose its own work rather than raise.
    }
  }

  /// An exception's own words, without the type noise Dart adds.
  ///
  /// The class name is kept — `SocketException` is half the diagnosis — but
  /// the object is asked for its description rather than being formatted by
  /// us, because a well-written exception in this codebase already says the
  /// useful thing.
  static String _describe(Object error) {
    try {
      final text = error.toString();
      return text.isEmpty ? error.runtimeType.toString() : text;
    } catch (_) {
      return error.runtimeType.toString();
    }
  }

  /// Cuts a stack to [stackFrameLimit] frames and says how many went.
  static String? _trim(StackTrace? stack) {
    if (stack == null) return null;
    try {
      final lines = stack.toString().trimRight().split('\n');
      if (lines.length <= stackFrameLimit) return lines.join('\n');
      final kept = lines.take(stackFrameLimit).join('\n');
      return '$kept\n… ${lines.length - stackFrameLimit} more frames';
    } catch (_) {
      return null;
    }
  }

  /// One append, plus the rotation check that keeps the ceiling honest.
  ///
  /// The size is checked after the write rather than before, so the ceiling is
  /// "the live file is at most 512 KB plus one flush" rather than "a single
  /// enormous flush is refused". Overshooting by a batch is cheaper than
  /// splitting one.
  static Future<void> _write() async {
    final directory = _directory;
    if (directory == null || _pending.isEmpty) return;

    final text = _pending.toString();
    _pending.clear();

    try {
      final file = File(p.join(directory.path, _liveName));
      await file.writeAsString(text, mode: FileMode.append, flush: false);
      if (await file.length() > maxFileBytes) {
        final rotated = File(p.join(directory.path, _rotatedName));
        if (rotated.existsSync()) await rotated.delete();
        await file.rename(rotated.path);
      }
    } catch (_) {
      // The batch is gone. Not re-buffering it is deliberate: a directory that
      // refuses one write usually refuses the next, and a buffer that only
      // grows is the memory leak this whole file is shaped to avoid.
    }
  }
}
