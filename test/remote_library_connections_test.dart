@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/sync_status.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_availability.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/sync/remote_library_connections.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:path/path.dart' as p;

/// The class desktop-to-desktop connections are built on — extracted out of
/// `MobileController` so a phone was never the only thing that could stand as
/// a *client* of somebody else's library.
///
/// Run against a real [LibraryServer], the same way a phone's pairing and
/// sync are already tested elsewhere (`device_name_test.dart`,
/// `sync_interruption_test.dart`): what matters here is that the class
/// behaves identically for a connecting party that happens to be a second
/// desktop rather than a phone, since nothing in it asks which one it is.
void main() {
  late Directory sandbox;
  late AppDatabase hostDb;
  late PairingManager pairing;
  late LibraryServer server;
  late int port;

  late AppDatabase clientDb;
  late LibraryStore clientLibrary;
  late RemoteLibraryConnections remote;

  final audio = List<int>.filled(4096, 9);
  const trackId = 'song-1';

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_remote_conn_');

    final hostPaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'host')),
      makeCurrent: false,
    );
    hostDb = AppDatabase.open(hostPaths.databaseFile);

    final audioFile = File(p.join(sandbox.path, 'song.mp3'))
      ..writeAsBytesSync(audio);
    final audioHash = await hashFile(audioFile);
    hostDb.upsertTracks([
      Track(
        id: trackId,
        hash: audioHash,
        title: 'Squabble Up',
        artist: 'Kendrick Lamar',
        albumArtist: 'Kendrick Lamar',
        album: 'GNX',
        duration: const Duration(minutes: 3),
        format: 'mp3',
        fileSize: audio.length,
        sourcePath: audioFile.path,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        syncState: SyncState.downloaded,
      ),
    ]);

    pairing = PairingManager(hostDb);
    server = LibraryServer(
      database: hostDb,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'host-under-test',
        deviceName: "Host's PC",
        libraryVersion: hostDb.getIntSetting(SettingKeys.libraryVersion),
        trackCount: hostDb.trackCount(),
        protocolVersion: kProtocolVersion,
        port: port,
      ),
    );
    final started = await server.start(preferredPort: 47911);
    expect(started.isRunning, isTrue, reason: started.error);
    port = started.port!;

    final clientPaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'client')),
      makeCurrent: false,
    );
    clientDb = AppDatabase.open(clientPaths.databaseFile);
    clientLibrary = LibraryStore(clientDb)..reload();
    remote = RemoteLibraryConnections(
      database: clientDb,
      library: clientLibrary,
      paths: clientPaths,
      identity: const DeviceIdentity(id: 'client-under-test', name: 'Client'),
      // As `DesktopController` constructs its own `remoteComputers` — the
      // scenario this whole feature adds. A phone's equivalent field stays on
      // `devices` instead; see the constructor's own note on why.
      useRemoteComputersTable: true,
    );
  });

  tearDown(() async {
    remote.dispose();
    await server.stop();
    hostDb.dispose();
    clientDb.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  test('pairing by a typed code registers the host and marks it reachable', () async {
    expect(remote.devices, isEmpty);

    final code = pairing.begin().code;
    final ok = await remote.pairManually(host: '127.0.0.1', port: port, code: code);

    expect(ok, isTrue);
    expect(remote.error, isNull);
    expect(remote.devices, hasLength(1));
    expect(remote.devices.single.name, "Host's PC");
    expect(remote.isReachable(remote.devices.single.id), isTrue);
    expect(remote.primaryDevice?.id, remote.devices.single.id);
  });

  test('a wrong code is refused, and nothing is registered', () async {
    final ok = await remote.pairManually(
      host: '127.0.0.1',
      port: port,
      code: 'WRONGCODE',
    );

    expect(ok, isFalse);
    expect(remote.error, isNotNull);
    expect(remote.devices, isEmpty);
  });

  group('once paired', () {
    late String deviceId;

    setUp(() async {
      final code = pairing.begin().code;
      await remote.pairManually(host: '127.0.0.1', port: port, code: code);
      deviceId = remote.devices.single.id;
      await remote.refresh();
    });

    Track trackFromClient() => clientDb.trackById(trackId)!;

    test('a metadata refresh mirrors the track, stamped with its origin', () {
      final track = trackFromClient();
      expect(track.originDeviceId, deviceId);
      expect(track.syncState, isNot(SyncState.downloaded));
    });

    test('an unheld track streams from the computer that has it', () {
      final track = trackFromClient();

      final standing = remote.standingFor(track);
      expect(standing.availability, TrackAvailability.streamable);
      expect(standing.isPlayable, isTrue);
      expect(standing.deviceName, "Host's PC");

      final uri = remote.streamUriFor(track);
      expect(uri, isNotNull);
      expect(uri!.port, port);
      expect(uri.queryParameters['token'], remote.devices.single.token);

      expect(remote.canDownload(track), isTrue);
    });

    test('hiding the library takes its tracks out without forgetting it', () async {
      final track = trackFromClient();
      expect(remote.isHiddenLibraryTrack(track), isFalse);

      await remote.setLibraryHidden(deviceId, true);
      expect(remote.registeredDevice(deviceId)!.hidden, isTrue);
      expect(remote.isHiddenLibraryTrack(track), isTrue);
      // Still fully paired — hiding is a display choice, not a disconnect.
      expect(remote.isReachable(deviceId), isTrue);
      expect(remote.canDownload(track), isTrue);

      await remote.setLibraryHidden(deviceId, false);
      expect(remote.isHiddenLibraryTrack(track), isFalse);
    });

    test('downloading a selected track pulls the audio and marks it kept', () async {
      final track = trackFromClient();

      await remote.downloadTracks([track]);

      final downloaded = clientDb.trackById(trackId)!;
      expect(downloaded.syncState, SyncState.downloaded);
      expect(File(downloaded.localPath!).readAsBytesSync(), audio);
    });

    test('forgetting the computer clears it from the registry', () async {
      await remote.unpairDevice(deviceId);

      expect(remote.devices, isEmpty);
      expect(remote.primaryDevice, isNull);
      expect(remote.registeredDevice(deviceId), isNull);
    });

    test('libraryForDevice reports the host by name and reach', () {
      final device = remote.devices.single;
      final library = remote.libraryForDevice(device);

      expect(library.name, "Host's PC");
      expect(library.kind, LibraryKind.myComputer);
      expect(library.link, LinkState.connected);
    });
  });
}
