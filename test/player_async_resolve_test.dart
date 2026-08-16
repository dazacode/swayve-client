import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';

/// Finding out where a song is, before pressing play on it.
///
/// The player used to resolve a streaming address with a synchronous function
/// call, which was fine while the only answer was "look this device up in a
/// table this phone already holds". A plugin's address has to be asked for
/// over the network, can carry headers, and expires — so resolution became a
/// step of its own, taken before the sources are built rather than while they
/// are being built.
///
/// These are about the two things that step must not get wrong: deciding what
/// belongs in a queue without touching the network, and not letting a slow
/// answer publish itself over a newer request.
void main() {
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;

  Track song(String id, {bool held = false}) => Track(
    id: id,
    hash: 'hash-$id',
    title: 'Song $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    format: 'm4a',
    fileSize: 1024,
    localPath: held ? '/audio/$id.m4a' : null,
    syncState: held ? SyncState.downloaded : SyncState.remote,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    // A stand-in engine. Everything these tests are about happens *before*
    // the sources reach the platform, so what the engine does with them is
    // beside the point — but a real `AudioPlayer` needs a platform channel
    // that does not exist here.
    player = PlayerController(
      library: library,
      player: _SilentPlayer(),
      database: db,
    );
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  group('deciding what belongs in a queue', () {
    test('costs no resolution at all', () async {
      var resolutions = 0;
      player.playabilityCheck = (_) => false;
      player.remoteResolver = (_) async {
        resolutions++;
        return null;
      };

      await player.playAll(<Track>[song('a'), song('b'), song('c')]);

      expect(
        resolutions,
        0,
        reason:
            'The check runs over every track handed to playAll — a whole '
            'album, a whole library on shuffle — purely to decide the queue. '
            'A network call per row would put a hundred round trips in front '
            'of the first note.',
      );
    });

    test('an unplayable song is left out and explained', () async {
      player.playabilityCheck = (_) => false;

      await player.playAll(<Track>[song('a')]);

      expect(player.queue, isEmpty);
      expect(player.lastError, isNotNull);
    });

    test('a downloaded song needs neither a check nor a resolution', () async {
      var resolutions = 0;
      player.playabilityCheck = (_) => false;
      player.remoteResolver = (_) async {
        resolutions++;
        return null;
      };

      await player.playAll(<Track>[song('a', held: true)]);

      expect(player.queue, hasLength(1));
      expect(
        resolutions,
        0,
        reason:
            'Local file first, always. That is the promise the product is '
            'built around, and it must not depend on anything answering.',
      );
    });
  });

  group('resolution', () {
    test('happens once per song, before the sources are built', () async {
      final asked = <String>[];
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (Track track) async {
        asked.add(track.id);
        return ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
      };

      await player.playAll(<Track>[song('a'), song('b')]);

      expect(asked, <String>['a', 'b']);
    });

    test('is not repeated when the queue is only rearranged', () async {
      var resolutions = 0;
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (Track track) async {
        resolutions++;
        return ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
      };

      await player.playAll(<Track>[song('a'), song('b'), song('c')]);
      expect(resolutions, 3);

      await player.setShuffle(true);
      await player.setShuffle(false);

      expect(
        resolutions,
        3,
        reason:
            'Shuffling rebuilds the sources and changes nothing about '
            'where the audio lives.',
      );
    });

    test(
      'a song whose address cannot be found does not sink the queue',
      () async {
        player.playabilityCheck = (_) => true;
        player.remoteResolver = (Track track) async => track.id == 'b'
            ? null
            : ResolvedSource(uri: Uri.parse('https://x'));

        await player.playAll(<Track>[song('a'), song('b'), song('c')]);

        expect(
          player.queue.map((Track t) => t.id),
          <String>['a', 'b', 'c'],
          reason:
              'The one song that could not be reached is the one song that '
              'does not play. A queue that refused to start would be a far '
              'worse outcome than a gap in it.',
        );
      },
    );

    test('a resolver that throws does not sink the queue either', () async {
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (Track track) async {
        if (track.id == 'b') throw StateError('boom');
        return ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
      };

      await player.playAll(<Track>[song('a'), song('b')]);

      expect(player.queue, hasLength(2));
    });

    test('a stale address is asked for again', () async {
      var resolutions = 0;
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (Track track) async {
        resolutions++;
        return ResolvedSource(
          uri: Uri.parse('https://x/${track.id}'),
          // Already expired when it is handed over.
          expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
        );
      };

      await player.playAll(<Track>[song('a')]);
      await player.playAll(<Track>[song('a')]);

      expect(
        resolutions,
        2,
        reason:
            'Reusing an address the resolver said was finished is the one '
            'thing guaranteed not to work.',
      );
    });

    test('a fresh address is not asked for twice', () async {
      var resolutions = 0;
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (Track track) async {
        resolutions++;
        return ResolvedSource(
          uri: Uri.parse('https://x/${track.id}'),
          expiresAt: DateTime.now().add(const Duration(hours: 6)),
        );
      };

      await player.playAll(<Track>[song('a')]);
      await player.playAll(<Track>[song('a')]);

      expect(resolutions, 1);
    });
  });

  group('a newer request wins', () {
    test(
      'a slow resolution cannot publish over a queue that replaced it',
      () async {
        player.playabilityCheck = (_) => true;
        player.remoteResolver = (Track track) async {
          if (track.id == 'slow') {
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
          return ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
        };

        final slow = player.playAll(<Track>[song('slow')], queueTitle: 'First');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await player.playAll(<Track>[song('fast')], queueTitle: 'Second');
        await slow;

        expect(
          player.queueTitle,
          'Second',
          reason:
              'Tapping a second song while twenty addresses are being '
              'looked up must not leave the first tap\'s queue on screen when '
              'it finally answers.',
        );
        expect(player.queue.single.id, 'fast');
      },
    );
  });

  test('stopping forgets every address it was holding', () async {
    var resolutions = 0;
    player.playabilityCheck = (_) => true;
    player.remoteResolver = (Track track) async {
      resolutions++;
      return ResolvedSource(
        uri: Uri.parse('https://x/${track.id}'),
        expiresAt: DateTime.now().add(const Duration(hours: 6)),
      );
    };

    await player.playAll(<Track>[song('a')]);
    await player.stop();
    await player.playAll(<Track>[song('a')]);

    expect(
      resolutions,
      2,
      reason:
          'Several of them expire, and a stopped player is exactly the '
          'state that can sit for an hour before anything happens next.',
    );
  });

  group('ResolvedSource', () {
    test('an address with no stated expiry never goes stale', () {
      expect(
        ResolvedSource(uri: Uri.parse('https://x')).isStale,
        isFalse,
        reason:
            'A file on a paired computer is served for as long as that '
            'computer is awake. There is no moment to plan for.',
      );
    });

    test('one past its moment is stale', () {
      expect(
        ResolvedSource(
          uri: Uri.parse('https://x'),
          expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
        ).isStale,
        isTrue,
      );
    });
  });
}

/// Just enough of an [AudioPlayer] to accept a queue and say nothing.
///
/// `implements` with a `noSuchMethod` fallback rather than a generated mock,
/// matching `seek_position_test.dart`: the handful of members answered here
/// are exactly the ones the resolution path touches, which makes the
/// dependency obvious rather than hidden behind generated code.
class _SilentPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  /// Every queue the engine has been handed.
  final List<List<AudioSource>> loaded = <List<AudioSource>>[];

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

  @override
  Duration? get duration => null;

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
