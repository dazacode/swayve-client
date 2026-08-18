import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/play_actions.dart';
import 'package:provider/provider.dart';

/// The first press of play, and what happens when it produces no music.
///
/// This is the single most important path in the product and it had two ways
/// of going quietly wrong. A press that could start nothing returned without a
/// word — the controller wrote a sentence, and the only screen that reads that
/// sentence is the player, which is exactly the screen that does not open in
/// that branch — so a tester with a sleeping computer saw a tap do literally
/// nothing and pressed again. And a press that *could* start something waited
/// for the whole load before raising the player, which is a network round trip
/// and a cold audio session after the mini player is already on screen: one
/// tap, two separate responses to it, half a second apart.
///
/// Both halves are held here, because both are invisible in a screenshot and
/// obvious on a device.
void main() {
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late _SilentPlayer engine;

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
    // The documented test seam: an empty ring, and no console echo, so a test
    // that provokes a failure on purpose does not print one at whoever is
    // reading the runner's output.
    Log.resetForTest();
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    engine = _SilentPlayer();
    player = PlayerController(library: library, player: engine, database: db);
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  /// A page with one button on it, which is the whole of what a play action
  /// needs: a context under the providers, and somewhere for a message to go.
  ///
  /// The [fluent.FluentTheme] inside the app is not decoration. `showAppMessage`
  /// puts a WinUI InfoBar on Windows and a snack bar everywhere else, and these
  /// tests run on whichever machine somebody is sitting at — so the host
  /// provides what both paths need, exactly as `app.dart` does, and the
  /// assertions look for the words rather than for the container.
  Widget host(List<Track> tracks) => MultiProvider(
        providers: [
          Provider<AppRole>.value(value: AppRole.mobile),
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          // WinUI's InfoBar reads its own strings, so the delegate has to be
          // here for the Windows branch of `showAppMessage` to build at all.
          localizationsDelegates: const [fluent.FluentLocalizations.delegate],
          // Above the navigator, exactly where `app.dart` puts it: a WinUI
          // InfoBar is drawn in the overlay, so a FluentTheme below the
          // navigator is a FluentTheme the message cannot see.
          builder: (context, child) => fluent.FluentTheme(
            data: fluent.FluentThemeData(),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => playAndShow(context, tracks),
                child: const Text('Play'),
              ),
            ),
          ),
        ),
      );

  /// Pumps until whichever transient message this platform draws is on screen.
  ///
  /// A snack bar arrives on the next frame; WinUI's InfoBar inserts its overlay
  /// entry immediately and then holds it invisible for one animation duration
  /// before fading in. Pumping past both is what makes the assertions below say
  /// the same thing on either machine.
  Future<void> showMessage(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Lets the message live out its four seconds and take itself down again.
  ///
  /// Both forms hold a timer for as long as they are on screen, and a test that
  /// ends with one still running fails on the pending timer rather than on
  /// anything it was about.
  Future<void> dismissMessage(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  group('a press that starts nothing', () {
    testWidgets('says why when the music is somewhere else', (tester) async {
      // Nothing downloaded and no library answering: the situation a beta
      // tester meets the first time their computer goes to sleep.
      player.playabilityCheck = (_) => false;

      await tester.pumpWidget(host([song('a')]));
      await tester.tap(find.text('Play'));
      await showMessage(tester);

      expect(
        find.textContaining('None of this is on this device'),
        findsOneWidget,
        reason:
            'The controller writes this sentence and the player screen is the '
            'only thing that reads it — and the player screen is precisely '
            'what does not open when nothing started. Silence here is a tap '
            'that appears to do nothing at all.',
      );

      await dismissMessage(tester);
    });

    testWidgets('says something when there was nothing to play',
        (tester) async {
      await tester.pumpWidget(host(const <Track>[]));
      await tester.tap(find.text('Play'));
      await showMessage(tester);

      expect(
        find.textContaining('nothing here to play'),
        findsOneWidget,
        reason:
            'An empty selection is a no-op to the controller — nobody asked '
            'it for anything — so this level is the only one that can tell '
            'the person their press was heard.',
      );

      await dismissMessage(tester);
    });
  });

  group('a press that does start something', () {
    test('has a queue to show before it has audio to play', () async {
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (track) async {
        // A plugin address is a network round trip. Nothing on screen should
        // be waiting on it.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
      };

      final pending = player.playAll(<Track>[song('a'), song('b')]);

      expect(
        player.current?.id,
        'a',
        reason:
            'playAll publishes the queue, chooses the song and notifies before '
            'its first await. That is what lets a tap open the player on the '
            'same frame as the mini player instead of half a second later, '
            'behind a resolution and a cold audio session — and it is what '
            'the check for "did anything start" is reading.',
      );
      expect(player.lastError, isNull);

      await pending;
      expect(player.queue, hasLength(2));
    });

    test('a queue refused is legible the moment it is refused', () async {
      player.playabilityCheck = (_) => false;

      final pending = player.playAll(<Track>[song('a')]);

      expect(
        player.lastError,
        isNotNull,
        reason:
            'The refusal is decided synchronously too, so the press can report '
            'it without waiting on a load that is never going to happen.',
      );
      expect(player.lastFailure, PlaybackFailure.unreachable);

      await pending;
    });
  });

  group('the words the person is shown', () {
    test('never carry the engine\'s own message', () async {
      player.playabilityCheck = (_) => true;
      player.remoteResolver = (track) async =>
          ResolvedSource(uri: Uri.parse('https://x/${track.id}'));
      engine.refuseWith = PlayerException(403, 'Response code: 403', null);

      await player.playAll(<Track>[song('a', held: true)]);

      final message = player.lastError;
      expect(message, isNotNull);
      expect(
        message,
        isNot(contains('403')),
        reason:
            'An HTTP status, an OSStatus and a Dart type error all used to be '
            'printed on the poster verbatim. The person is told what happened '
            'to their music; the exception goes to the log, which is what the '
            'Diagnostics export is for.',
      );
      expect(
        player.lastFailure,
        PlaybackFailure.unreachable,
        reason: 'A 403 on a stream is the address having expired, which is a '
            'reach failure rather than a broken file.',
      );
    });
  });
}

/// Just enough of an [AudioPlayer] to accept a queue and say nothing.
///
/// `implements` with a `noSuchMethod` fallback, matching the stub in
/// `player_async_resolve_test.dart`: the members answered here are exactly the
/// ones this path touches, which keeps the dependency visible.
class _SilentPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  /// Thrown from the next load, standing in for an engine that will not open
  /// what it has been handed.
  Object? refuseWith;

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
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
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
