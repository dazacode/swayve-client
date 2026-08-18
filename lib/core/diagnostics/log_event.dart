/// What one logged moment is, and the vocabulary events are filed under.
///
/// Split out from `log.dart` so that anything wanting to *read* the log — the
/// diagnostics screen, the export, a test — can do so without importing the
/// sink that writes it.
library;

/// How much somebody should care.
///
/// Five levels rather than the three most apps settle on, because the two at
/// the ends earn their place here: [debug] is the noise a release build drops
/// on the floor, and [fatal] is the one level that means *the app did not
/// survive this* — the difference between a song that failed to play and a
/// process that stopped.
enum LogLevel {
  debug('DEBUG'),
  info('INFO'),
  warn('WARN'),
  error('ERROR'),
  fatal('FATAL');

  const LogLevel(this.label);

  /// Fixed-width in the rendered line, so a run of events reads as columns.
  final String label;

  /// Whether this level is at least as severe as [other].
  bool operator >=(LogLevel other) => index >= other.index;
}

/// Which part of the app spoke.
///
/// A closed vocabulary rather than free text. The point of the column is that
/// somebody scanning a log can find every playback event by eye and every
/// export can be filtered by subsystem; forty spellings of "player" would take
/// that away, and free text is how a log column becomes forty spellings.
///
/// The names are what appears in the log, padded to [_width]. Adding one is a
/// line here — the brief's list of systems that must be capturable is covered
/// by what follows.
extension type const LogSubsystem(String name) {
  /// Launch, lifecycle, and the app as a whole.
  static const app = LogSubsystem('APP');

  /// Opening, migrating and querying the SQLite store.
  static const database = LogSubsystem('DATABASE');

  /// The in-memory library: what it holds and when it was re-derived.
  static const library = LogSubsystem('LIBRARY');

  /// Walking a folder, reading tags, extracting artwork.
  static const scanner = LogSubsystem('SCANNER');

  /// Reading and writing files, and the space they take.
  static const storage = LogSubsystem('STORAGE');

  /// Tags in, corrections out.
  static const metadata = LogSubsystem('METADATA');

  /// Cover art, wherever it came from.
  static const artwork = LogSubsystem('ARTWORK');

  /// The audio engine, the queue and everything that makes sound.
  static const playback = LogSubsystem('PLAYBACK');

  /// The output device, the signal chain, the session.
  static const audio = LogSubsystem('AUDIO');

  /// Asking several sources one question.
  static const search = LogSubsystem('SEARCH');

  /// Installing, starting and running a plugin.
  static const plugin = LogSubsystem('PLUGIN');

  /// Pairing, discovery and talking to a computer.
  static const network = LogSubsystem('NETWORK');

  /// Pulling a library down onto a phone.
  static const sync = LogSubsystem('SYNC');

  /// One file's transfer.
  static const download = LogSubsystem('DOWNLOAD');

  /// Onboarding, navigation, and anything the person did.
  static const ui = LogSubsystem('UI');

  /// The width every name is padded to in a rendered line.
  static const int _width = 9;

  /// The name, padded so the message column starts in the same place.
  String get padded => name.padRight(_width);
}

/// One thing that happened, at one moment, in one subsystem.
///
/// Immutable and cheap to make: a log that allocated a builder per event would
/// be a log people stop calling. [data] is the structured half — the reason
/// this is not a string — and is rendered as `key=value` pairs after the
/// message so a line stays readable by eye while staying parseable by anything
/// else.
class LogEvent {
  const LogEvent({
    required this.time,
    required this.level,
    required this.subsystem,
    required this.message,
    this.data,
    this.error,
    this.stack,
  });

  final DateTime time;
  final LogLevel level;
  final LogSubsystem subsystem;

  /// One clause, sentence case, no trailing full stop. Written for a developer
  /// reading a hundred of them in a column, not for a person in the app.
  final String message;

  /// The facts, already redacted by the time they arrive here.
  final Map<String, Object?>? data;

  /// The exception's own description, when there was one.
  final String? error;

  /// The stack, kept only for [LogLevel.error] and above.
  final String? stack;

  /// `HH:MM:SS`, which is the only part of a timestamp worth a column when
  /// every line is from the same session. The full date goes in the export's
  /// header instead, once.
  String get clock {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  /// One line, in the shape the diagnostics screen and the export both use:
  ///
  /// ```text
  /// [16:32:19] WARN  PLUGIN    Source timed out  source=1 ms=1500
  /// ```
  String get line {
    final buffer = StringBuffer()
      ..write('[$clock] ')
      ..write(level.label.padRight(5))
      ..write(' ')
      ..write(subsystem.padded)
      ..write(' ')
      ..write(message);

    final facts = data;
    if (facts != null && facts.isNotEmpty) {
      for (final entry in facts.entries) {
        buffer.write('  ${entry.key}=${entry.value}');
      }
    }

    final failure = error;
    if (failure != null && failure.isNotEmpty) {
      buffer.write('\n${' ' * 12}$failure');
    }

    return buffer.toString();
  }

  /// The line plus its stack, for the crash log and the error viewer's
  /// expanded form. Separate from [line] because a stack in a scrolling list
  /// of events is forty lines of noise between two facts.
  String get lineWithStack {
    final trace = stack;
    if (trace == null || trace.isEmpty) return line;
    return '$line\n$trace';
  }

  @override
  String toString() => line;
}
