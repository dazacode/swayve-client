import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_availability.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// A plugin, asked the four questions every screen already asks.
///
/// `MobileController.standingFor`, `canDownload`, `libraries` and
/// `downloadTracks` are the seams the whole interface goes through — every
/// row's download mark, every greyed-out song, every "reconnect to…" sentence,
/// every source heading in Explore. Teaching those four about plugins is what
/// makes a plugin's music behave like a library you are connected to, and
/// these are the tests that hold them to it.
void main() {
  const alpha = 'app.example.plugins.alpha';

  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late LibraryStore library;
  late PluginManager manager;
  late PluginCatalog catalog;
  late MobileController mobile;

  Future<Track> startWithOneSong({bool downloadable = false}) async {
    installFakePlugin(
      db,
      id: alpha,
      name: 'Alpha',
      downloadable: downloadable,
    );
    manager = PluginManager(
      database: db,
      paths: paths,
      factories: FakePlugin.factories(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(pluginId: alpha, value: 'a', title: 'A Song'),
            ],
          ),
          stream: FakeStreamProvider(),
        ),
      }),
    );
    catalog = PluginCatalog(
      plugins: manager,
      database: db,
      library: library,
      paths: paths,
      // Never the real one. These are about what a plugin publishes, and a
      // suite that sent a request per release to a donated public service
      // every time it ran would be slow, rude, and green or red depending on
      // the network.
      coverArt: PluginCoverArt.disabled(),
    );
    await manager.restore();
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
      plugins: catalog,
    );
    await mobile.loadDevices();
    await catalog.search('song');
    return library.allTracks.firstWhere((Track t) => t.isPluginTrack);
  }

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_plugin_library_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    library = LibraryStore(db)..reload();
    FakePlugin.built.clear();
  });

  tearDown(() {
    mobile.dispose();
    catalog.dispose();
    manager.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('a plugin sits in the list of libraries', () {
    test('after this phone and after the computers', () async {
      db.upsertDevice(
        PairedDevice(
          id: 'studio',
          name: 'Studio PC',
          token: 't',
          pairedAt: DateTime(2026),
        ),
      );
      await startWithOneSong();
      await mobile.loadDevices();

      final kinds = mobile.libraries.map((MusicLibrary l) => l.kind).toList();

      expect(kinds, <LibraryKind>[
        LibraryKind.thisDevice,
        LibraryKind.myComputer,
        LibraryKind.pluginSource,
      ]);
    });

    test('and is the library its songs belong to', () async {
      final track = await startWithOneSong();

      expect(mobile.libraryFor(track)!.name, 'Alpha');
      expect(mobile.libraryFor(track)!.id, 'plugin:$alpha');
    });

    test('a song whose plugin was switched off has no library left', () async {
      final track = await startWithOneSong();
      await manager.setEnabled(alpha, false);

      expect(
        mobile.libraryFor(track),
        isNull,
        reason: 'The same answer a song from a forgotten computer gets. The '
            'interface already has a word for it.',
      );
    });
  });

  group('where a plugin song stands', () {
    test('a running plugin means it streams', () async {
      final track = await startWithOneSong();

      final standing = mobile.standingFor(track);

      expect(standing.availability, TrackAvailability.streamable);
      expect(standing.deviceName, 'Alpha');
      expect(standing.isPlayable, isTrue);
      expect(standing.isHidden, isFalse);
    });

    test('a switched-off plugin means it cannot be played', () async {
      final track = await startWithOneSong();
      await manager.setEnabled(alpha, false);

      final standing = mobile.standingFor(track);

      expect(standing.availability, TrackAvailability.unavailable);
      expect(
        standing.deviceName,
        isNull,
        reason: 'There is no name left to offer, which is exactly the state a '
            'song from a disconnected computer is in.',
      );
    });

    test('a downloaded one plays with everything switched off', () async {
      final track = await startWithOneSong();
      db.recordDownload(
        track.id,
        localPath: '${tempRoot.path}/a.m4a',
        spec: track.spec,
        profileId: 'plugin',
        size: 1234,
      );
      library.reload();
      await manager.setEnabled(alpha, false);

      final held = library.allTracks.firstWhere((Track t) => t.isPluginTrack);

      expect(
        mobile.standingFor(held).availability,
        TrackAvailability.onDevice,
        reason: 'A downloaded copy outranks everything. That is the promise '
            'the whole product is built around, and a plugin download is a '
            'file on this phone like any other.',
      );
    });

    test('switching a plugin off keeps what was downloaded from it', () async {
      final track = await startWithOneSong();
      db.recordDownload(
        track.id,
        localPath: '${tempRoot.path}/a.m4a',
        spec: track.spec,
        profileId: 'plugin',
        size: 1234,
      );
      library.reload();

      await manager.setEnabled(alpha, false);

      expect(
        library.allTracks.where((Track t) => t.isPluginTrack),
        hasLength(1),
        reason: 'Deleting somebody\'s music because they turned a setting off '
            'is the one thing this app goes out of its way never to do. '
            'Freeing the space is offered where every other download is.',
      );
    });

    test('deleting the plugin keeps them too', () async {
      final track = await startWithOneSong();
      db.recordDownload(
        track.id,
        localPath: '${tempRoot.path}/a.m4a',
        spec: track.spec,
        profileId: 'plugin',
        size: 1234,
      );
      library.reload();

      await manager.delete(alpha);

      expect(library.allTracks.where((Track t) => t.isPluginTrack), hasLength(1));
    });
  });

  group('whether a plugin song may be kept', () {
    test('a stream-only plugin refuses, as a shared library does', () async {
      final track = await startWithOneSong();

      expect(
        mobile.canDownload(track),
        isFalse,
        reason: 'Every download affordance in the app reads this one answer, '
            'so the row draws itself as streaming rather than offering a '
            'button whose only possible outcome is a failure.',
      );
    });

    test('a plugin that permits copies allows it', () async {
      final track = await startWithOneSong(downloadable: true);

      expect(mobile.canDownload(track), isTrue);
    });

    test('a song already here is not offered again', () async {
      final track = await startWithOneSong(downloadable: true);
      db.recordDownload(
        track.id,
        localPath: '${tempRoot.path}/a.m4a',
        spec: track.spec,
        profileId: 'plugin',
        size: 1234,
      );
      library.reload();

      final held = library.allTracks.firstWhere((Track t) => t.isPluginTrack);
      expect(mobile.canDownload(held), isFalse);
    });

    test('a switched-off plugin cannot be fetched from', () async {
      final track = await startWithOneSong(downloadable: true);
      await manager.setEnabled(alpha, false);

      expect(mobile.canDownload(track), isFalse);
    });
  });

  group('what the sync is not allowed to think about plugin music', () {
    test('it is left out of the syncable library', () async {
      await startWithOneSong();

      expect(library.allTracks, hasLength(1));
      expect(
        library.syncableTracks,
        isEmpty,
        reason: 'A plan built over the whole library would tell somebody they '
            'were a hundred songs behind and then offer to fetch them from a '
            'laptop that has never heard of them.',
      );
    });

    test('a computer\'s music is still syncable', () async {
      await startWithOneSong();
      db.upsertTracks(<Track>[
        Track(
          id: 'local-1',
          hash: 'deadbeef',
          title: 'From The Computer',
          artist: 'Artist',
          albumArtist: 'Artist',
          album: 'Album',
          duration: const Duration(minutes: 3),
          format: 'flac',
          fileSize: 4096,
          originDeviceId: 'studio',
          dateAdded: DateTime(2026),
          lastModified: DateTime(2026),
        ),
      ]);
      library.reload();

      expect(library.syncableTracks, hasLength(1));
      expect(library.syncableTracks.single.id, 'local-1');
    });
  });
}
