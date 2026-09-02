@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_availability.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// The rule this file exists to protect, in one sentence: **the phone's library
/// is a description of what the phone can play, and everything else is opt-in.**
///
/// Three claims follow from it and each is easy to break without noticing:
///
/// * A song this device is not holding is not listed — but it is still *in* the
///   library, so the sync can still fetch it and the storage screen can still
///   count it. A filter that reached the sync would leave a phone unable to
///   download the very songs it was hiding.
/// * When they are listed, a song whose computer is out of reach is marked as
///   such, and says which computer.
/// * A phone paired with two computers holds two libraries in one table.
///   Refreshing from one of them must not read the other's music as deleted.
///
/// The last one is the expensive failure: without the origin stamp, syncing the
/// laptop would offer to free up the desktop's entire library as orphaned.
void main() {
  group('the library lists what this device is holding', () {
    late AppDatabase db;
    late LibraryStore library;

    /// The phone's rule, as the controller supplies it: hidden unless the audio
    /// is stored here.
    bool notOnThisDevice(Track track) => !track.isPlayableOffline;

    setUp(() {
      db = AppDatabase.openInMemory();
      db.upsertTracks([
        _track('here-1', title: 'Held Here', localPath: '/phone/here-1.m4a'),
        _track('there-1', title: 'On The Laptop', deviceId: 'laptop'),
        _track('there-2', title: 'On The Desktop', deviceId: 'desktop'),
      ]);
      library = LibraryStore(db)..reload();
    });

    tearDown(() => db.dispose());

    test('shows everything until somebody says otherwise', () {
      // The computer's own case, and the phone's before the rule is applied.
      expect(library.tracks, hasLength(3));
      expect(library.hiddenCount, 0);
      expect(library.isFiltering, isFalse);
    });

    test('hides the songs that are not stored on this device', () {
      library.applyVisibility(isHidden: notOnThisDevice);

      expect(library.tracks.map((t) => t.id), ['here-1']);
      expect(library.hiddenCount, 2);
      expect(library.isFiltering, isTrue);
    });

    test('keeps them in the library, where the sync can still see them', () {
      library.applyVisibility(isHidden: notOnThisDevice);

      // The distinction the whole design rests on. `tracks` is what a list
      // draws; `allTracks` is what the sync plans against. A filter that
      // reached the second one would hide a song from the only machinery that
      // could ever un-hide it.
      expect(library.allTracks, hasLength(3));
      expect(library.trackCount, 3);
      expect(library.visibleCount, 1);
      expect(library.downloadedCount, 1);
    });

    test('takes the groupings with it, so no page disagrees with another', () {
      library.applyVisibility(isHidden: notOnThisDevice);

      // Albums and artists are derived from the visible list, so the Library
      // masthead's three superscript figures describe the three pages behind
      // them rather than the table underneath.
      expect(library.albums.expand((a) => a.tracks).map((t) => t.id), [
        'here-1',
      ]);
      expect(library.artists.expand((a) => a.tracks).map((t) => t.id), [
        'here-1',
      ]);
      expect(library.search('on the').tracks, isEmpty);
    });

    test('shows them again when asked, without re-reading the database', () {
      library
        ..applyVisibility(isHidden: notOnThisDevice)
        ..applyVisibility(isHidden: notOnThisDevice, showHidden: true);

      expect(library.tracks, hasLength(3));
      expect(library.hiddenCount, 0);
      expect(library.showsHidden, isTrue);
      expect(library.isFiltering, isFalse);
    });

    test('a hidden song can still be found, liked and played', () {
      library.applyVisibility(isHidden: notOnThisDevice);

      // All three reach past the filter deliberately. A song can be playing —
      // streamed from a computer — while the listings are hiding it, and its
      // heart, its play count and the menu that resolved it all have to work.
      expect(library.trackById('there-1'), isNotNull);

      library.setLiked('there-1', true);
      expect(db.trackById('there-1')!.liked, isTrue);

      library.registerPlay('there-1');
      expect(
        library.allTracks.firstWhere((t) => t.id == 'there-1').playCount,
        1,
      );
    });

    test('a play is counted once, not once per list it appears in', () {
      // The visible list is a copy of the full one, so anything editing a track
      // in place has two lists to keep in step — and the obvious way to write
      // that increments the counter twice on any song present in both.
      library.applyVisibility(isHidden: notOnThisDevice, showHidden: true);
      library.registerPlay('here-1');

      expect(library.tracks.firstWhere((t) => t.id == 'here-1').playCount, 1);
      expect(
        library.allTracks.firstWhere((t) => t.id == 'here-1').playCount,
        1,
      );
    });
  });

  group('where a song stands', () {
    test('held here is playable and never hidden', () {
      const standing = TrackStanding.here;

      expect(standing.isOnDevice, isTrue);
      expect(standing.isPlayable, isTrue);
      expect(standing.isHidden, isFalse);
      expect(standing.reason, isEmpty);
    });

    test('streamable is playable, and therefore listed', () {
      const standing = TrackStanding(
        TrackAvailability.streamable,
        deviceName: 'Studio PC',
      );

      // The rule the filter actually draws: hidden means unplayable, not
      // "not stored here". Connecting a computer makes its library available,
      // and hiding what somebody had just connected would make the pairing look
      // as though it had not worked.
      expect(standing.isPlayable, isTrue);
      expect(standing.isHidden, isFalse);
      expect(standing.reason, isEmpty);
    });

    test('only what cannot be played is hidden', () {
      expect(TrackAvailability.onDevice.isHidden, isFalse);
      expect(TrackAvailability.streamable.isHidden, isFalse);
      expect(TrackAvailability.unavailable.isHidden, isTrue);

      // The two questions are the same question, asked from either side. If
      // they ever come apart, a row is either inert on screen or missing while
      // playable.
      for (final availability in TrackAvailability.values) {
        expect(availability.isHidden, !availability.isPlayable);
      }
    });

    test('unreachable names the machine and says to reconnect to it', () {
      const standing = TrackStanding(
        TrackAvailability.unavailable,
        deviceName: 'Studio PC',
      );

      expect(standing.isPlayable, isFalse);
      expect(standing.isUnavailable, isTrue);
      expect(standing.reason, contains('Studio PC'));
      // Reconnect, never "download it" — a computer that cannot be reached
      // cannot send a file either, and advising it sends somebody in a circle.
      expect(standing.reason, contains('Reconnect'));
      expect(standing.reason.toLowerCase(), isNot(contains('download')));
    });

    test('a song from a forgotten device still explains itself', () {
      const standing = TrackStanding(TrackAvailability.unavailable);

      expect(standing.reason, isNotEmpty);
      expect(standing.reason, contains('no longer connected'));
    });
  });

  group('a phone paired with two computers', () {
    late Directory sandbox;
    late AppPaths phonePaths;
    late AppDatabase phoneDb;
    late LibraryStore phoneLibrary;
    late SyncEngine engine;
    late _FakeComputer laptop;
    late _FakeComputer desktop;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_twopcs_');
      phonePaths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'phone')),
      );
      phoneDb = AppDatabase.open(phonePaths.databaseFile);
      phoneLibrary = LibraryStore(phoneDb);
      engine = SyncEngine(
        database: phoneDb,
        library: phoneLibrary,
        paths: phonePaths,
      );

      laptop = await _FakeComputer.start(
        root: Directory(p.join(sandbox.path, 'laptop')),
        deviceId: 'laptop',
        name: 'Laptop',
        titles: const ['Laptop Song A', 'Laptop Song B'],
        port: 47731,
      );
      desktop = await _FakeComputer.start(
        root: Directory(p.join(sandbox.path, 'desktop')),
        deviceId: 'desktop',
        name: 'Studio PC',
        titles: const ['Desktop Song A'],
        port: 47732,
      );
    });

    tearDown(() async {
      await laptop.stop();
      await desktop.stop();
      phoneDb.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test('every song remembers which computer it came from', () async {
      await engine.refreshMetadata(laptop.client, deviceId: 'laptop');
      await engine.refreshMetadata(desktop.client, deviceId: 'desktop');

      final byTitle = {
        for (final track in phoneLibrary.allTracks) track.title: track,
      };
      expect(byTitle, hasLength(3));
      expect(byTitle['Laptop Song A']!.originDeviceId, 'laptop');
      expect(byTitle['Laptop Song B']!.originDeviceId, 'laptop');
      expect(byTitle['Desktop Song A']!.originDeviceId, 'desktop');
    });

    test("refreshing one does not read the other's music as deleted", () async {
      await engine.refreshMetadata(laptop.client, deviceId: 'laptop');
      await engine.refreshMetadata(desktop.client, deviceId: 'desktop');

      // The failure this whole feature had to be built around. Before songs
      // carried an origin, the desktop's answer named none of the laptop's
      // tracks — so the laptop's entire library came back as orphaned, and the
      // sync screen offered to free up the space it was using.
      final again = await engine.refreshMetadata(
        desktop.client,
        deviceId: 'desktop',
        profile: SyncProfile.original,
      );

      expect(again.orphaned, isEmpty);
      expect(phoneLibrary.allTracks, hasLength(3));
    });

    test(
      'a song genuinely deleted on its own computer is still noticed',
      () async {
        await engine.refreshMetadata(laptop.client, deviceId: 'laptop');
        await engine.refreshMetadata(desktop.client, deviceId: 'desktop');

        laptop.forgetFirstTrack();
        final plan = await engine.refreshMetadata(
          laptop.client,
          deviceId: 'laptop',
        );

        // Scoping the orphan check must narrow it, not switch it off.
        expect(plan.orphaned.map((t) => t.title), ['Laptop Song A']);
      },
    );

    test('each computer keeps its own library version', () async {
      await engine.refreshMetadata(laptop.client, deviceId: 'laptop');
      await engine.refreshMetadata(desktop.client, deviceId: 'desktop');

      expect(
        phoneDb.getIntSetting(SettingKeys.libraryVersionFor('laptop')),
        laptop.version,
      );
      expect(
        phoneDb.getIntSetting(SettingKeys.libraryVersionFor('desktop')),
        desktop.version,
      );
    });

    test('a download from one computer stays attributed to it', () async {
      await engine.refreshMetadata(laptop.client, deviceId: 'laptop');

      final track = phoneLibrary.allTracks.first;
      phoneDb.updateSyncState(
        track.id,
        SyncState.downloaded,
        localPath: '/phone/${track.id}.flac',
      );
      // A second refresh rewrites the row from the wire payload, which carries
      // no origin of its own.
      await engine.refreshMetadata(laptop.client, deviceId: 'laptop');

      phoneLibrary.reload();
      final after = phoneLibrary.allTracks.firstWhere((t) => t.id == track.id);
      expect(after.originDeviceId, 'laptop');
    });
  });

  group('upgrading a phone that had one computer', () {
    late Directory sandbox;
    late String path;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('musicsync_origin_migrate');
      path = p.join(sandbox.path, 'library.db');

      // Version 7 is today's schema without the origin column, made by taking
      // the column away rather than by copying the create statements here.
      AppDatabase.open(path)
        ..setSetting(SettingKeys.pairedServerId, 'the-only-pc')
        ..upsertTrack(_track('old-1', title: 'Old Song'))
        ..dispose();

      sqlite3.open(path)
        ..execute('ALTER TABLE tracks DROP COLUMN origin_device_id')
        ..execute('PRAGMA user_version = 7')
        ..close();
    });

    tearDown(() {
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test('every song it already had is stamped with that computer', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      // Backfilled during the migration rather than left for the next sync.
      // A row that knows no computer looks exactly like one whose computer has
      // been forgotten, so without this an upgrade would show a library of
      // songs claiming to be unreachable until somebody happened to sync.
      expect(upgraded.trackById('old-1')!.originDeviceId, 'the-only-pc');
    });

    test(
      'survives a migration that was interrupted after the column landed',
      () {
        // `_upgrade` is not transactional, so a process killed between the ALTER
        // and the version bump comes back holding the column and still claiming
        // to be at 7. That phone must still be able to open its own library.
        sqlite3.open(path)
          ..execute('ALTER TABLE tracks ADD COLUMN origin_device_id TEXT')
          ..close();

        final upgraded = AppDatabase.open(path);
        addTearDown(upgraded.dispose);

        expect(upgraded.trackById('old-1'), isNotNull);
      },
    );
  });
}

Track _track(
  String id, {
  required String title,
  String? localPath,
  String? deviceId,
}) {
  return Track(
    id: id,
    hash: 'hash-$id',
    title: title,
    artist: 'The Band',
    albumArtist: 'The Band',
    album: 'The Record',
    duration: const Duration(minutes: 3),
    format: 'flac',
    fileSize: 4096,
    localPath: localPath,
    originDeviceId: deviceId,
    syncState: localPath == null ? SyncState.remote : SyncState.downloaded,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
    spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
  );
}

/// A computer on the network, with a library of its own.
///
/// A real [LibraryServer] over real HTTP rather than a stub, for the same reason
/// the rest of the suite uses one: the claim being tested is about two libraries
/// merging into one table, and a fake that returned canned payloads would prove
/// the test's own arithmetic rather than the engine's.
class _FakeComputer {
  _FakeComputer._({
    required this.db,
    required this.server,
    required this.client,
  });

  final AppDatabase db;
  final LibraryServer server;
  final LibraryClient client;

  int get version => db.getIntSetting(SettingKeys.libraryVersion);

  static Future<_FakeComputer> start({
    required Directory root,
    required String deviceId,
    required String name,
    required List<String> titles,
    required int port,
  }) async {
    final paths = await AppPaths.forRoot(root, makeCurrent: false);
    final db = AppDatabase.open(paths.databaseFile);

    final music = Directory(p.join(root.path, 'music'))
      ..createSync(recursive: true);
    for (var i = 0; i < titles.length; i++) {
      final file = File(p.join(music.path, '$deviceId-$i.flac'))
        ..writeAsBytesSync(List<int>.generate(2048, (b) => (b + i) & 0xff));
      db.upsertTrack(
        _track(
          '$deviceId-$i',
          title: titles[i],
          deviceId: null,
        ).copyWith(sourcePath: file.path),
      );
    }
    db.setIntSetting(SettingKeys.libraryVersion, titles.length);

    final pairing = PairingManager(db);
    final server = LibraryServer(
      database: db,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: deviceId,
        deviceName: name,
        libraryVersion: db.getIntSetting(SettingKeys.libraryVersion),
        trackCount: titles.length,
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: '9.9.9',
      ),
    );
    final started = await server.start(preferredPort: port);
    expect(started.isRunning, isTrue, reason: started.error);

    final device = pairing.redeem(
      code: pairing.begin().code,
      deviceId: 'phone-under-test',
      deviceName: 'Test Phone',
    )!;

    return _FakeComputer._(
      db: db,
      server: server,
      client: LibraryClient(
        baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: started.port!),
        token: device.token,
      ),
    );
  }

  /// Deletes one song, as somebody clearing out their music folder would.
  void forgetFirstTrack() {
    final first = db.allTracks().first;
    db
      ..deleteTracks([first.id])
      ..setIntSetting(
        SettingKeys.libraryVersion,
        db.getIntSetting(SettingKeys.libraryVersion) + 1,
      );
  }

  Future<void> stop() async {
    client.close();
    await server.stop();
    db.dispose();
  }
}
