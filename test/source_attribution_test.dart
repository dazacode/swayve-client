import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/source_grouping.dart';
import 'package:music_sync/mobile/mobile_controller.dart';

/// Which library a song came from, and what it is called when there is no
/// answer.
///
/// This is the file behind the *NOT CONNECTED / 7* heading that used to sit
/// over SoundCloud and YouTube Music results. Those results were not
/// disconnected — the service had just answered — but the resolver behind the
/// heading only ever searched the **devices** table, and a plugin track's
/// origin is `plugin:<id>`, which is not a device. So it fell through to the
/// unknown bucket and borrowed the words for a lapsed pairing.
void main() {
  const soundCloudId = 'plugin:app.example.soundcloud';

  Track song({
    String? origin,
    bool downloaded = false,
  }) {
    return Track(
      id: 'song',
      hash: 'hash',
      title: 'Aurora',
      artist: 'Ghost Radio',
      albumArtist: 'Ghost Radio',
      album: 'Nightdrive',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      originDeviceId: origin,
      localPath: downloaded ? '/music/song.flac' : null,
      syncState: downloaded ? SyncState.downloaded : SyncState.remote,
    );
  }

  /// Everything this phone can currently name — the shape a caller composes
  /// once and passes in. Note that a plugin library is simply in it, and has
  /// been ever since `MobileController.libraries` started appending them.
  final known = {
    MusicLibrary.thisDeviceId,
    'sean-pc',
    soundCloudId,
  };

  group('the bug', () {
    test('a plugin track resolves to the plugin library holding it', () {
      expect(sourceIdFor(song(origin: soundCloudId), known), soundCloudId);
    });

    test('and does so without any device lookup being possible', () {
      // No fallback at all — nothing that could reach the devices table. The
      // libraries list is enough on its own, which is the whole point: the
      // answer was always in the room.
      expect(
        sourceIdFor(song(origin: soundCloudId), known, fallback: (_) => null),
        soundCloudId,
      );
    });

    test('a plugin track is not filed under the unknown bucket', () {
      expect(
        sourceIdFor(song(origin: soundCloudId), known),
        isNot(unknownSourceId),
      );
    });
  });

  group('everything else it still gets right', () {
    test('a downloaded copy belongs to this phone, whatever stamped it', () {
      expect(
        sourceIdFor(song(origin: 'sean-pc', downloaded: true), known),
        MusicLibrary.thisDeviceId,
      );
    });

    test('a paired computer resolves to itself', () {
      expect(sourceIdFor(song(origin: 'sean-pc'), known), 'sean-pc');
    });

    test('a row stamped with nothing falls back to the one computer', () {
      expect(
        sourceIdFor(song(), known, fallback: (_) => 'sean-pc'),
        'sean-pc',
      );
    });

    test('a fallback naming a library nobody knows is not believed', () {
      expect(
        sourceIdFor(song(), known, fallback: (_) => 'a-machine-from-2019'),
        unknownSourceId,
      );
    });
  });

  group('the genuinely unknown case', () {
    test('a computer this phone has forgotten has no source', () {
      expect(
        sourceIdFor(song(origin: 'a-computer-long-forgotten'), known),
        unknownSourceId,
      );
    });

    test('and is not described with the words for a lapsed pairing', () {
      // "Not connected" is what `MusicLibrary.statusLabel` says for a pairing
      // that has lapsed — a real state, with something a person can do about
      // it. This is the state where there is nothing to do and nothing to
      // reconnect to, and it must not borrow the other one's sentence.
      expect(unknownSourceLabel, isNot('Not connected'));
      expect(
        const MusicLibrary(
          id: 'x',
          name: 'x',
          kind: LibraryKind.myComputer,
          trackCount: 0,
        ).statusLabel,
        isNot(unknownSourceLabel),
      );
    });

    test('the unknown bucket is one bucket, not one per forgotten machine', () {
      expect(
        sourceIdFor(song(origin: 'gone-a'), known),
        sourceIdFor(song(origin: 'gone-b'), known),
      );
    });
  });

  group('the heading a reader actually sees', () {
    late AppDatabase db;
    late Directory sandbox;
    late AppPaths paths;
    late LibraryStore library;
    late MobileController mobile;

    setUp(() async {
      db = AppDatabase.openInMemory();
      sandbox = Directory.systemTemp.createTempSync('swayve_source_labels_');
      paths = await AppPaths.forRoot(sandbox, makeCurrent: false);
      library = LibraryStore(db)..reload();
      mobile = MobileController(
        database: db,
        library: library,
        paths: paths,
        identity: const DeviceIdentity(id: 'phone', name: 'This iPhone'),
      );
      // The registry without the network half of `init`, which would go
      // hunting for a computer that does not exist.
      await mobile.loadDevices();
    });

    tearDown(() {
      mobile.dispose();
      db.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // A sandbox that will not delete is a few kilobytes in the temp
        // folder, and failing a passing test over it helps nobody.
      }
    });

    /// The libraries a phone with one plugin installed actually holds — the
    /// same list `MobileController.libraries` composes, and the same list
    /// Explore reads once per build and passes around.
    List<MusicLibrary> librariesWithSoundCloud() => [
          MusicLibrary.onThisDevice(name: 'This iPhone', trackCount: 0),
          MusicLibrary.forPlugin(
            pluginId: 'app.example.soundcloud',
            name: 'SoundCloud',
            trackCount: 7,
            grant: LibraryGrant.full,
          ),
        ];

    test('a run of plugin results is headed with the service, not with a '
        'sentence about being disconnected', () {
      final groups = groupTracksBySource(
        [song(origin: soundCloudId)],
        mobile,
        librariesWithSoundCloud(),
      );

      expect(groups.single.label, 'SoundCloud');
      expect(groups.single.label, isNot('Not connected'));
    });

    test('a song from a computer this phone has forgotten says so honestly',
        () {
      final groups = groupTracksBySource(
        [song(origin: 'a-computer-long-forgotten')],
        mobile,
        librariesWithSoundCloud(),
      );

      expect(groups.single.label, unknownSourceLabel);
    });

    test('a downloaded plugin song is headed with this phone', () {
      final groups = groupTracksBySource(
        [song(origin: soundCloudId, downloaded: true)],
        mobile,
        librariesWithSoundCloud(),
      );

      expect(groups.single.label, 'This iPhone');
    });
  });
}
