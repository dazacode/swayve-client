import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';

/// Picking a song up where it was left.
///
/// `playAll` takes a start position so that Continue listening can resume
/// rather than restart, and the whole of the difficulty is that the song it
/// was asked to start is not necessarily the song it ends up starting.
/// Unplayable tracks are filtered out of a queue and shuffle rolls what is
/// left, so a position handed in against index 3 can arrive at a completely
/// different recording — and two minutes into the wrong song reads as the app
/// losing its place rather than as the shuffle it actually was.
///
/// These are about the refusals. The position landing correctly is the easy
/// half and gets one test; the four ways it must be dropped get the rest,
/// because every one of them is a bug that would be very hard to recognise
/// from the outside.
void main() {
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late _RecordingPlayer engine;

  Track song(
    String id, {
    Duration duration = const Duration(minutes: 3),
    bool held = true,
  }) => Track(
    id: id,
    hash: 'hash-$id',
    title: 'Song $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: duration,
    format: 'm4a',
    fileSize: 1024,
    // Held on this device by default, so nothing needs an address resolved and
    // the queue survives `playAll`'s playability filter untouched. A song asked
    // for with `held: false` is the only kind `playabilityCheck` is consulted
    // about at all — `_canPlay` short-circuits on `isPlayableOffline`, so a
    // downloaded track cannot be filtered out however the check answers.
    localPath: held ? '/audio/$id.m4a' : null,
    syncState: held ? SyncState.downloaded : SyncState.remote,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    engine = _RecordingPlayer();
    player = PlayerController(library: library, player: engine, database: db);
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  group('resuming a song', () {
    test('opens the queue at the stored position', () async {
      await player.playAll(
        <Track>[song('a'), song('b'), song('c')],
        startIndex: 1,
        startAt: const Duration(minutes: 1, seconds: 14),
      );

      expect(engine.openedAt, const Duration(minutes: 1, seconds: 14));
      expect(engine.openedIndex, 1);
    });

    test(
      'hands the position to the engine rather than seeking afterwards',
      () async {
        // The distinction is audible. A seek after playback has started plays a
        // fraction of a second from the top of the song first, which is exactly
        // the "wrong song for a moment" that makes resuming feel broken.
        await player.playAll(
          <Track>[song('a')],
          startIndex: 0,
          startAt: const Duration(seconds: 30),
        );

        expect(engine.openedAt, const Duration(seconds: 30));
        expect(engine.seeks, isEmpty);
      },
    );

    test('starts at the top when no position was asked for', () async {
      await player.playAll(<Track>[song('a'), song('b')], startIndex: 1);

      expect(engine.openedAt, Duration.zero);
    });
  });

  group('refusing a position that no longer describes anything', () {
    test('drops it when no song was named', () async {
      // A position with no index is a caller asking to begin part-way through
      // "whatever comes first", which is not a thing anybody means.
      await player.playAll(<Track>[
        song('a'),
        song('b'),
      ], startAt: const Duration(seconds: 45));

      expect(engine.openedAt, Duration.zero);
    });

    test('drops it when the queue rolled onto a different song', () async {
      // Shuffle re-orders around the anchor, and `_rolled` is free to put a
      // different track at the opening index. Whatever ends up first, the
      // position may only be applied if it is still the song that was asked
      // for — so this asserts the pairing, not a fixed outcome.
      await player.playAll(
        <Track>[for (var i = 0; i < 12; i++) song('t$i')],
        startIndex: 4,
        shuffle: true,
        startAt: const Duration(minutes: 1),
      );

      final opened = player.current;
      expect(opened, isNotNull);
      if (opened!.id == 't4') {
        expect(engine.openedAt, const Duration(minutes: 1));
      } else {
        expect(engine.openedAt, Duration.zero);
      }
    });

    test('drops it when the named song was filtered out of the queue', () async {
      // The anchor cannot be played, so something else opens the queue. It is
      // not a song to drop somebody a minute into.
      //
      // `b` is deliberately not downloaded: a held file is playable whatever
      // the check says, so filtering it out has to be arranged through the one
      // case the check actually governs.
      player.playabilityCheck = (_) => false;

      await player.playAll(
        <Track>[song('a'), song('b', held: false), song('c')],
        startIndex: 1,
        startAt: const Duration(minutes: 1),
      );

      expect(player.current?.id, isNot('b'));
      expect(engine.openedAt, Duration.zero);
    });

    test('drops a position at or past the end of the song', () async {
      // A resume point is only ever written for a song left in the middle, but
      // a row can outlive the rules that wrote it. Opening a track past its own
      // duration ends it instantly and advances, which looks exactly like a
      // song that refuses to play.
      await player.playAll(
        <Track>[song('a', duration: const Duration(minutes: 3))],
        startIndex: 0,
        startAt: const Duration(minutes: 3, seconds: 30),
      );

      expect(engine.openedAt, Duration.zero);
    });

    test('drops a position within a breath of the end', () async {
      // Two seconds of margin: a position this close to the end is the same
      // situation as one past it and deserves the same answer.
      await player.playAll(
        <Track>[song('a', duration: const Duration(minutes: 3))],
        startIndex: 0,
        startAt: const Duration(minutes: 2, seconds: 59),
      );

      expect(engine.openedAt, Duration.zero);
    });

    test('keeps a position on a song of unknown length', () async {
      // A plugin that states no duration must not lose the resume point on
      // that account — the end-of-song guard has nothing to compare against,
      // so it declines to refuse rather than refusing by default.
      await player.playAll(
        <Track>[song('a', duration: Duration.zero)],
        startIndex: 0,
        startAt: const Duration(seconds: 40),
      );

      expect(engine.openedAt, const Duration(seconds: 40));
    });
  });
}

/// Just enough of an [AudioPlayer] to record what a queue was opened with.
///
/// `implements` with a `noSuchMethod` fallback rather than a generated mock,
/// matching `player_async_resolve_test.dart` and `seek_position_test.dart`: the
/// members answered here are exactly the ones this path touches, which makes
/// the dependency obvious rather than hidden behind generated code.
class _RecordingPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  /// What the last queue was opened at, and where. The whole point of this
  /// stand-in.
  Duration? openedAt;
  int? openedIndex;

  /// Every seek the controller asked for after the fact, so a test can prove
  /// the position arrived with the sources rather than after them.
  final List<Duration?> seeks = <Duration?>[];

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
    openedAt = initialPosition;
    openedIndex = initialIndex;
    return null;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks.add(position);
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  bool get playing => false;

  @override
  Duration get position => Duration.zero;

  @override
  Duration? get duration => null;

  @override
  Future<void> dispose() async {
    await _position.close();
    await _state.close();
    await _index.close();
    await _errors.close();
    await _duration.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
