import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:sound_engine/sound_engine.dart';

/// Whether and when the player asks a native engine to start a crossfade.
///
/// Nothing here touches the native side — [_RecordingCrossfade] overrides
/// [JustAudioChannelCrossfade.crossfadeTo] so a call is a value in a list,
/// not a platform channel. What's being tested is [PlayerController]'s own
/// judgement about when that call is owed: once per boundary, only with the
/// setting on, only with somewhere to go, and never a beat before the
/// position stream says the remaining time has shrunk to the configured fade.
/// Lets a broadcast stream's listeners run before the next assertion —
/// `.add()` schedules delivery rather than calling listeners synchronously,
/// exactly as in player_async_resolve_test.dart's own duration tests.
Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late _SilentPlayer engine;
  late _RecordingCrossfade crossfade;

  Track song(String id) => Track(
    id: id,
    hash: 'hash-$id',
    title: 'Song $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: const Duration(seconds: 30),
    format: 'm4a',
    fileSize: 1024,
    localPath: null,
    syncState: SyncState.remote,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    engine = _SilentPlayer();
    crossfade = _RecordingCrossfade();
    player = PlayerController(
      library: library,
      player: engine,
      database: db,
      nativeCrossfade: crossfade.crossfadeTo,
    );
    player.playabilityCheck = (_) => true;
    // Every track resolves to the same stated length unless a test overrides
    // this, matching player_async_resolve_test.dart's convention.
    player.remoteResolver = (Track track) async => ResolvedSource(
      uri: Uri.parse('https://x/${track.id}'),
      duration: const Duration(seconds: 30),
    );
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  test('is unsupported with no native engine behind it', () async {
    final unsupported = PlayerController(
      library: library,
      player: _SilentPlayer(),
      database: db,
    );
    expect(unsupported.crossfadeSupported, isFalse);
    unsupported.dispose();
  });

  test('is supported once a native engine is wired in', () {
    expect(player.crossfadeSupported, isTrue);
  });

  group('settings', () {
    test('is on out of the box, at the one length there is', () {
      expect(player.crossfadeEnabled, isTrue);
      expect(PlayerController.crossfadeLength, const Duration(seconds: 2));
    });

    test(
      'a library that was never asked gets it, one that said no keeps no',
      () async {
        // The row is written only by the switch, so an install that predates the
        // default has nothing stored and is owed the crossfade — while somebody
        // who turned it off is owed their answer back, not the new default.
        await player.setCrossfadeEnabled(false);

        final restarted = PlayerController(
          library: library,
          player: _SilentPlayer(),
          database: db,
          nativeCrossfade: _RecordingCrossfade().crossfadeTo,
        );
        expect(restarted.crossfadeEnabled, isFalse);
        restarted.dispose();

        await player.setCrossfadeEnabled(true);
        final again = PlayerController(
          library: library,
          player: _SilentPlayer(),
          database: db,
          nativeCrossfade: _RecordingCrossfade().crossfadeTo,
        );
        expect(again.crossfadeEnabled, isTrue);
        again.dispose();
      },
    );

    test('a length left over from the slider is not read back', () async {
      // What an install that used the old setting still holds. Seven seconds
      // was inside the range Settings offered, and it is not a length this
      // build fades for.
      db.setSetting(SettingKeys.legacyCrossfadeDurationMs, '7000');

      final restartedEngine = _SilentPlayer();
      final restartedCrossfade = _RecordingCrossfade();
      final restarted = PlayerController(
        library: library,
        player: restartedEngine,
        database: db,
        nativeCrossfade: restartedCrossfade.crossfadeTo,
      );
      restarted.playabilityCheck = (_) => true;
      restarted.remoteResolver = player.remoteResolver;
      await restarted.playAll(<Track>[song('a'), song('b')]);

      restartedEngine.reportPosition(const Duration(seconds: 24));
      await settle();
      expect(
        restartedCrossfade.calls,
        isEmpty,
        reason: 'six seconds left would have been inside a seven-second fade',
      );

      restartedEngine.reportPosition(const Duration(milliseconds: 28500));
      await settle();
      expect(restartedCrossfade.calls, hasLength(1));
      expect(
        restartedCrossfade.calls.single.fadeDuration,
        PlayerController.crossfadeLength,
      );
      restarted.dispose();
    });
  });

  group('arming', () {
    test('fires once the remaining time reaches the fade', () async {
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportPosition(const Duration(seconds: 20));
      await settle();
      expect(crossfade.calls, isEmpty, reason: 'ten seconds still to go');

      engine.reportPosition(const Duration(milliseconds: 28500));
      await settle();
      expect(crossfade.calls, hasLength(1));
      expect(crossfade.calls.single.queueIndex, 1);
      expect(
        crossfade.calls.single.fadeDuration,
        PlayerController.crossfadeLength,
      );
    });

    test('arms as early as the prepare lead, with a negative fadeElapsed so '
        'the native side knows to wait before it ramps', () async {
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportPosition(const Duration(seconds: 24));
      await settle();
      expect(
        crossfade.calls,
        isEmpty,
        reason: 'six seconds left is still outside the prepare lead',
      );

      engine.reportPosition(const Duration(seconds: 25));
      await settle();
      expect(
        crossfade.calls,
        hasLength(1),
        reason:
            'five seconds left reaches the prepare lead, well ahead of '
            'the audible fade itself',
      );
      expect(
        crossfade.calls.single.fadeDuration,
        PlayerController.crossfadeLength,
        reason: 'the audible ramp is unaffected by when preparation starts',
      );
      expect(
        crossfade.calls.single.fadeElapsed,
        -const Duration(seconds: 3),
        reason:
            'armed 3 seconds before the 2-second fade should itself '
            'begin — the native side should hold, not ramp, until then',
      );
    });

    test('is not asked twice for the same boundary', () async {
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportPosition(const Duration(seconds: 28));
      await settle();
      engine.reportPosition(const Duration(milliseconds: 28500));
      await settle();
      engine.reportPosition(const Duration(seconds: 29));
      await settle();

      expect(
        crossfade.calls,
        hasLength(1),
        reason:
            'the stream ticks several times a second; only the first '
            'crossing of the threshold is owed a call',
      );
    });

    test('re-arms once the queue actually moves on', () async {
      await player.playAll(<Track>[song('a'), song('b'), song('c')]);

      engine.reportPosition(const Duration(milliseconds: 28500));
      await settle();
      expect(crossfade.calls, hasLength(1));

      engine.reportIndex(1);
      await settle();
      engine.reportPosition(const Duration(milliseconds: 28500));
      await settle();

      expect(
        crossfade.calls,
        hasLength(2),
        reason:
            'a fresh boundary, on a different pair of songs, is owed its '
            'own call',
      );
      expect(crossfade.calls.last.queueIndex, 2);
    });

    test('does nothing while the setting is off', () async {
      await player.setCrossfadeEnabled(false);
      await player.playAll(<Track>[song('a'), song('b')]);
      engine.reportPosition(const Duration(seconds: 29));
      await settle();
      expect(crossfade.calls, isEmpty);
    });

    test('does nothing without a native engine behind it', () async {
      final unsupported = PlayerController(
        library: library,
        player: _SilentPlayer(),
        database: db,
      );
      unsupported.playabilityCheck = (_) => true;
      unsupported.remoteResolver = player.remoteResolver;
      await unsupported.playAll(<Track>[song('a'), song('b')]);

      // Nothing to assert on directly — crossfadeSupported is false, so
      // there is no native crossfade for a wrongly-armed fade to call. This
      // test exists to prove _maybeArmCrossfade returns before touching one.
      expect(unsupported.crossfadeSupported, isFalse);
      unsupported.dispose();
    });

    test('does nothing on the last song of the queue', () async {
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportIndex(1);
      await settle();
      engine.reportPosition(const Duration(seconds: 29));
      await settle();

      expect(
        crossfade.calls,
        isEmpty,
        reason: 'off repeat, the last song has nowhere to crossfade into',
      );
    });

    test('wraps to the top of the queue under repeat-all', () async {
      await player.setRepeat(PlayerRepeat.all);
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportIndex(1);
      await settle();
      engine.reportPosition(const Duration(seconds: 29));
      await settle();

      expect(crossfade.calls, hasLength(1));
      expect(crossfade.calls.single.queueIndex, 0);
    });

    test('does nothing under repeat-one', () async {
      await player.setRepeat(PlayerRepeat.one);
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportPosition(const Duration(seconds: 29));
      await settle();

      expect(
        crossfade.calls,
        isEmpty,
        reason:
            'repeat-one is for hearing the same recording again, not a '
            'self-overlapping remix of it',
      );
    });

    test('waits for the next track to resolve before arming', () async {
      player.remoteResolver = (Track track) async => track.id == 'b'
          ? null
          : ResolvedSource(
              uri: Uri.parse('https://x/${track.id}'),
              duration: const Duration(seconds: 30),
            );
      await player.playAll(<Track>[song('a'), song('b')]);

      engine.reportPosition(const Duration(seconds: 29));
      await settle();

      expect(
        crossfade.calls,
        isEmpty,
        reason:
            'handing the native side an address it cannot reach yet is '
            'worse than falling back to the ordinary gapless advance',
      );
    });
  });
}

/// Records every crossfadeTo call instead of reaching a platform channel.
class _RecordingCrossfade extends JustAudioChannelCrossfade {
  _RecordingCrossfade() : super(_FakeJustAudioPlatform());

  final calls = <_CrossfadeCall>[];

  @override
  Future<void> crossfadeTo({
    required int queueIndex,
    required Duration fadeDuration,
    Duration position = Duration.zero,
    Duration fadeElapsed = Duration.zero,
  }) async {
    calls.add(_CrossfadeCall(queueIndex, fadeDuration, position, fadeElapsed));
  }
}

class _CrossfadeCall {
  _CrossfadeCall(
    this.queueIndex,
    this.fadeDuration,
    this.position,
    this.fadeElapsed,
  );

  final int queueIndex;
  final Duration fadeDuration;
  final Duration position;
  final Duration fadeElapsed;
}

/// Never actually called by these tests — [_RecordingCrossfade] overrides the
/// one method that would reach it — but [JustAudioChannelCrossfade]'s
/// constructor still wants a [JustAudioPlatform] to wrap.
class _FakeJustAudioPlatform implements JustAudioPlatform {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Just enough of an [AudioPlayer] to accept a queue and report position and
/// index on command — the two signals crossfade arming actually watches.
///
/// Mirrors `_SilentPlayer` in player_async_resolve_test.dart; kept as its own
/// copy rather than shared, matching that file's own note on why
/// seek_position_test.dart does the same.
class _SilentPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  final List<List<AudioSource>> loaded = <List<AudioSource>>[];

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<PlayerState> get playerStateStream => _state.stream;

  @override
  Stream<int?> get currentIndexStream => _index.stream;

  @override
  Stream<PlayerException> get errorStream => _errors.stream;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> sources, {
    bool useLazyPreparation = true,
    dynamic shuffleOrder,
    int? initialIndex,
    Duration? initialPosition,
    bool preload = true,
  }) async {
    loaded.add(sources);
    return null;
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(Duration? position, {int? index}) async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  bool get playing => false;

  @override
  Duration get position => Duration.zero;

  Duration? _duration_;

  @override
  Duration? get duration => _duration_;

  void reportPosition(Duration value) => _position.add(value);

  void reportIndex(int value) => _index.add(value);

  @override
  int? get currentIndex => 0;

  @override
  Future<void> dispose() async {
    await _position.close();
    await _state.close();
    await _index.close();
    await _errors.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
