/// The snapshot the Diagnostics screen shows, and the plain-text document it
/// exports.
///
/// One structure serves both. The screen reads the same records the exported
/// text is rendered from, so a row somebody photographs and a line somebody
/// pastes into a chat cannot disagree — and so the export never has to re-read
/// the running app a second time, half a second later, and produce a slightly
/// different truth.
///
/// Everything here is plain data. [DiagnosticReport.gather] is the only part
/// that touches the live controllers, and it is a thin translation layer: it
/// reads getters and writes records. That split is what makes [render]
/// testable without a widget tree, a database or an audio engine.
///
/// ## What is deliberately not in here
///
/// The report is written to be handed to a stranger — a developer, or an AI
/// asked to look at it — by a tester who has not read it first. So it carries
/// nothing that would embarrass them:
///
/// - no device *names* (`Platform.localHostname` is "Sean's iPhone", and a
///   paired computer is whatever its owner called it);
/// - no addresses, hosts or ports;
/// - no absolute paths;
/// - no tokens, grants or credentials of any kind;
/// - no song titles, artists or albums — what a person listens to is not a
///   diagnostic, and the facts that *are* diagnostic (format, where the audio
///   is coming from, whether it loaded) are kept instead.
///
/// The logging layer redacts on the way in, so anything arriving here through
/// [LogEvent] is already safe. Nothing in this file undoes that, and nothing
/// in this file adds a value the log would have refused.
library;

import 'dart:io';

import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';
import '../app_info.dart';
import '../models/music_library.dart';
import '../models/sync_status.dart';
import '../models/track.dart';
import '../plugins/plugin_manager.dart';
import '../services/app_role.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/sound_controller.dart';
import '../utils/formatting.dart';
import 'log.dart';
import 'log_event.dart';

/// How many log lines the exported document carries.
///
/// Enough to cover the thing that just went wrong and the minute before it,
/// short enough that the whole report still pastes into a chat window without
/// anybody scrolling past it. The full log is a separate screen and a separate
/// copy; this is the tail that gives the rest of the report context.
const int kReportLogLines = 40;

/// What this build calls itself.
class AppFacts {
  const AppFacts({
    required this.version,
    required this.buildNumber,
    required this.channel,
    required this.isRelease,
    required this.buildLabel,
    this.sessionSince,
  });

  final String version;
  final int buildNumber;
  final String channel;
  final bool isRelease;

  /// The one-line identity string the rest of the app already prints.
  final String buildLabel;

  /// When this session's first log line was written.
  ///
  /// Not the process start, and named so it cannot be mistaken for it. Logging
  /// is installed in `main()` before anything else runs, so in practice the
  /// two are milliseconds apart — but the in-memory ring drops its oldest
  /// events once it is full, and on a long session this moves forward. Saying
  /// what it actually measures is cheaper than pretending to a precision the
  /// app does not have.
  final DateTime? sessionSince;

  /// How long the log has been running, as of [now].
  Duration? sessionLength(DateTime now) {
    final since = sessionSince;
    return since == null ? null : now.difference(since);
  }
}

/// What this thing is, without saying who it belongs to.
class DeviceFacts {
  const DeviceFacts({
    required this.platform,
    required this.osVersion,
    required this.role,
  });

  /// `iOS`, `Android`, `Windows` — the operating system, capitalised the way
  /// its makers spell it.
  final String platform;

  /// Whatever `Platform.operatingSystemVersion` reports. Long and untidy on
  /// every platform, and the single most useful line in the whole report when
  /// a bug turns out to be one OS release's.
  final String osVersion;

  /// Which half of the product this process is running as.
  final AppRole role;

  /// There is no device model in here, and there is no way to get one: this
  /// app has no `device_info_plus` dependency, and adding one for a
  /// diagnostics screen would be a permission surface and a platform channel
  /// bought for a single string. A report that guessed would be worse than one
  /// that says nothing.
  static const String modelNote =
      'Device model is not collected — the app has no way to read it.';
}

/// How much music there is, and what the library is doing about it.
class LibraryFacts {
  const LibraryFacts({
    required this.trackCount,
    required this.albumCount,
    required this.artistCount,
    required this.downloadedCount,
    required this.storageUsedBytes,
    this.activity,
    this.lastScanAt,
    this.lastSyncAt,
    this.pendingCount = 0,
  });

  final int trackCount;
  final int albumCount;
  final int artistCount;

  /// Tracks whose audio is on this device, playable with the network off.
  final int downloadedCount;

  /// What those files take up, as the library's own records have it.
  final int storageUsedBytes;

  /// What the library is busy doing right now — a scan on the computer, a
  /// sync run on the phone — or null when it is idle.
  ///
  /// One string rather than a phase enum and three counters, because the only
  /// question a diagnostic has to answer is *is it still working, and how far
  /// has it got*.
  final String? activity;

  /// The last time the computer walked its music folder.
  final DateTime? lastScanAt;

  /// The last time the phone finished pulling from a computer.
  final DateTime? lastSyncAt;

  /// Tracks the phone knows about but has not fetched yet.
  final int pendingCount;

  bool get isBusy => activity != null;
}

/// What kind of thing a source is.
///
/// Deliberately not [LibraryKind]: that vocabulary is about *whose* music it
/// is, which is a question for the browsing UI. This one is about *what the
/// developer would have to go and look at* when a source is not working, and
/// the music folder and the LAN server are both answers to that without being
/// libraries at all.
enum SourceKind {
  /// The music folder this computer serves from.
  musicFolder,

  /// The LAN server this computer runs.
  server,

  /// A computer this phone has paired with.
  computer,

  /// A phone that has paired with this computer.
  pairedPhone,

  /// An installed plugin.
  plugin,
}

/// One registered source, and whether it is any use right now.
class SourceFacts {
  const SourceFacts({
    required this.kind,
    required this.label,
    required this.state,
    this.detail,
    this.displayName,
  });

  final SourceKind kind;

  /// The name that goes in the exported document — and therefore one that has
  /// to be safe to hand to a stranger. `Computer 1`, `swayve.example.source`.
  final String label;

  /// The name the *screen* shows, when the person's own name for the thing is
  /// friendlier than [label].
  ///
  /// Never rendered into the report. A paired computer is called whatever its
  /// owner called it, which is very often their own first name, and the person
  /// exporting a report has not read it first. On their own screen it is just
  /// their PC; in a document they are about to paste into a chat it is
  /// personal information they did not decide to share.
  final String? displayName;

  /// Reachable, offline, enabled, disabled — one word or two, the state a
  /// person would use to describe it out loud.
  final String state;

  /// A second clause when the state alone does not explain itself.
  final String? detail;

  /// What the screen puts on the row.
  String get title => displayName ?? label;
}

/// The audio engine, and the last time it refused to make a sound.
class PlaybackFacts {
  const PlaybackFacts({
    required this.engineState,
    required this.hasTrack,
    required this.queueLength,
    required this.queueIndex,
    required this.outputRoute,
    required this.soundEngine,
    required this.hasSoundEngine,
    this.sourceType,
    this.format,
    this.lastError,
    this.lastFailure,
  });

  /// `Playing`, `Paused`, `Buffering`, `Nothing loaded`.
  final String engineState;

  final bool hasTrack;
  final int queueLength;

  /// Position in the queue, or -1 when there is no queue.
  final int queueIndex;

  /// Where the bytes for the loaded track are coming from: a file on this
  /// device, a stream from a paired computer, or a plugin's service.
  final String? sourceType;

  /// The loaded track's format — `flac`, `m4a`. Kept where the title is not:
  /// a codec is a diagnostic, a song is a person's taste.
  final String? format;

  /// The output the sound is going to, as a category rather than as the
  /// hardware's own name. "AirPods" is a category; "Sean's AirPods" is what
  /// the platform actually reports, and it is not going in a document.
  final String outputRoute;

  /// What is doing the DSP, or why nothing is.
  final String soundEngine;

  final bool hasSoundEngine;

  /// The last thing the player told the *user*, in the player's own words.
  final String? lastError;

  /// The last thing the player told the *log*, which is the half with the
  /// exception in it.
  final LogEvent? lastFailure;
}

/// How much has gone wrong this session.
class ErrorFacts {
  const ErrorFacts({required this.counts, required this.recent});

  /// Every level, including the ones nobody has to care about — a session with
  /// two hundred debug lines and no warnings is itself worth knowing.
  final Map<LogLevel, int> counts;

  /// The most recent warnings and errors, newest first.
  final List<LogEvent> recent;

  int get warnings => counts[LogLevel.warn] ?? 0;
  int get errors => (counts[LogLevel.error] ?? 0) + (counts[LogLevel.fatal] ?? 0);
  bool get isClean => warnings == 0 && errors == 0;
}

/// What the crash file has on record.
class CrashFacts {
  const CrashFacts({
    required this.count,
    this.mostRecent,
    this.available = true,
  });

  /// Before the file has been read, and when it could not be.
  ///
  /// Distinct from "no crashes": a crash log that failed to open is a fact
  /// about the report, not a clean bill of health, and the two must not render
  /// the same way.
  static const CrashFacts unknown = CrashFacts(count: 0, available: false);

  /// No crash reports on record. The good case, said plainly.
  static const CrashFacts none = CrashFacts(count: 0);

  final int count;

  /// When the newest report was written, when the file said so.
  final DateTime? mostRecent;

  final bool available;

  /// Reads the count and — if it can find one — the newest timestamp out of
  /// the crash file's own text.
  ///
  /// The timestamp is *found*, not promised. `CrashReporter` owns the file's
  /// format and this code deliberately does not depend on it: it scans for
  /// anything shaped like a date and a time, takes the last one, and reports
  /// nothing at all when it finds nothing. A parser that guessed would put a
  /// wrong date on a crash report, which is worse than putting no date on one.
  factory CrashFacts.fromCrashLog({required int count, required String text}) {
    if (count <= 0 && text.trim().isEmpty) return CrashFacts.none;
    return CrashFacts(count: count, mostRecent: lastTimestampIn(text));
  }

  /// The newest timestamp in [text], or null when there is none.
  ///
  /// Two passes, in order of confidence. A crash report opens with a marker
  /// line carrying the moment it was written, so the last of those is the
  /// answer whenever one is there. Failing that — a file written by an older
  /// build, or a format that has since moved on — it takes the last thing
  /// anywhere in the text shaped like a date and a time. If neither finds
  /// anything the report says so rather than inventing one.
  static DateTime? lastTimestampIn(String text) {
    const stamp = r'(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2}):(\d{2})';

    final marked = RegExp('=== crash $stamp').allMatches(text);
    final any = marked.isNotEmpty ? marked : RegExp(stamp).allMatches(text);
    if (any.isEmpty) return null;

    final last = any.last;
    int part(int group) => int.parse(last.group(group)!);
    try {
      return DateTime(part(1), part(2), part(3), part(4), part(5), part(6));
    } on FormatException {
      return null;
    }
  }
}

/// Everything the Diagnostics screen knows, at one moment.
///
/// Built by [DiagnosticReport.gather] from the live app, or by the constructor
/// from whatever a test wants to say happened.
class DiagnosticReport {
  const DiagnosticReport({
    required this.capturedAt,
    required this.app,
    required this.device,
    required this.library,
    required this.sources,
    required this.playback,
    required this.errors,
    required this.crashes,
    this.tail = const [],
  });

  final DateTime capturedAt;
  final AppFacts app;
  final DeviceFacts device;
  final LibraryFacts library;

  /// Every registered source, in the order the screen lists them.
  final List<SourceFacts> sources;

  final PlaybackFacts playback;
  final ErrorFacts errors;
  final CrashFacts crashes;

  /// The last handful of log lines, oldest first — the same way a terminal
  /// would have shown them.
  final List<LogEvent> tail;

  /// Reads the running app.
  ///
  /// Everything is passed in rather than pulled out of a `BuildContext`, so
  /// that this stays callable from a test, from a future "export on crash"
  /// path, and from anywhere else that has the controllers but no widget tree.
  /// The two role controllers are nullable because only one of them exists in
  /// any given process: a phone has no [DesktopController] and a computer has
  /// no [MobileController].
  ///
  /// [crashes] is a parameter rather than something read here because counting
  /// crash reports means opening a file, and a report that had to be awaited
  /// could not be rebuilt inside `build`. The screen fetches it once and hands
  /// it in.
  factory DiagnosticReport.gather({
    required AppRole role,
    required LibraryStore library,
    required PlayerController player,
    required SoundController sound,
    required PluginManager plugins,
    MobileController? mobile,
    DesktopController? desktop,
    CrashFacts crashes = CrashFacts.unknown,
    List<LogEvent>? events,
    DateTime? now,
    int tailLines = kReportLogLines,
  }) {
    final at = now ?? DateTime.now();
    final log = events ?? Log.events;

    return DiagnosticReport(
      capturedAt: at,
      app: AppFacts(
        version: kAppVersion,
        buildNumber: kBuildNumber,
        channel: kReleaseChannel,
        isRelease: kIsReleaseBuild,
        buildLabel: kBuildLabel,
        sessionSince: log.isEmpty ? null : log.first.time,
      ),
      device: DeviceFacts(
        platform: describePlatform(),
        osVersion: Platform.operatingSystemVersion,
        role: role,
      ),
      library: _gatherLibrary(library, mobile: mobile, desktop: desktop),
      sources: _gatherSources(
        plugins: plugins,
        mobile: mobile,
        desktop: desktop,
      ),
      playback: _gatherPlayback(player, sound),
      errors: ErrorFacts(
        counts: Log.counts,
        recent: Log.recent(limit: 5),
      ),
      crashes: crashes,
      tail: _tail(log, tailLines),
    );
  }

  /// `iOS`, `Android`, `Windows` — spelled the way the platform spells itself
  /// rather than the way `Platform.operatingSystem` does.
  static String describePlatform() => switch (Platform.operatingSystem) {
        'ios' => 'iOS',
        'android' => 'Android',
        'windows' => 'Windows',
        'macos' => 'macOS',
        'linux' => 'Linux',
        final other => other,
      };

  static List<LogEvent> _tail(List<LogEvent> events, int lines) {
    if (lines <= 0 || events.isEmpty) return const [];
    if (events.length <= lines) return List.unmodifiable(events);
    return List.unmodifiable(events.sublist(events.length - lines));
  }

  static LibraryFacts _gatherLibrary(
    LibraryStore library, {
    MobileController? mobile,
    DesktopController? desktop,
  }) {
    // Counted off `allTracks` rather than off the derived `albums`/`artists`
    // lists, which are filtered by whatever the browsing UI is hiding. A
    // diagnostic wants the whole library, not the view of it.
    final artistCount =
        library.allTracks.map((track) => track.artistKey).toSet().length;

    return LibraryFacts(
      trackCount: library.trackCount,
      albumCount: library.albumCount,
      artistCount: artistCount,
      downloadedCount: library.downloadedCount,
      storageUsedBytes: library.storageUsedBytes,
      activity: _describeActivity(mobile: mobile, desktop: desktop),
      lastScanAt: desktop?.lastScanAt,
      lastSyncAt: mobile?.lastSyncAt,
      pendingCount: mobile?.pendingCount ?? 0,
    );
  }

  static String? _describeActivity({
    MobileController? mobile,
    DesktopController? desktop,
  }) {
    if (desktop != null && desktop.isScanning) {
      final progress = desktop.scanProgress;
      if (progress == null || progress.total == 0) return 'Scanning';
      return 'Scanning ${progress.processed} of ${progress.total} files';
    }

    final sync = mobile?.syncStatus;
    if (sync != null && sync.isRunning) {
      return switch (sync.phase) {
        SyncPhase.checking => 'Checking what the computer has',
        SyncPhase.downloading when sync.total > 0 =>
          'Downloading ${sync.completed} of ${sync.total}',
        _ => 'Syncing',
      };
    }

    return null;
  }

  static List<SourceFacts> _gatherSources({
    required PluginManager plugins,
    MobileController? mobile,
    DesktopController? desktop,
  }) {
    final sources = <SourceFacts>[];

    if (desktop != null) {
      sources.add(
        SourceFacts(
          kind: SourceKind.musicFolder,
          label: 'Music folder',
          state: desktop.hasFolder ? 'Chosen' : 'Not chosen',
          // The folder's path is genuinely useful and genuinely identifying —
          // it starts with somebody's name on Windows. The screen puts it in
          // Advanced; the document never carries it.
          detail: desktop.hasFolder ? null : 'Nothing to serve until one is',
        ),
      );
      sources.add(
        SourceFacts(
          kind: SourceKind.server,
          label: 'Library server',
          state: desktop.isServerRunning ? 'Running' : 'Stopped',
          detail: desktop.serverError,
        ),
      );

      final paired = desktop.pairedDevices;
      for (var i = 0; i < paired.length; i++) {
        sources.add(
          SourceFacts(
            kind: SourceKind.pairedPhone,
            label: 'Phone ${i + 1}',
            displayName: paired[i].name,
            state: 'Paired',
            detail: pluralize(paired[i].trackCount, 'song'),
          ),
        );
      }
    }

    if (mobile != null) {
      final devices = mobile.devices;
      for (var i = 0; i < devices.length; i++) {
        final device = devices[i];
        sources.add(
          SourceFacts(
            kind: SourceKind.computer,
            label: 'Computer ${i + 1}',
            displayName: device.name,
            state: _describeLink(mobile.linkFor(device.id)),
            detail: joinParts([
              describeLibraryKind(device.kind),
              mobile.isReachable(device.id) ? 'reachable' : 'not answering',
              pluralize(device.trackCount, 'song'),
              if (device.hidden) 'hidden from browsing',
            ]),
          ),
        );
      }
    }

    for (final plugin in plugins.installed) {
      sources.add(
        SourceFacts(
          kind: SourceKind.plugin,
          // A reverse-DNS plugin id is the developer's, not the tester's, and
          // it is the one string that identifies which code is running.
          label: plugin.id,
          displayName: plugin.name,
          state: plugin.enabled ? 'Enabled' : 'Disabled',
          detail: joinParts([
            'v${plugin.version}',
            if (plugin.capabilities.isNotEmpty) plugin.capabilities.join(', '),
          ]),
        ),
      );
    }

    return List.unmodifiable(sources);
  }

  static String _describeLink(LinkState link) => switch (link) {
        LinkState.unpaired => 'Not paired',
        LinkState.offline => 'Offline',
        LinkState.searching => 'Searching',
        LinkState.incompatible => 'Version mismatch',
        LinkState.connected => 'Connected',
      };

  /// Whose library a paired device holds, in the words the app already uses.
  static String describeLibraryKind(LibraryKind kind) => switch (kind) {
        LibraryKind.thisDevice => 'this device',
        LibraryKind.myComputer => 'my computer',
        LibraryKind.sharedLibrary => 'shared library',
        LibraryKind.pluginSource => 'plugin service',
      };

  static PlaybackFacts _gatherPlayback(
    PlayerController player,
    SoundController sound,
  ) {
    final track = player.current;

    return PlaybackFacts(
      engineState: _describeEngineState(player),
      hasTrack: player.hasTrack,
      queueLength: player.queue.length,
      queueIndex: player.index,
      sourceType: track == null ? null : describeSourceType(track),
      format: track?.format,
      lastError: player.lastError,
      lastFailure: Log.last(LogSubsystem.playback),
      // The category, never `route.name` — that is the hardware's own name and
      // people call their headphones after themselves.
      outputRoute: sound.route.kind.name,
      soundEngine: sound.engine.detail,
      hasSoundEngine: sound.hasEngine,
    );
  }

  /// Buffering is reported ahead of playing, because a player that says it is
  /// playing while the engine is still filling its buffer is exactly the state
  /// somebody reaches for the diagnostics screen to understand.
  static String _describeEngineState(PlayerController player) {
    if (!player.hasTrack) return 'Nothing loaded';
    if (player.isBuffering) return 'Buffering';
    return player.isPlaying ? 'Playing' : 'Paused';
  }

  /// Where the audio for [track] is being fetched from.
  ///
  /// Three answers, and the order matters: a downloaded plugin track plays off
  /// the disk like any other file, so "is there a local copy" is asked before
  /// "whose catalogue is this".
  static String describeSourceType(Track track) {
    if (track.isPlayableOffline) return 'Local file on this device';
    if (track.isPluginTrack) return 'Streamed from a plugin';
    return 'Streamed from a paired computer';
  }

  // -------------------------------------------------------------- rendering

  /// The whole document, as plain text.
  ///
  /// Written to be pasted somewhere — a chat with a developer, a message to an
  /// AI, a GitHub issue — by somebody who will not explain it first. So it
  /// says what it is at the top, labels every section in words rather than in
  /// field names, and puts the log tail last where it can be skipped.
  String render() {
    final buffer = StringBuffer()
      ..writeln('SWAYVE DIAGNOSTIC REPORT')
      ..writeln('========================')
      ..writeln()
      ..writeln(
        'Written by the Diagnostics screen inside Swayve, a local-first music '
        'player. Everything below was read out of the running app at the '
        'moment the report was taken.',
      )
      ..writeln()
      ..writeln(
        'It contains no music, no account details and no tokens. Device names, '
        'network addresses and file paths are left out on purpose.',
      )
      ..writeln()
      ..writeln('Taken  ${_stamp(capturedAt)}');

    _renderApp(buffer);
    _renderDevice(buffer);
    _renderLibrary(buffer);
    _renderSources(buffer);
    _renderPlayback(buffer);
    _renderErrors(buffer);
    _renderCrashes(buffer);
    _renderTail(buffer);

    return buffer.toString();
  }

  void _renderApp(StringBuffer buffer) {
    _heading(buffer, 'APP', 'Which build this is.');
    _field(buffer, 'Version', app.version);
    _field(buffer, 'Build', '${app.buildNumber}');
    _field(buffer, 'Channel', app.channel);
    _field(buffer, 'Mode', app.isRelease ? 'release' : 'debug');
    _field(buffer, 'Build label', app.buildLabel);

    final length = app.sessionLength(capturedAt);
    _field(
      buffer,
      'Session',
      length == null
          ? null
          : '${formatDurationLong(length)} (since the first line in the log)',
    );
  }

  void _renderDevice(StringBuffer buffer) {
    _heading(buffer, 'DEVICE', 'What it is running on.');
    _field(buffer, 'Platform', device.platform);
    _field(buffer, 'OS', device.osVersion);
    _field(
      buffer,
      'Role',
      device.role.isDesktop
          ? 'desktop (holds the library and serves it)'
          : 'mobile (syncs from a computer and plays)',
    );
    buffer.writeln('  ${DeviceFacts.modelNote}');
  }

  void _renderLibrary(StringBuffer buffer) {
    _heading(buffer, 'LIBRARY', 'How much music this device knows about.');
    _field(buffer, 'Tracks', '${library.trackCount}');
    _field(buffer, 'Albums', '${library.albumCount}');
    _field(buffer, 'Artists', '${library.artistCount}');
    _field(buffer, 'On this device', '${library.downloadedCount}');
    _field(buffer, 'Storage used', formatBytes(library.storageUsedBytes));
    _field(buffer, 'Busy', library.activity ?? 'No — idle');
    if (library.pendingCount > 0) {
      _field(buffer, 'Not fetched yet', '${library.pendingCount}');
    }
    if (library.lastScanAt != null) {
      _field(buffer, 'Last scan', _stamp(library.lastScanAt!));
    }
    if (library.lastSyncAt != null) {
      _field(buffer, 'Last sync', _stamp(library.lastSyncAt!));
    }
  }

  void _renderSources(StringBuffer buffer) {
    _heading(
      buffer,
      'SOURCES',
      'Everywhere music can come from, and whether it is answering.',
    );
    if (sources.isEmpty) {
      buffer.writeln('  None registered.');
      return;
    }
    for (final source in sources) {
      final detail = source.detail;
      buffer.writeln(
        '  ${_pad(source.label)}${source.state}'
        '${detail == null || detail.isEmpty ? '' : '  ($detail)'}',
      );
    }
  }

  void _renderPlayback(StringBuffer buffer) {
    _heading(buffer, 'PLAYBACK', 'What the audio engine is doing.');
    _field(buffer, 'State', playback.engineState);
    _field(
      buffer,
      'Queue',
      playback.queueLength == 0
          ? 'Empty'
          : '${playback.queueIndex + 1} of ${playback.queueLength}',
    );
    if (playback.hasTrack) {
      _field(buffer, 'Source', playback.sourceType);
      _field(buffer, 'Format', playback.format);
    }
    _field(buffer, 'Output', playback.outputRoute);
    _field(
      buffer,
      'Sound engine',
      playback.hasSoundEngine ? playback.soundEngine : 'None on this platform',
    );
    _field(buffer, 'Last message', playback.lastError, omitWhenNull: true);

    final failure = playback.lastFailure;
    if (failure != null) {
      buffer.writeln('  Last logged failure:');
      _indented(buffer, failure.lineWithStack);
    }
  }

  void _renderErrors(StringBuffer buffer) {
    _heading(
      buffer,
      'ERRORS',
      'How much has gone wrong since the app was opened.',
    );
    for (final level in LogLevel.values) {
      _field(buffer, level.label, '${errors.counts[level] ?? 0}');
    }

    if (errors.recent.isEmpty) {
      buffer.writeln('  Nothing at warning level or above.');
      return;
    }

    buffer.writeln('  Most recent, newest first:');
    for (final event in errors.recent) {
      _indented(buffer, event.line);
    }
  }

  void _renderCrashes(StringBuffer buffer) {
    _heading(buffer, 'CRASHES', 'Reports left behind by earlier sessions.');
    if (!crashes.available) {
      buffer.writeln('  The crash log could not be read.');
      return;
    }
    _field(buffer, 'On record', '${crashes.count}');
    if (crashes.mostRecent != null) {
      _field(buffer, 'Most recent', _stamp(crashes.mostRecent!));
    } else if (crashes.count > 0) {
      buffer.writeln('  The crash log carries no readable timestamp.');
    }
  }

  void _renderTail(StringBuffer buffer) {
    _heading(
      buffer,
      'RECENT LOG',
      'The last ${tail.length} lines, oldest first. '
          'Columns are time, level, subsystem, then what happened.',
    );
    if (tail.isEmpty) {
      buffer.writeln('  Nothing has been logged.');
      return;
    }
    for (final event in tail) {
      _indented(buffer, event.line);
    }
  }

  /// The width every label is padded to, so a section reads as two columns.
  static const int _labelWidth = 16;

  static void _heading(StringBuffer buffer, String title, String explanation) {
    buffer
      ..writeln()
      ..writeln(title)
      ..writeln('-' * title.length)
      ..writeln(explanation);
  }

  /// One `label   value` line.
  ///
  /// A null [value] renders as "Not available" rather than disappearing,
  /// because a fact the app could not produce is itself a finding — unless
  /// [omitWhenNull], for the rows that are only interesting when they have
  /// something to say.
  static void _field(
    StringBuffer buffer,
    String label,
    String? value, {
    bool omitWhenNull = false,
  }) {
    if (value == null && omitWhenNull) return;
    buffer.writeln('  ${_pad(label)}${value ?? 'Not available'}');
  }

  /// [label] widened to the value column.
  ///
  /// A label already at or past the column keeps a two-space gap rather than
  /// running into its own value: a plugin id is longer than any label this
  /// document was laid out for, and `com.example.sourceEnabled` is not a line
  /// anybody can read.
  static String _pad(String label) => label.length >= _labelWidth
      ? '$label  '
      : label.padRight(_labelWidth);

  /// Writes a possibly multi-line block indented under its section.
  static void _indented(StringBuffer buffer, String block) {
    for (final line in block.split('\n')) {
      buffer.writeln('    $line');
    }
  }

  /// `2026-08-18 14:03:11` — sortable, unambiguous in every country, and
  /// without the timezone offset, which would say where the tester lives.
  static String _stamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}
