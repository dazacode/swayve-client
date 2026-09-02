import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/audio/level_envelope.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/services/sound_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/library/track_list_view.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// What a song the phone cannot play looks like, and what it says.
///
/// The rules underneath are tested in `hidden_tracks_test.dart`. These are the
/// things only the interface can get wrong: a row that is unplayable and does
/// not look it, a row that looks unplayable and is not, and a tap that appears
/// to do nothing because the player quietly filtered the song out of its own
/// queue.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late MobileController mobile;
  late SoundController sound;
  late PluginManager plugins;
  late PluginCatalog catalog;
  late AppPaths appPaths;

  Track song(String id, {required String title, String? localPath}) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: 'Kendrick Lamar',
      albumArtist: 'Kendrick Lamar',
      album: 'GNX',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: localPath,
      originDeviceId: 'studio-pc',
      syncState: localPath == null ? SyncState.remote : SyncState.downloaded,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );
  }

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_unavailable_');
    final paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'ph')));
    appPaths = paths;
    db = AppDatabase.open(paths.databaseFile);
    db.upsertTracks([
      song('here', title: 'Held Here', localPath: '/phone/here.flac'),
      song('away', title: 'On The Studio PC'),
    ]);
    // Registered, so the row can name it, and never connected, so its music is
    // out of reach — which is the phone's ordinary state away from home.
    db.upsertDevice(
      PairedDevice(
        id: 'studio-pc',
        name: 'Studio PC',
        token: 'token',
        pairedAt: DateTime(2026),
      ),
    );

    library = LibraryStore(db);
    // Never restored: no plugin is installed in this sandbox, and nothing
    // here is about plugin rows. Now Playing reads the catalogue for a
    // record's artwork and motion backdrop, so it has to be reachable from
    // the tree — an empty one answers every question with nothing, which is
    // the correct answer for a library of local files.
    plugins = PluginManager(database: db, paths: appPaths);
    catalog = PluginCatalog(
      plugins: plugins,
      database: db,
      library: library,
      paths: appPaths,
    );
    player = PlayerController(library: library, database: db);
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    library.reload();
    // The registry, without the network half of [MobileController.init] — which
    // would go hunting for a computer that does not exist and take the whole
    // subnet sweep to find that out.
    await mobile.loadDevices();
    sound = SoundController(database: db);
  });

  tearDown(() {
    catalog.dispose();
    plugins.dispose();
    player.dispose();
    sound.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Widget host(Widget child) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.mobile),
        Provider<AppDatabase>.value(value: db),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<MobileController>.value(value: mobile),
        ChangeNotifierProvider<SoundController>.value(value: sound),
        ChangeNotifierProvider<PluginManager>.value(value: plugins),
        ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
        ChangeNotifierProvider<LevelEnvelope>(
          create: (_) => LevelEnvelope(sound: sound),
        ),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(420, 800)),
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: child),
        ),
      ),
    );
  }

  /// The colour a row's title is actually painted.
  Color titleColour(WidgetTester tester, String title) =>
      tester.widget<Text>(find.text(title)).style!.color!;

  group('a song whose device is out of reach', () {
    testWidgets('is kept out of the library until it is asked for', (
      tester,
    ) async {
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      expect(find.text('Held Here'), findsOneWidget);
      expect(find.text('On The Studio PC'), findsNothing);

      mobile.setShowHiddenTracks(true);
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      expect(find.text('On The Studio PC'), findsOneWidget);
    });

    testWidgets('is drawn a step quieter than the songs that play', (
      tester,
    ) async {
      mobile.setShowHiddenTracks(true);
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      // Not merely a different colour — a *quieter* one. The test is written
      // against the two rows rather than against a named token so that it keeps
      // meaning the same thing if the palette moves underneath it.
      expect(
        titleColour(tester, 'On The Studio PC'),
        isNot(titleColour(tester, 'Held Here')),
      );
      expect(
        titleColour(tester, 'On The Studio PC').computeLuminance(),
        lessThan(titleColour(tester, 'Held Here').computeLuminance()),
      );
    });

    testWidgets('says which device it is on, where a reader can hear it', (
      tester,
    ) async {
      mobile.setShowHiddenTracks(true);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      // The greying is a colour, and a colour is never allowed to be the only
      // carrier of a state (§50). The word travels on the row, and the
      // instruction — reconnect, and to what — on the mark beside it.
      //
      // The wording moved with the reframing of a paired computer into a
      // library: a song out of reach is "offline" rather than "not available",
      // because availability is an ordinary property of music kept on another
      // machine and not a fault the app is reporting.
      expect(
        find.bySemanticsLabel(RegExp('On The Studio PC.*offline')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('Reconnect to Studio PC')),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('answers a tap by explaining itself instead of doing nothing', (
      tester,
    ) async {
      mobile.setShowHiddenTracks(true);
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      await tester.tap(find.text('On The Studio PC'));
      await tester.pumpAndSettle();

      // The failure this replaces: the player filters unplayable songs out of
      // the queue, so the tap started nothing and the app looked broken.
      expect(player.current, isNull);
      expect(find.textContaining('Studio PC'), findsWidgets);
      expect(find.textContaining('Reconnect'), findsWidgets);
    });

    testWidgets('a song that is here still plays on a tap', (tester) async {
      await tester.pumpWidget(host(TrackListView(tracks: library.tracks)));

      expect(
        titleColour(tester, 'Held Here'),
        isNot(equals(AppTheme.dark().extension<MusicTheme>()!.textDisabled)),
      );
      // No sheet: the row is a song, not an explanation.
      await tester.tap(find.text('Held Here'));
      await tester.pump();
      expect(find.textContaining('Reconnect'), findsNothing);
    });
  });
}
