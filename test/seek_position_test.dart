import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';

/// The other half of the scrubber flicker, and the larger one.
///
/// `seek` returns as soon as the request is made. The engine takes a while to
/// actually move — a few frames on a local file, considerably longer over the
/// network — and reports the *old* position the whole time. Every scrubber in
/// the product released its drag value immediately, so the bar went back to
/// where the song used to be and sat there until the engine caught up.
///
/// Held in the controller rather than in each scrubber because there are three
/// of them, they cannot be allowed to disagree, and a fourth added later should
/// get this without knowing the problem exists.
void main() {
  late _FakePlayer engine;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;

  setUp(() {
    engine = _FakePlayer();
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    player = PlayerController(library: library, player: engine, database: db);
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  test('the stream reports the destination while the engine lags', () async {
    final seen = <Duration>[];
    final sub = player.positionStream.listen(seen.add);
    addTearDown(sub.cancel);

    engine.emit(const Duration(seconds: 13));
    await pump();

    await player.seek(const Duration(minutes: 3));

    // The engine has not moved. Three ticks still saying thirteen seconds —
    // the exact frames that used to snap the bar backwards.
    engine
      ..emit(const Duration(seconds: 13))
      ..emit(const Duration(milliseconds: 13200))
      ..emit(const Duration(milliseconds: 13400));
    await pump();

    expect(seen.last, const Duration(minutes: 3));
    expect(seen, isNot(contains(const Duration(milliseconds: 13400))));
  });

  test('and follows the engine again once it arrives', () async {
    final seen = <Duration>[];
    final sub = player.positionStream.listen(seen.add);
    addTearDown(sub.cancel);

    await player.seek(const Duration(minutes: 3));
    engine.emit(const Duration(seconds: 13));
    await pump();
    expect(seen.last, const Duration(minutes: 3));

    engine.emit(const Duration(minutes: 3, milliseconds: 200));
    await pump();
    expect(seen.last, const Duration(minutes: 3, milliseconds: 200));

    // And keeps following, rather than snapping back to the target.
    engine.emit(const Duration(minutes: 3, seconds: 1));
    await pump();
    expect(seen.last, const Duration(minutes: 3, seconds: 1));
  });

  test('the request does reach the engine', () async {
    // The hold must not become a way of showing somebody a position the player
    // was never asked to go to.
    await player.seek(const Duration(minutes: 2));
    expect(engine.seekedTo, const Duration(minutes: 2));
  });

  test('stopping abandons a seek that never landed', () async {
    final seen = <Duration>[];
    final sub = player.positionStream.listen(seen.add);
    addTearDown(sub.cancel);

    await player.seek(const Duration(minutes: 3));
    engine.emit(const Duration(seconds: 13));
    await pump();
    expect(seen.last, const Duration(minutes: 3));

    await player.stop();
    engine.emit(Duration.zero);
    await pump();

    expect(
      seen.last,
      Duration.zero,
      reason: 'a target from the last song must not pin the next one',
    );
  });

  test('a fresh controller reports the engine untouched', () async {
    final seen = <Duration>[];
    final sub = player.positionStream.listen(seen.add);
    addTearDown(sub.cancel);

    engine
      ..emit(const Duration(seconds: 1))
      ..emit(const Duration(seconds: 2));
    await pump();

    expect(seen, [const Duration(seconds: 1), const Duration(seconds: 2)]);
  });
}

/// Lets the microtask queue and the stream deliver before asserting.
Future<void> pump() => Future<void>.delayed(Duration.zero);

/// Just enough of an [AudioPlayer] to drive a position stream by hand.
///
/// `implements` with a `noSuchMethod` fallback rather than a generated mock:
/// the controller touches four streams and one method on this path, and a
/// hand-written stand-in that answers exactly those makes it obvious which
/// parts of the engine the behaviour under test actually depends on.
class _FakePlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  /// What the engine was last asked to do.
  Duration? seekedTo;

  void emit(Duration position) => _position.add(position);

  @override
  Stream<Duration> get positionStream => _position.stream;

  /// What the engine says the audio actually runs to. The controller listens so
  /// that a song's tagged length can be corrected to the truth.
  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<PlayerState> get playerStateStream => _state.stream;

  @override
  Stream<int?> get currentIndexStream => _index.stream;

  @override
  Stream<PlayerException> get errorStream => _errors.stream;

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seekedTo = position;
  }

  @override
  Future<void> stop() async {}

  @override
  Duration? get duration => const Duration(minutes: 6);

  @override
  bool get playing => false;

  @override
  Duration get position => seekedTo ?? Duration.zero;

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
