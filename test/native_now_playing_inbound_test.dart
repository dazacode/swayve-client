// What a media key does when it reaches Dart.
//
// `MacNowPlayingBridge` registers `MPRemoteCommandCenter` targets on macOS and
// relays every one of them across this channel, because the alternative — a
// remote command that acts on its own — is a second opinion about what is
// playing. So the whole of the transport's behaviour under a media key, a
// Control Centre button or a scrubber drag is the switch in
// `NativeNowPlayingInbound`, and this is what tests it.
//
// The two cases worth the file are the ones where `play` and `pause` are *not*
// the toggle. iOS only ever sends the toggle, so the temptation is to answer
// all three the same way, and doing that means a Control Centre pause arriving
// while the music is already paused starts it — the button doing precisely the
// opposite of what it says.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/native/native_now_playing_bridge.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';

/// Waits for an effect that lands after the call that caused it returned.
///
/// Bounded rather than open-ended so a genuine failure is a failed expectation
/// a moment later rather than a hung suite, and polled rather than pumped a
/// fixed number of times because what is being waited on includes a
/// platform-channel reply, whose arrival is not a fixed number of microtasks
/// away from anything.
Future<void> settleUntil(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.seanmusic.music_sync/native_player_state');

  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late _TransportPlayer engine;

  Track song(String id) => Track(
    id: id,
    hash: 'hash-$id',
    title: 'Song $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    format: 'm4a',
    fileSize: 1024,
    localPath: '/audio/$id.m4a',
    syncState: SyncState.downloaded,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  setUp(() async {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    engine = _TransportPlayer();
    player = PlayerController(library: library, player: engine, database: db);
    NativeNowPlayingInbound.install(player);
    // Something has to be loaded for any of this to mean anything —
    // `togglePlayPause` returns early with no track, which would make every
    // assertion below pass for the wrong reason.
    await player.playAll(<Track>[song('a'), song('b')], startIndex: 0);
    // `playAll` starts the music, so every counter is already at one by the
    // time a test says anything. Zeroed here rather than allowed for in each
    // assertion, which would put the setup's behaviour into numbers that are
    // supposed to be about the command under test.
    //
    // Waited for rather than drained, and that ordering is the whole of it:
    // the start goes through `_requestPlay`, which is deliberately not
    // awaited — `play()` completes only when the audio ends — so it lands
    // some way *after* `playAll` returns, behind an audio-session
    // reconfigure that is itself a platform-channel round trip. Zeroing
    // before it arrives leaves a phantom `play` in the first assertion of
    // every test, and a fixed number of pumps is a race that only shows up
    // when the suite runs the file alongside every other one.
    await settleUntil(() => engine.playCalls > 0);
    engine.resetCounts();
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  /// Delivers a command the way `MacNowPlayingBridge` does — native calling
  /// into Dart on this channel, so the handler is what is under test.
  Future<void> command(String method, [Object? arguments]) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
    // `togglePlayPause` starts playback through `_requestPlay`, which is
    // deliberately not awaited inside the controller — `AudioPlayer.play()`
    // completes only when the audio ends. So the effect lands a microtask
    // later than the call.
    await pumpEventQueue();
  }

  test('play starts a paused transport', () async {
    engine.playing = false;

    await command('play');
    await settleUntil(() => engine.playCalls > 0);

    expect(engine.playCalls, 1);
    expect(engine.pauseCalls, 0);
  });

  test('play leaves a playing transport alone', () async {
    engine.playing = true;

    await command('play');

    // The case the toggle gets wrong. Control Centre sends `play` for its play
    // button whether or not it has noticed the app is already playing, and a
    // toggle here would stop the music from a button with a ▶ on it.
    expect(engine.pauseCalls, 0);
    expect(engine.playing, isTrue);
  });

  test('pause stops a playing transport', () async {
    engine.playing = true;

    await command('pause');

    expect(engine.pauseCalls, 1);
    expect(engine.playCalls, 0);
  });

  test('pause leaves a paused transport alone', () async {
    engine.playing = false;

    await command('pause');

    // The mirror of the case above, and the more damaging of the two: a pause
    // that started the music would play a song out loud at the moment somebody
    // asked for silence.
    expect(engine.playCalls, 0);
    expect(engine.playing, isFalse);
  });

  test('togglePlayPause still toggles', () async {
    // The one command iOS sends, and the one F8 sends here. Unchanged by the
    // three above existing.
    engine.playing = true;
    await command('togglePlayPause');
    expect(engine.pauseCalls, 1);

    engine.playing = false;
    await command('togglePlayPause');
    await settleUntil(() => engine.playCalls > 0);
    expect(engine.playCalls, 1);
  });

  test('next and previous reach the transport', () async {
    await command('next');
    expect(engine.nextCalls, 1);

    await command('previous');
    // Not `seekToPrevious`, and that is the transport's own rule rather than
    // this handler's: `previous` restarts the current song unless it is within
    // the first three seconds *and* there is something before it. On the first
    // track of a fresh queue there is not, so the correct answer is a seek to
    // zero. What is being asserted is that the command arrived at the
    // transport at all — which of its two branches it then took is
    // `player_controller.dart`'s business and is tested there.
    expect(engine.seeks, contains(Duration.zero));
  });

  test('a scrubber drag arrives as the position it was let go at', () async {
    engine.seeks.clear();

    await command('seek', <String, Object?>{'positionSeconds': 12.5});

    expect(engine.seeks, contains(const Duration(milliseconds: 12500)));
  });

  test('a whole-second position is not read as no position at all', () async {
    // The Control Centre scrubber can land exactly on a second, and Flutter's
    // codec sends that as an integer rather than a double. Read as `double`
    // it is null, and the seek silently does not happen — a scrubber that
    // works everywhere except on the whole numbers.
    engine.seeks.clear();

    await command('seek', <String, Object?>{'positionSeconds': 30});

    expect(engine.seeks, contains(const Duration(seconds: 30)));
  });

  test(
    'a negative or missing position is ignored rather than sought to',
    () async {
      engine.seeks.clear();

      await command('seek', <String, Object?>{'positionSeconds': -1});
      await command('seek', <String, Object?>{});
      await command('seek');

      expect(engine.seeks, isEmpty);
    },
  );

  test('an unknown command is not an error', () async {
    // The switch has no default, which is the point: native and Dart are
    // versioned together here, but a call this build has never heard of must
    // do nothing rather than throw across the channel boundary.
    await command('somethingNobodyHasWrittenYet');
    expect(engine.playCalls, 0);
    expect(engine.pauseCalls, 0);
  });
}

/// Just enough of an [AudioPlayer] to record what the transport was asked to
/// do, with a `playing` a test can set.
///
/// `implements` with a `noSuchMethod` fallback rather than a generated mock,
/// matching `player_resume_position_test.dart`: the members answered here are
/// exactly the ones this path touches, which makes the dependency obvious
/// rather than hidden behind generated code.
class _TransportPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  /// Settable, because "already playing" and "already paused" are the two
  /// states the commands under test have to tell apart.
  @override
  bool playing = false;

  @override
  int? currentIndex = 0;

  int playCalls = 0;
  int pauseCalls = 0;
  int nextCalls = 0;
  int previousCalls = 0;
  final List<Duration?> seeks = <Duration?>[];

  void resetCounts() {
    playCalls = 0;
    pauseCalls = 0;
    nextCalls = 0;
    previousCalls = 0;
    seeks.clear();
  }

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
  }) async => null;

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks.add(position);
  }

  @override
  Future<void> seekToNext() async {
    nextCalls++;
  }

  @override
  Future<void> seekToPrevious() async {
    previousCalls++;
  }

  @override
  Future<void> play() async {
    playCalls++;
    playing = true;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playing = false;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Duration get position => Duration.zero;

  @override
  Duration? get duration => const Duration(minutes: 3);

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
