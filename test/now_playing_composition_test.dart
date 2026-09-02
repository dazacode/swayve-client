import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/audio/level_envelope.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/services/sound_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/now_playing_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// The shape of the player, as opposed to the behaviour of any one control.
///
/// ## Why a composition needs its own tests
///
/// This screen was a component gallery and is now one composition, and almost
/// everything that made it one composition is a claim no unit test would ever
/// notice breaking. "The transport has three controls" is not a function
/// anybody calls; it is a `Row` somebody could add a fourth child to in a
/// minute, and nothing would fail. Neither would re-adding the toolbar, or
/// letting the buffering ring push the transport down a line, or dropping the
/// sleep timer on the floor while moving it out of the footer.
///
/// So these assert the three kinds of claim that regress silently:
///
/// 1. **What is on the page** — three transport controls, three secondary
///    actions, no shuffle or repeat, no running head.
/// 2. **What is still reachable** — every action that used to have a button of
///    its own, found by the label a screen reader would read out. This is the
///    guard on the whole re-housing: subtracting a button is only allowed if
///    the thing it did is still one tap away.
/// 3. **That the geometry does not move** — the same composition, to the pixel,
///    playing and paused and buffering and offline. A player that reflows when
///    the network hiccups is the single most obvious way for a calm layout to
///    stop being one.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late _FakePlayer engine;
  late PlayerController player;
  late MobileController mobile;
  late SoundController sound;
  late PluginManager plugins;
  late PluginCatalog catalog;

  Track song(String id, {required String title, bool offline = true}) => Track(
    id: id,
    hash: 'hash-$id',
    title: title,
    artist: 'Aster Vale',
    albumArtist: 'Aster Vale',
    album: 'Long Way Home',
    duration: const Duration(minutes: 3),
    format: 'm4a',
    fileSize: 1024,
    localPath: offline ? '/audio/$id.m4a' : null,
    syncState: offline ? SyncState.downloaded : SyncState.remote,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  final onDevice = song('a', title: 'Nightdrive');

  /// A song this phone holds no copy of, which is what puts a source line in
  /// the slot between the two figures.
  final streamed = song('b', title: 'Harbour Lights', offline: false);

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_composition_');
    final paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    db = AppDatabase.open(paths.databaseFile);
    db.upsertTracks([onDevice, streamed]);
    library = LibraryStore(db)..reload();
    engine = _FakePlayer();
    player = PlayerController(library: library, player: engine, database: db)
      // Otherwise a song with no copy on this device is filtered out of the
      // queue before it reaches the screen, and the offline state below would
      // have nothing to assert against.
      ..playabilityCheck = (_) => true;
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    await mobile.loadDevices();
    // Not `init()`-ed: nothing here touches a platform channel, so this stays
    // at `SoundEngineInfo.none`.
    sound = SoundController(database: db);
    // Nothing here installs a plugin, so this catalogue answers "no visuals
    // source" to everything. It is provided all the same because the screen
    // asks it whether a moving cover is worth fetching — see
    // `wantsMotionVisuals` — on every platform that has a player for one,
    // which now includes the Windows these tests run on.
    plugins = PluginManager(database: db, paths: paths);
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: paths,
    );
  });

  tearDown(() {
    catalog.dispose();
    player.dispose();
    sound.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Widget host() => MultiProvider(
    providers: [
      Provider<AppRole>.value(value: AppRole.mobile),
      Provider<AppDatabase>.value(value: db),
      ChangeNotifierProvider<LibraryStore>.value(value: library),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<MobileController>.value(value: mobile),
      ChangeNotifierProvider<SoundController>.value(value: sound),
      ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
      ChangeNotifierProvider<LevelEnvelope>(
        create: (_) => LevelEnvelope(sound: sound),
      ),
    ],
    child: MediaQuery(
      data: const MediaQueryData(size: Size(420, 900)),
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const NowPlayingScreen(),
      ),
    ),
  );

  /// Finds a control by the sentence a screen reader would read out, which is
  /// the one description of a glyph that survives it being redrawn.
  Finder control(String label) => find.bySemanticsLabel(label);

  Future<void> open(WidgetTester tester, List<Track> queue) async {
    await player.playAll(queue);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
  }

  group('what is on the page', () {
    testWidgets('the transport is three controls', (tester) async {
      await open(tester, [onDevice, streamed]);

      expect(control('Previous'), findsOneWidget);
      expect(control('Play'), findsOneWidget);
      expect(control('Next'), findsOneWidget);

      expect(
        control('Shuffle off'),
        findsNothing,
        reason:
            'Shuffle is a statement about the queue, not about this song. '
            'It lives in the queue sheet, which is the list it reorders.',
      );
      expect(control('Repeat off'), findsNothing);
    });

    testWidgets('the play button is the dominant one', (tester) async {
      await open(tester, [onDevice]);

      double glyph(String label) => tester
          .widget<Icon>(
            find.descendant(of: control(label), matching: find.byType(Icon)),
          )
          .size!;

      expect(
        glyph('Play'),
        greaterThan(glyph('Previous')),
        reason:
            'There is no filled circle on a poster — an accent on a '
            'saturated field is either invisible or a second competing hue — '
            'so scale is the only thing carrying which of the three is the '
            'one you reach for.',
      );
      expect(glyph('Previous'), glyph('Next'));
    });

    testWidgets('there is no running head, only a grabber', (tester) async {
      await open(tester, [onDevice]);

      expect(
        control('Close'),
        findsOneWidget,
        reason:
            'The grabber closes on a tap. The route is only a real sheet '
            'on Apple platforms, and a drag is not a gesture a screen reader '
            'can perform on somebody\'s behalf — so without this there is no '
            'way out of the player at all on Android and the desktops.',
      );
      expect(
        find.textContaining('PLAYING FROM'),
        findsNothing,
        reason:
            'The running head is gone. Its five controls are all still '
            'reachable; the band they sat in is not.',
      );
    });

    testWidgets('the foot of the page is the three other places to go', (
      tester,
    ) async {
      await open(tester, [onDevice]);

      expect(control('Show lyrics'), findsOneWidget);
      expect(control('Up next'), findsOneWidget);
      // The output route is a native `AVRoutePickerView` and renders nothing
      // off iOS, so under test there are two glyphs in this row rather than
      // three. Asserting the two that exist everywhere is the honest claim.
      expect(
        control('Sleep timer'),
        findsNothing,
        reason:
            'The sleep timer moved into the overflow, where the row states '
            'how long is left on it.',
      );
    });
  });

  group('the spread is the same composition', () {
    testWidgets('a phone turned sideways still carries every band', (
      tester,
    ) async {
      await player.playAll([onDevice, streamed]);
      // A large phone in landscape, which is the tightest window the wide
      // composition is ever asked to fit — and the one it compresses its whole
      // ramp for rather than dropping anything out of.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(900, 420)),
          child: host(),
        ),
      );
      await tester.pumpAndSettle();

      expect(control('Close'), findsOneWidget);
      expect(control('Previous'), findsOneWidget);
      expect(control('Play'), findsOneWidget);
      expect(control('Next'), findsOneWidget);
      expect(control('Like'), findsOneWidget);
      expect(control('More actions'), findsOneWidget);
      expect(control('Show lyrics'), findsOneWidget);
      expect(control('Up next'), findsOneWidget);
      expect(
        find.text('Nightdrive'),
        findsOneWidget,
        reason:
            'Two compositions, one cast. The spread rearranges the bands; '
            'it does not choose a smaller set of them.',
      );

      expect(
        tester.takeException(),
        isNull,
        reason:
            'A phone in landscape is the shortest window this ever gets, '
            'and an overflow here is the failure the compact squeeze exists '
            'to prevent.',
      );
    });
  });

  group('everything re-housed is still reachable', () {
    testWidgets('the like sits with the identity', (tester) async {
      await open(tester, [onDevice]);

      expect(control('Like'), findsOneWidget);
      await tester.tap(control('Like'));
      await tester.pumpAndSettle();

      expect(
        library.isLikedHash(onDevice.hash),
        isTrue,
        reason:
            'A like belongs to the recording. Moving the heart out of the '
            'footer changed where it is drawn and nothing about what it does.',
      );
    });

    testWidgets('the overflow carries the visualiser and the sleep timer', (
      tester,
    ) async {
      await open(tester, [onDevice]);

      await tester.tap(control('More actions'));
      await tester.pumpAndSettle();

      expect(
        find.text('Sleep timer'),
        findsOneWidget,
        reason:
            'It had a permanent glyph in the footer. Subtracting the glyph '
            'is only allowed because this row exists.',
      );
      expect(
        find.text('Go to album'),
        findsOneWidget,
        reason: 'What the overflow already carried, still carried.',
      );
      // "Show visualiser" and "Watch the music video" are both absent here and
      // both correctly so: this build has no native level tap
      // (`SoundEngineInfo.none`) and this song came off a disk rather than a
      // plugin, so each would be a row that could only ever answer "no".
      expect(find.text('Show visualiser'), findsNothing);
      expect(find.text('Watch the music video'), findsNothing);
    });

    testWidgets('the queue sheet is where shuffle and repeat went', (
      tester,
    ) async {
      await open(tester, [onDevice, streamed]);

      await tester.tap(control('Up next'));
      await tester.pumpAndSettle();

      expect(control('Shuffle off'), findsOneWidget);
      expect(control('Repeat off'), findsOneWidget);

      await tester.tap(control('Shuffle off'));
      await tester.pumpAndSettle();
      expect(
        player.shuffle,
        isTrue,
        reason:
            'Two glyphs stopped being drawn twice. Neither stopped '
            'working.',
      );
    });
  });

  group('the geometry holds', () {
    /// Where the transport sits, which is the number every other state on this
    /// screen has to leave alone. Measured off Previous rather than off the
    /// play button, because the play button is the one control here whose
    /// label changes with the state being tested.
    Rect transportRect(WidgetTester tester) =>
        tester.getRect(control('Previous').first);

    testWidgets('buffering does not move the transport', (tester) async {
      await open(tester, [onDevice]);
      final resting = transportRect(tester);

      engine.setProcessingState(ProcessingState.buffering);
      // Twice: the first lets the engine's broadcast reach the controller and
      // mark the tree dirty, the second draws what it marked. Not
      // `pumpAndSettle`, which never returns while a progress ring is turning.
      await tester.pump();
      await tester.pump();

      expect(
        find.byType(CircularProgressIndicator),
        findsOneWidget,
        reason:
            'Otherwise this test passes by never having drawn the thing '
            'it is about.',
      );
      expect(
        transportRect(tester),
        resting,
        reason:
            'The ring is drawn inside the box the glyph occupies rather '
            'than beside it. A player that shifts a line down while the '
            'network catches up is the fastest way for a calm page to stop '
            'reading as one.',
      );
    });

    testWidgets('playing and paused are the same composition', (tester) async {
      await open(tester, [onDevice]);
      final paused = transportRect(tester);

      engine.setPlaying(true);
      await tester.pumpAndSettle();

      expect(
        control('Pause'),
        findsOneWidget,
        reason: 'Otherwise this compares a state to itself.',
      );
      expect(
        transportRect(tester),
        paused,
        reason:
            'The cover settles inward while nothing is playing, and it '
            'does it with a transform rather than a smaller box — so the '
            'layout is identical and only the paint moves. It also means '
            'MusicArtwork is not asked to decode at a new size on every tap '
            'of the play button.',
      );
    });

    testWidgets('exactly one cover is at rest size while something plays', (
      tester,
    ) async {
      engine.setPlaying(true);
      await open(tester, [onDevice, streamed]);

      final covers = tester.widgetList<AnimatedScale>(
        find.ancestor(
          of: find.byType(MusicArtwork),
          matching: find.byType(AnimatedScale),
        ),
      );

      expect(
        covers.where((AnimatedScale s) => s.scale == 1.0),
        hasLength(1),
        reason:
            'The page view builds the covers either side of the one on '
            'screen, and they are stand-ins for songs that are not playing.',
      );
    });

    testWidgets('a short phone and a large text scale still fit', (
      tester,
    ) async {
      await player.playAll([onDevice, streamed]);
      // An iPhone SE with the accessibility text scale the design system's own
      // shelf tests use. The composition does not shrink to meet this — the
      // bands are fixed and the cover clamps at its floor — so what has to
      // hold is that the surplus goes into the scroll view rather than into an
      // overflow.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(375, 667),
            textScaler: TextScaler.linear(1.3),
          ),
          child: host(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byType(SingleChildScrollView),
        findsOneWidget,
        reason:
            'The page is a scroll view precisely so that the two things '
            'which can grow — type at a large scale, the failure line — grow '
            'downward instead of squeezing a band.',
      );
    });

    testWidgets('an absent source line does not collapse the figures', (
      tester,
    ) async {
      await open(tester, [onDevice, streamed]);
      final withoutLabel = tester.getRect(find.text('0:00'));

      // A song that is not on this device says where it is coming from, in the
      // slot between the two figures.
      await player.jumpTo(1);
      await tester.pumpAndSettle();

      expect(
        find.text('STREAMING'),
        findsOneWidget,
        reason:
            'The one thing a streaming app never has to say. It used to be '
            'a third line under the title; it is a fact about the audio, so it '
            'sits with the figures that describe the audio.',
      );
      expect(
        tester.getRect(find.text('0:00')),
        withoutLabel,
        reason:
            'The two figures set the height of the row and the slot '
            'between them takes what is left. A downloaded song says nothing '
            'there, and saying nothing has to cost nothing — otherwise every '
            'song in the library is a different page.',
      );
    });
  });
}

/// Just enough of an [AudioPlayer] to hold a queue, stay quiet, and be told
/// what to claim about itself.
///
/// [PlayerController.isPlaying] and `isBuffering` both read straight off the
/// engine, so making these two settable is the whole of what the state tests
/// above need — no timing, no streams to pump.
class _FakePlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  int _current = 0;
  bool _playing = false;
  ProcessingState _processing = ProcessingState.ready;

  /// Both of these publish as well as record. [PlayerController] holds no copy
  /// of either fact — it forwards straight to the engine — but it only tells
  /// the tree to redraw when the engine says something, so a setter that only
  /// mutated would change what the screen would draw without ever getting it
  /// drawn.
  void setPlaying(bool value) {
    _playing = value;
    _publish();
  }

  void setProcessingState(ProcessingState value) {
    _processing = value;
    _publish();
  }

  void _publish() => _state.add(PlayerState(_playing, _processing));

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
    _current = initialIndex ?? 0;
    return null;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) {
      _current = index;
      _index.add(index);
    }
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seekToNext() async {
    _current++;
    _index.add(_current);
  }

  @override
  Future<void> seekToPrevious() async {
    _current--;
    _index.add(_current);
  }

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => _processing;

  @override
  Duration get position => Duration.zero;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  Stream<Duration> get bufferedPositionStream => const Stream<Duration>.empty();

  @override
  Duration? get duration => null;

  @override
  int? get currentIndex => _current;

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
