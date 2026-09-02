import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/diagnostics/diagnostic_report.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_role.dart';

/// The exported document.
///
/// [DiagnosticReport.render] is the half of the diagnostics feature that gets
/// pasted into somebody else's chat window, which makes it the half worth
/// testing hardest: it has to be readable by a stranger, it has to be honest
/// about what it does not know, and it must not carry anything the tester
/// would not have chosen to send.
///
/// None of this needs a widget tree, a database or an audio engine, which is
/// the whole reason the gathering and the rendering are separate classes.
void main() {
  final captured = DateTime(2026, 8, 18, 14, 3, 11);

  LogEvent event(
    String message, {
    LogLevel level = LogLevel.info,
    LogSubsystem subsystem = LogSubsystem.app,
    int minute = 0,
    String? error,
    String? stack,
  }) {
    return LogEvent(
      time: DateTime(2026, 8, 18, 14, minute),
      level: level,
      subsystem: subsystem,
      message: message,
      error: error,
      stack: stack,
    );
  }

  Track track({
    SyncState syncState = SyncState.remote,
    String? localPath,
    String? mediaId,
  }) {
    return Track(
      id: 't1',
      hash: 'h1',
      title: 'Squabble Up',
      artist: 'Kendrick Lamar',
      albumArtist: 'Kendrick Lamar',
      album: 'GNX',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: localPath,
      mediaId: mediaId,
      syncState: syncState,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );
  }

  DiagnosticReport report({
    AppFacts? app,
    DeviceFacts? device,
    LibraryFacts? library,
    List<SourceFacts>? sources,
    PlaybackFacts? playback,
    ErrorFacts? errors,
    CrashFacts? crashes,
    List<LogEvent>? tail,
  }) {
    return DiagnosticReport(
      capturedAt: captured,
      app:
          app ??
          AppFacts(
            version: '1.2.0-beta.1',
            buildNumber: 7,
            channel: 'beta',
            isRelease: true,
            buildLabel: '1.2.0-beta.1 (7) beta',
            sessionSince: DateTime(2026, 8, 18, 13),
          ),
      device:
          device ??
          const DeviceFacts(
            platform: 'iOS',
            osVersion: 'Version 18.5 (Build 22F76)',
            role: AppRole.mobile,
          ),
      library:
          library ??
          const LibraryFacts(
            trackCount: 1204,
            albumCount: 98,
            artistCount: 44,
            downloadedCount: 210,
            storageUsedBytes: 1024 * 1024 * 512,
          ),
      sources: sources ?? const [],
      playback:
          playback ??
          const PlaybackFacts(
            engineState: 'Nothing loaded',
            hasTrack: false,
            queueLength: 0,
            queueIndex: -1,
            outputRoute: 'speaker',
            soundEngine: 'None',
            hasSoundEngine: false,
          ),
      errors: errors ?? const ErrorFacts(counts: {}, recent: []),
      crashes: crashes ?? CrashFacts.none,
      tail: tail ?? const [],
    );
  }

  group('the document as a whole', () {
    test('says what it is and where it came from, before any data', () {
      final text = report().render();

      expect(text, startsWith('SWAYVE DIAGNOSTIC REPORT'));
      // A person reading this cold has to be able to tell what produced it.
      expect(text, contains('local-first music player'));
      expect(text, contains('Diagnostics screen'));
      expect(text, contains('Taken  2026-08-18 14:03:11'));
    });

    test('makes the privacy promise in the document, not only on screen', () {
      // The screen says it next to the button. The document says it again,
      // because the person deciding whether to forward it is often not the
      // person who pressed the button.
      final text = report().render();

      expect(text, contains('no music'));
      expect(text, contains('no account details'));
      expect(text, contains('no tokens'));
      expect(text, contains('Device names, network addresses and file paths'));
    });

    test('carries every section, in the order the screen shows them', () {
      final text = report().render();
      const headings = [
        'APP',
        'DEVICE',
        'LIBRARY',
        'SOURCES',
        'PLAYBACK',
        'ERRORS',
        'CRASHES',
        'RECENT LOG',
      ];

      var cursor = 0;
      for (final heading in headings) {
        final at = text.indexOf('\n$heading\n', cursor);
        expect(at, greaterThan(-1), reason: '$heading is missing');
        cursor = at;
      }
    });

    test('explains each section rather than only labelling it', () {
      // The audience includes people who have never seen this app's source.
      final text = report().render();
      expect(text, contains('Which build this is.'));
      expect(text, contains('Everywhere music can come from'));
      expect(text, contains('Columns are time, level, subsystem'));
    });
  });

  group('honesty about what it does not know', () {
    test('a missing session length says so instead of reading as zero', () {
      final text = report(
        app: const AppFacts(
          version: '1.2.0-beta.1',
          buildNumber: 7,
          channel: 'beta',
          isRelease: false,
          buildLabel: '1.2.0-beta.1 (7) beta debug',
        ),
      ).render();

      expect(text, contains('Session         Not available'));
      expect(text, isNot(contains('0 sec')));
    });

    test(
      'says the log has nothing in it rather than printing a blank tail',
      () {
        expect(report().render(), contains('Nothing has been logged.'));
      },
    );

    test('never claims a device model, and says why', () {
      final text = report().render();
      expect(text, contains('Device model is not collected'));
    });

    test(
      'a crash log that could not be read is not a clean bill of health',
      () {
        final text = report(crashes: CrashFacts.unknown).render();
        expect(text, contains('The crash log could not be read.'));
        expect(text, isNot(contains('On record       0')));
      },
    );
  });

  group('what is deliberately left out', () {
    test("a paired computer's own name never reaches the document", () {
      final text = report(
        sources: const [
          SourceFacts(
            kind: SourceKind.computer,
            label: 'Computer 1',
            displayName: "Sean's iMac",
            state: 'Connected',
            detail: 'my computer · reachable · 1204 songs',
          ),
        ],
      ).render();

      expect(text, contains('Computer 1'));
      expect(text, contains('Connected'));
      // The screen shows the name; a document being forwarded to a stranger
      // does not.
      expect(text, isNot(contains('Sean')));
    });

    test(
      'a plugin is named by its id, which identifies code and not a person',
      () {
        final text = report(
          sources: const [
            SourceFacts(
              kind: SourceKind.plugin,
              label: 'com.example.source',
              displayName: 'Example Source',
              state: 'Enabled',
              detail: 'v0.3.1',
            ),
          ],
        ).render();

        expect(text, contains('com.example.source'));
        expect(text, contains('Enabled'));
      },
    );

    test('an empty source list is stated rather than left blank', () {
      expect(report().render(), contains('None registered.'));
    });

    test('a name longer than the label column keeps its gap', () {
      // A reverse-DNS plugin id is longer than anything the two-column layout
      // was measured for, and running it into its own state produced
      // "com.example.sourceEnabled" — a word, not a row.
      final text = report(
        sources: const [
          SourceFacts(
            kind: SourceKind.plugin,
            label: 'com.example.source',
            state: 'Enabled',
          ),
        ],
      ).render();

      expect(text, contains('com.example.source  Enabled'));
    });
  });

  group('the log tail', () {
    test('is oldest first, the way a terminal would have shown it', () {
      final text = report(
        tail: [
          event('first', minute: 1),
          event('second', minute: 2),
          event('third', minute: 3),
        ],
      ).render();

      expect(text.indexOf('first'), lessThan(text.indexOf('second')));
      expect(text.indexOf('second'), lessThan(text.indexOf('third')));
    });

    test('renders each event through its own line format', () {
      final text = report(
        tail: [
          event(
            'Source timed out',
            level: LogLevel.warn,
            subsystem: LogSubsystem.plugin,
            minute: 32,
          ),
        ],
      ).render();

      expect(text, contains('[14:32:00] WARN  PLUGIN    Source timed out'));
    });
  });

  group('errors and playback', () {
    test('counts every level, including the quiet ones', () {
      final text = report(
        errors: const ErrorFacts(
          counts: {LogLevel.debug: 120, LogLevel.warn: 2, LogLevel.error: 1},
          recent: [],
        ),
      ).render();

      expect(text, contains('DEBUG           120'));
      expect(text, contains('WARN            2'));
      expect(text, contains('ERROR           1'));
      // A level nothing reached still gets a line, so a reader can tell the
      // difference between "none" and "not counted".
      expect(text, contains('FATAL           0'));
    });

    test('a clean session says so in words', () {
      expect(report().render(), contains('Nothing at warning level or above.'));
    });

    test("the last playback failure arrives with its stack", () {
      final text = report(
        playback: PlaybackFacts(
          engineState: 'Paused',
          hasTrack: true,
          queueLength: 12,
          queueIndex: 3,
          outputRoute: 'airPods',
          soundEngine: 'AVAudioEngine — 64-bit',
          hasSoundEngine: true,
          sourceType: 'Streamed from a paired computer',
          format: 'flac',
          lastError: 'This song could not be reached.',
          lastFailure: event(
            'Stream would not open',
            level: LogLevel.error,
            subsystem: LogSubsystem.playback,
            minute: 40,
            error: 'SocketException',
            stack: '#0 open',
          ),
        ),
      ).render();

      expect(text, contains('Queue           4 of 12'));
      expect(text, contains('Source          Streamed from a paired computer'));
      expect(text, contains('Last logged failure:'));
      expect(text, contains('#0 open'));
    });

    test('a track that is not loaded contributes no source or format row', () {
      final text = report().render();
      expect(text, contains('State           Nothing loaded'));
      expect(text, isNot(contains('Format')));
    });
  });

  group('where a track is playing from', () {
    test('a downloaded copy is a local file, whoever it came from', () {
      expect(
        DiagnosticReport.describeSourceType(
          track(syncState: SyncState.downloaded, localPath: '/audio/t1.flac'),
        ),
        'Local file on this device',
      );
      // Downloaded wins over the plugin it originally came from: the bytes
      // are on the disk, and that is what a playback bug turns on.
      expect(
        DiagnosticReport.describeSourceType(
          track(
            syncState: SyncState.downloaded,
            localPath: '/audio/t1.flac',
            mediaId: 'plugin:track:1',
          ),
        ),
        'Local file on this device',
      );
    });

    test('a plugin track with no copy is streamed from the plugin', () {
      expect(
        DiagnosticReport.describeSourceType(track(mediaId: 'plugin:track:1')),
        'Streamed from a plugin',
      );
    });

    test('anything else is coming over the network from a computer', () {
      expect(
        DiagnosticReport.describeSourceType(track()),
        'Streamed from a paired computer',
      );
    });
  });

  group('reading the crash file', () {
    test('takes the newest crash marker as the most recent crash', () {
      const text = '''
=== crash 2026-08-01T09:15:00.000 · zone · Swayve 1.2.0 ===
Bad state
=== crash 2026-08-17T22:04:59.123 · flutter · Swayve 1.2.0 ===
Bad state again
--- leading up to it ---
[22:04:58] WARN  PLUGIN    Source timed out
''';

      final facts = CrashFacts.fromCrashLog(count: 2, text: text);
      expect(facts.count, 2);
      expect(facts.available, isTrue);
      expect(facts.mostRecent, DateTime(2026, 8, 17, 22, 4, 59));
    });

    test('falls back to any timestamp when the marker has moved on', () {
      final facts = CrashFacts.fromCrashLog(
        count: 1,
        text: 'something broke at 2026-08-17 22:04:59 and that was that',
      );
      expect(facts.mostRecent, DateTime(2026, 8, 17, 22, 4, 59));
    });

    test('invents nothing when the file carries no date at all', () {
      final facts = CrashFacts.fromCrashLog(count: 1, text: 'Bad state');
      expect(facts.count, 1);
      expect(facts.mostRecent, isNull);
      expect(
        report(crashes: facts).render(),
        contains('The crash log carries no readable timestamp.'),
      );
    });

    test('an empty file is no crashes, not an unreadable one', () {
      final facts = CrashFacts.fromCrashLog(count: 0, text: '');
      expect(facts.available, isTrue);
      expect(facts.count, 0);
    });
  });
}
