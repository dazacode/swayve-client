import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/audio/level_envelope.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/services/sound_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/now_playing_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'dart:io';

/// Pushing the queue along with a thumb.
///
/// The gesture that used to be here was a fling measured at the moment it
/// ended: nothing moved under the finger, so there was no way to tell whether
/// the app had noticed until it was over and no way to change your mind
/// halfway. A cover follows the thumb now and letting go decides.
///
/// Two things about that can only go wrong at runtime, which is what these are
/// for. Two covers sharing one hero tag throws; and the pages and the queue
/// can drive each other in a loop, because moving a page moves the player and
/// the player moving is what moves the page.
///
/// The two claims below used to be asserted against [VinylDisc], which is no
/// longer what this carousel builds — the player draws a clean square cover on
/// one plane, and the disc lives on Home. Rewritten rather than deleted,
/// because neither claim was about a disc: one is about hero tags and one is
/// about how many pages may draw themselves as the song that is playing, and
/// both are exactly as true of a square. The second is worth watching in
/// particular — left pointed at a widget the screen no longer builds it went
/// on passing while testing nothing at all, which is the failure mode of every
/// assertion written against a type rather than against a claim.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late MobileController mobile;
  late SoundController sound;
  late PluginManager plugins;
  late PluginCatalog catalog;

  Track song(String id, {required String title}) => Track(
    id: id,
    hash: 'hash-$id',
    title: title,
    artist: 'Aster Vale',
    albumArtist: 'Aster Vale',
    album: 'Long Way Home',
    duration: const Duration(minutes: 3),
    format: 'm4a',
    fileSize: 1024,
    localPath: '/audio/$id.m4a',
    syncState: SyncState.downloaded,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  final tracks = <Track>[
    song('a', title: 'Nightdrive'),
    song('b', title: 'Harbour Lights'),
    song('c', title: 'Long Way Home'),
  ];

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_carousel_');
    final paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    db = AppDatabase.open(paths.databaseFile);
    db.upsertTracks(tracks);
    library = LibraryStore(db)..reload();
    player = PlayerController(
      library: library,
      player: _SilentPlayer(),
      database: db,
    );
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    await mobile.loadDevices();
    // Not `init()`-ed: nothing here touches a platform channel, so this
    // stays at `SoundEngineInfo.none` — the same honest "no engine on this
    // platform" state a build with no native port lands on for real.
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

  testWidgets('only the song playing claims the hero', (tester) async {
    await player.playAll(tracks);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    final covers = tester
        .widgetList<MusicArtwork>(find.byType(MusicArtwork))
        .where((MusicArtwork a) => a.shape == ArtworkShape.album);
    expect(
      covers.where((MusicArtwork a) => a.heroTag != null),
      hasLength(1),
      reason:
          'A page view builds the covers either side of the one on '
          'screen. Two widgets sharing one hero tag is an error the framework '
          'throws on, and it would throw on the flight into this screen — '
          'which is the one moment the tag exists for.',
    );
  });

  testWidgets('only the cover of the song playing is at rest size', (
    tester,
  ) async {
    await player.playAll(tracks);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    // Only the scales wrapping a cover: the press feedback on every glyph on
    // the page is an `AnimatedScale` too, and it sits at 1.0 whenever a finger
    // is not on it.
    final covers = tester.widgetList<AnimatedScale>(
      find.ancestor(
        of: find.byType(MusicArtwork),
        matching: find.byType(AnimatedScale),
      ),
    );

    // Nothing is playing — the harness's silent engine never reports that it
    // is — so every page should be drawn settled and none may claim otherwise.
    // The complementary claim, that exactly one is at rest size once something
    // *is* playing, is in `now_playing_composition_test.dart`, which drives a
    // fake that can say so.
    expect(
      covers.where((AnimatedScale s) => s.scale == 1.0),
      isEmpty,
      reason:
          'The covers either side are built by the page view before they '
          'are reached, and they are stand-ins for songs that are not '
          'playing. Drawing one of them at the size the playing cover takes '
          'would say it was the one making sound.',
    );
  });

  testWidgets('dragging the cover to the left moves the queue on', (
    tester,
  ) async {
    await player.playAll(tracks);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(player.current!.id, 'a');

    // Held, moved, and let go — the whole gesture rather than a fling, because
    // the point of it is that the decision is made on release.
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();

    expect(
      player.current!.id,
      'b',
      reason:
          'You get the cover you dragged towards, which is what makes the '
          'direction something you can see rather than something you have to '
          'be told.',
    );
  });

  testWidgets('a small pull settles back rather than skipping', (tester) async {
    await player.playAll(tracks);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    await tester.drag(find.byType(PageView), const Offset(-24, 0));
    await tester.pumpAndSettle();

    expect(
      player.current!.id,
      'a',
      reason:
          'Changing your mind halfway has to be possible, which is the '
          'whole difference between this and the fling it replaced.',
    );
  });

  testWidgets('the queue moving on its own slides the cover', (tester) async {
    await player.playAll(tracks);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    // What the end of a song does. Two pumps: the first lets the controller
    // hear the engine's new index and rebuild, the second runs the post-frame
    // callback that starts the movement.
    await player.next();
    await tester.pump();
    await tester.pump();

    final pages = tester.widget<PageView>(find.byType(PageView));
    expect(
      pages.controller!.page!,
      lessThan(1.0),
      reason:
          'Still on its way rather than already arrived. Asserting the '
          'half-way point of an animation by frame is flaky; asserting that it '
          'has not finished on the frame it began is not, and it is the same '
          'claim — a cut would be there instantly.',
    );

    await tester.pumpAndSettle();
    expect(pages.controller!.page, 1.0);
    expect(player.current!.id, 'b');
  });
}

/// Just enough of an [AudioPlayer] to hold a queue and stay quiet.
class _SilentPlayer implements AudioPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _state = StreamController<PlayerState>.broadcast();
  final _index = StreamController<int?>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();

  int _current = 0;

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
  bool get playing => false;

  @override
  ProcessingState get processingState => ProcessingState.ready;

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
