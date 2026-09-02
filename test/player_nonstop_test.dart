import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';

/// Whether the player keeps itself going once a queue plays all the way out.
///
/// [PlayerController]'s state stream reports [ProcessingState.completed]
/// exactly once — when the engine has genuinely nowhere left to go, the same
/// moment the queue-end dig card watches for. These tests are about what
/// nonstop does at that one moment: reach into what the library can actually
/// play right now for more, on by default, and stand down wherever a repeat
/// mode, the setting itself, or an empty library says to.
Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late _SilentPlayer engine;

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
    player = PlayerController(library: library, player: engine, database: db);
    player.playabilityCheck = (_) => true;
    player.remoteResolver = (Track track) async => ResolvedSource(
      uri: Uri.parse('https://x/${track.id}'),
      duration: const Duration(seconds: 30),
    );
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  test('is on out of the box', () {
    expect(player.nonstopEnabled, isTrue);
  });

  test('refills the queue once it genuinely runs out', () async {
    db.upsertTracks([song('a'), song('b'), song('c'), song('d'), song('e')]);
    library.reload();

    await player.playAll([song('a'), song('b')]);
    engine.reportIndex(1);
    await settle();

    engine.reportState(PlayerState(false, ProcessingState.completed));
    await settle();
    await settle();

    expect(
      player.queue.length,
      greaterThan(2),
      reason:
          'more music should have been pulled in rather than the queue '
          'just sitting finished',
    );
    expect(
      player.queue.skip(2).every((t) => t.id != 'a' && t.id != 'b'),
      isTrue,
      reason:
          'the songs just heard should not be handed straight back while '
          'anything unheard is still available',
    );
  });

  test(
    'starts the library over once everything has already had a turn',
    () async {
      db.upsertTracks([song('a'), song('b')]);
      library.reload();

      await player.playAll([song('a'), song('b')]);
      engine.reportIndex(1);
      await settle();

      engine.reportState(PlayerState(false, ProcessingState.completed));
      await settle();
      await settle();

      expect(
        player.queue.length,
        greaterThan(2),
        reason:
            'with nothing unheard left, nonstop should loop the library '
            'rather than give up',
      );
    },
  );

  test('does nothing while the setting is off', () async {
    await player.setNonstopEnabled(false);
    db.upsertTracks([song('a'), song('b'), song('c')]);
    library.reload();

    await player.playAll([song('a'), song('b')]);
    engine.reportIndex(1);
    await settle();

    engine.reportState(PlayerState(false, ProcessingState.completed));
    await settle();

    expect(player.queue.length, 2);
  });

  test('does nothing under repeat-all', () async {
    await player.setRepeat(PlayerRepeat.all);
    db.upsertTracks([song('a'), song('b'), song('c')]);
    library.reload();

    await player.playAll([song('a'), song('b')]);
    engine.reportIndex(1);
    await settle();

    engine.reportState(PlayerState(false, ProcessingState.completed));
    await settle();

    expect(
      player.queue.length,
      2,
      reason:
          'a repeating queue loops the engine itself and never really '
          'reports completed; this only proves nonstop would stand down if '
          'it somehow did',
    );
  });

  test('does nothing when nothing at all is playable any more', () async {
    db.upsertTracks([song('a'), song('b'), song('c')]);
    library.reload();

    await player.playAll([song('a'), song('b')]);
    // Simulates the library going unreachable between the queue starting and
    // it running out — nothing left for a refill to even fall back to.
    player.playabilityCheck = (_) => false;
    engine.reportIndex(1);
    await settle();

    engine.reportState(PlayerState(false, ProcessingState.completed));
    await settle();

    expect(player.queue.length, 2);
  });
}

/// Just enough of an [AudioPlayer] to open a queue and report index and
/// state on command — the two signals nonstop actually watches.
///
/// [_currentIndex] tracks what a real engine would report rather than a
/// fixed stand-in, because [PlayerController] reads it back once a refill's
/// own `setAudioSources` settles.
class _SilentPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  int? _currentIndex = 0;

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
    _currentIndex = initialIndex ?? 0;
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

  @override
  Duration? get duration => null;

  void reportIndex(int value) {
    _currentIndex = value;
    _index.add(value);
  }

  void reportState(PlayerState state) => _state.add(state);

  @override
  int? get currentIndex => _currentIndex;

  @override
  Future<void> dispose() async {
    await _position.close();
    await _state.close();
    await _index.close();
    await _errors.close();
    await _duration.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
