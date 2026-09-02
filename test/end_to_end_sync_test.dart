@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/scanner/library_scanner.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;

/// The acceptance test from the brief, run end to end:
///
/// scan a real music folder on the "PC" -> serve it -> pair a "phone" ->
/// transfer the audio -> verify the bytes -> confirm the phone can still play
/// everything after the server is gone and its app restarts.
void main() {
  final projectRoot = Directory.current.path;
  final musicFolder = Directory(p.join(projectRoot, '.testmusic'));

  late Directory sandbox;
  late Directory desktopStorage;
  late Directory phoneStorage;

  late AppDatabase desktopDb;
  late AppDatabase phoneDb;
  late LibraryStore desktopLibrary;
  late LibraryStore phoneLibrary;
  late AppPaths desktopPaths;
  late AppPaths phonePaths;
  late LibraryServer server;
  late PairingManager pairing;
  late int port;

  // The fixtures are generated, not committed (they're binary audio), so a
  // fresh clone — or CI — simply skips this suite rather than failing.
  if (!musicFolder.existsSync()) {
    const reason =
        'Generated audio fixtures are absent. Run '
        'tool/make_test_music.ps1 to enable this suite.';
    test('end-to-end sync', () {}, skip: reason);
    return;
  }

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_e2e_');
    desktopStorage = Directory(p.join(sandbox.path, 'pc'));
    phoneStorage = Directory(p.join(sandbox.path, 'phone'));

    desktopPaths = await AppPaths.forRoot(desktopStorage, makeCurrent: false);
    phonePaths = await AppPaths.forRoot(phoneStorage, makeCurrent: false);

    desktopDb = AppDatabase.open(desktopPaths.databaseFile);
    phoneDb = AppDatabase.open(phonePaths.databaseFile);
    desktopLibrary = LibraryStore(desktopDb);
    phoneLibrary = LibraryStore(phoneDb);

    pairing = PairingManager(desktopDb);
    server = LibraryServer(
      database: desktopDb,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: desktopDb.getIntSetting(SettingKeys.libraryVersion),
        trackCount: desktopDb.trackCount(),
        protocolVersion: kProtocolVersion,
        port: port,
      ),
    );

    // Use a high port so a real desktop instance on this machine can't clash.
    final started = await server.start(preferredPort: 47311);
    expect(started.isRunning, isTrue, reason: started.error);
    port = started.port!;
  });

  tearDown(() async {
    await server.stop();
    desktopDb.dispose();
    phoneDb.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows sometimes holds the SQLite WAL briefly; the temp dir is
      // disposable either way.
    }
  });

  /// Scans the music folder into the desktop database, exactly as the desktop
  /// controller does.
  Future<ScanResult> scanDesktop() async {
    final known = <String, KnownFile>{};
    desktopDb.sourceFileStates().forEach((path, state) {
      known[path] = (
        id: state.id,
        size: state.size,
        modifiedMs: state.modifiedMs,
        hash: state.hash,
        hasSpec: state.hasSpec,
      );
    });
    final idByHash = {
      for (final track in desktopDb.allTracks()) track.hash: track.id,
    };

    final result = await const LibraryScanner().scan(
      folderPath: musicFolder.path,
      artworkDirPath: desktopPaths.artworkDir.path,
      knownByPath: known,
      idByHash: idByHash,
    );

    final removed = <String>[];
    desktopDb.sourceFileStates().forEach((path, state) {
      if (!result.seenPaths.contains(path)) removed.add(state.id);
    });
    removed.removeWhere(result.upserts.map((t) => t.id).toSet().contains);

    desktopDb.upsertTracks(result.upserts);
    desktopDb.deleteTracks(removed);
    desktopDb.setIntSetting(
      SettingKeys.libraryVersion,
      desktopDb.getIntSetting(SettingKeys.libraryVersion) + 1,
    );
    desktopLibrary.reload();
    return result;
  }

  Future<LibraryClient> pairPhone() async {
    final session = pairing.begin();
    final base = Uri(scheme: 'http', host: '127.0.0.1', port: port);
    final result = await LibraryClient.pair(
      baseUri: base,
      code: session.code,
      deviceId: 'phone-under-test',
      deviceName: 'Test Phone',
    );
    return LibraryClient(baseUri: base, token: result.token);
  }

  test('scanner imports real audio with tags, artwork and hashes', () async {
    final result = await scanDesktop();

    expect(
      result.issues,
      isEmpty,
      reason: '${result.issues.map((i) => i.reason)}',
    );
    expect(desktopDb.trackCount(), 5);

    final tracks = desktopDb.allTracks();
    final firstLight = tracks.firstWhere((t) => t.title == 'First Light');

    expect(firstLight.artist, 'Neon Fields');
    expect(firstLight.albumArtist, 'Neon Fields');
    expect(firstLight.album, 'Aurora');
    expect(firstLight.trackNumber, 1);
    expect(firstLight.format, 'mp3');
    expect(firstLight.duration.inSeconds, greaterThan(0));
    expect(firstLight.hash, hasLength(64));
    expect(firstLight.fileSize, greaterThan(0));

    // Embedded cover art was extracted to the artwork cache.
    expect(firstLight.artworkPath, isNotNull);
    expect(File(firstLight.artworkPath!).existsSync(), isTrue);
    expect(File(firstLight.artworkPath!).lengthSync(), greaterThan(0));

    // Every supported container was imported.
    expect(
      tracks.map((t) => t.format).toSet(),
      containsAll(<String>{'mp3', 'flac', 'm4a', 'wav'}),
    );

    // The untagged WAV falls back to its filename rather than being dropped,
    // and — sitting loose in the library root — doesn't borrow the root folder's
    // name as its album or artist.
    final ghost = tracks.firstWhere((t) => t.format == 'wav');
    expect(ghost.title, 'Ghost Take');
    expect(ghost.trackNumber, 7);
    expect(ghost.album, 'Unknown Album');
    expect(ghost.artist, 'Unknown Artist');

    // A song two folders deep does take its album and artist from the folders
    // when the tags are missing.
    final nested = tracks.firstWhere((t) => t.title == 'Third Rail');
    expect(nested.album, 'Aurora');
  });

  test('an unchanged rescan re-hashes nothing', () async {
    await scanDesktop();
    final second = await scanDesktop();

    expect(second.upserts, isEmpty);
    expect(second.unchanged, 5);
    expect(desktopDb.trackCount(), 5);
  });

  test(
    'renaming a file keeps its identity instead of duplicating it',
    () async {
      await scanDesktop();
      final before = desktopDb.allTracks().firstWhere((t) => t.title == 'Dust');

      final original = File(before.sourcePath!);
      final renamed = File(
        p.join(original.parent.path, '01 - Dust (remaster).m4a'),
      );
      original.renameSync(renamed.path);
      addTearDown(() {
        if (renamed.existsSync()) renamed.renameSync(original.path);
      });

      await scanDesktop();

      expect(
        desktopDb.trackCount(),
        5,
        reason: 'a rename must not add a track',
      );
      final after = desktopDb.trackByHash(before.hash);
      expect(after, isNotNull);
      expect(after!.id, before.id, reason: 'identity follows the bytes');
      expect(after.sourcePath, renamed.path);
    },
  );

  test('a phone pairs, syncs, verifies bytes and plays offline', () async {
    await scanDesktop();

    final client = await pairPhone();
    addTearDown(client.close);

    final engine = SyncEngine(
      database: phoneDb,
      library: phoneLibrary,
      paths: phonePaths,
    );

    // 1. The phone learns the library and sees that it has nothing yet.
    final plan = await engine.refreshMetadata(client);
    expect(plan.missing, hasLength(5));
    expect(plan.orphaned, isEmpty);
    expect(plan.missingBytes, greaterThan(0));

    // Artwork came across with the metadata, before any audio.
    final artworkFiles = phonePaths.artworkDir.listSync().whereType<File>();
    expect(artworkFiles, isNotEmpty);

    // 2. Transfer everything.
    final statuses = <String>[];
    final status = await engine.download(
      client: client,
      tracks: plan.missing,
      onStatus: (s) {
        if (s.currentTitle != null) statuses.add(s.currentTitle!);
      },
    );

    expect(status.failures, 0);
    expect(status.completed, 5);
    expect(statuses, isNotEmpty, reason: 'progress should be reported');

    // 3. Every file is present, complete and byte-identical to the source.
    final phoneTracks = phoneDb.allTracks();
    expect(phoneTracks, hasLength(5));

    for (final track in phoneTracks) {
      expect(track.syncState, SyncState.downloaded, reason: track.title);
      expect(track.localPath, isNotNull);

      final local = File(track.localPath!);
      expect(local.existsSync(), isTrue, reason: track.title);
      expect(local.lengthSync(), track.fileSize, reason: track.title);
      expect(await hashFile(local), track.hash, reason: track.title);
      expect(track.isPlayableOffline, isTrue);
    }

    // Metadata survived the trip.
    final phoneFirstLight = phoneTracks.firstWhere(
      (t) => t.title == 'First Light',
    );
    expect(phoneFirstLight.artist, 'Neon Fields');
    expect(phoneFirstLight.album, 'Aurora');
    expect(phoneFirstLight.trackNumber, 1);
    expect(phoneFirstLight.artworkPath, isNotNull);
    expect(File(phoneFirstLight.artworkPath!).existsSync(), isTrue);

    // 4. The computer goes away.
    await server.stop();

    // 5. The phone app restarts: a fresh database handle over the same files.
    phoneDb.dispose();
    final restarted = AppDatabase.open(phonePaths.databaseFile);
    addTearDown(restarted.dispose);
    final restartedLibrary = LibraryStore(restarted)..reload();

    expect(restartedLibrary.trackCount, 5);
    expect(restartedLibrary.downloadedCount, 5);
    expect(restartedLibrary.albums, hasLength(3));
    expect(restartedLibrary.storageUsedBytes, greaterThan(0));

    // The decisive check: with no server at all, every song still resolves to a
    // real local file that the player can open.
    for (final track in restartedLibrary.tracks) {
      expect(track.isPlayableOffline, isTrue, reason: track.title);
      expect(
        File(track.playablePath!).existsSync(),
        isTrue,
        reason: track.title,
      );
    }

    // And searching still works with nothing but local data.
    expect(restartedLibrary.search('aurora').albums, hasLength(1));
    expect(restartedLibrary.search('ghost').tracks, hasLength(1));
  });

  test(
    'a second sync after new music arrives only transfers the new song',
    () async {
      await scanDesktop();
      final client = await pairPhone();
      addTearDown(client.close);

      final engine = SyncEngine(
        database: phoneDb,
        library: phoneLibrary,
        paths: phonePaths,
      );
      final first = await engine.refreshMetadata(client);
      await engine.download(
        client: client,
        tracks: first.missing,
        onStatus: (_) {},
      );

      // Drop a new file into the watched folder, as if it had just been added.
      final newAlbum = Directory(p.join(musicFolder.path, 'Late Addition'));
      newAlbum.createSync(recursive: true);
      final source = File(
        p.join(
          musicFolder.path,
          'Neon Fields',
          'Aurora',
          '01 - First Light.mp3',
        ),
      );
      final added = File(p.join(newAlbum.path, '01 - Brand New.mp3'));
      source.copySync(added.path);
      // Change the bytes so it is genuinely a different track, not a duplicate.
      added.writeAsBytesSync([
        ...added.readAsBytesSync(),
        ...List.filled(64, 0x20),
      ], flush: true);
      addTearDown(() => newAlbum.deleteSync(recursive: true));

      await scanDesktop();
      expect(desktopDb.trackCount(), 6);

      final second = await engine.refreshMetadata(client);
      expect(
        second.missing,
        hasLength(1),
        reason: 'only the new file should need transferring',
      );
      expect(
        second.missing.single.hash,
        await hashFile(added),
        reason: 'the one pending track is the file that was just added',
      );

      final status = await engine.download(
        client: client,
        tracks: second.missing,
        onStatus: (_) {},
      );
      expect(status.failures, 0);
      expect(phoneLibrary.downloadedCount, 6);
    },
  );

  test('requests without a valid token are rejected', () async {
    await scanDesktop();
    final impostor = LibraryClient(
      baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: port),
      token: 'not-a-real-token',
    );
    addTearDown(impostor.close);

    // Status is public so a phone can find a computer before pairing.
    final status = await impostor.status();
    expect(status.deviceName, 'Test PC');

    // Everything else is not.
    await expectLater(
      impostor.library(),
      throwsA(
        isA<LibraryClientException>().having(
          (e) => e.kind,
          'kind',
          ClientErrorKind.unauthorized,
        ),
      ),
    );
  });

  test('an expired or wrong pairing code cannot be redeemed', () async {
    pairing.begin();
    await expectLater(
      LibraryClient.pair(
        baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: port),
        code: 'WRONG1',
        deviceId: 'phone-2',
        deviceName: 'Impostor',
      ),
      throwsA(
        isA<LibraryClientException>().having(
          (e) => e.kind,
          'kind',
          ClientErrorKind.unauthorized,
        ),
      ),
    );
  });

  test(
    'a missing source file is reported instead of hanging the sync',
    () async {
      await scanDesktop();
      final client = await pairPhone();
      addTearDown(client.close);

      // Point a row at a file that no longer exists, as if the user deleted it
      // between the scan and the sync.
      final victim = desktopDb.allTracks().first;
      desktopDb.upsertTracks([
        victim.copyWith(
          sourcePath: p.join(musicFolder.path, 'deleted-song.mp3'),
        ),
      ]);

      final engine = SyncEngine(
        database: phoneDb,
        library: phoneLibrary,
        paths: phonePaths,
      );
      final plan = await engine.refreshMetadata(client);

      final status = await engine.download(
        client: client,
        tracks: plan.missing,
        onStatus: (_) {},
      );

      expect(status.failures, 1);
      expect(status.completed, 4, reason: 'the other songs still transfer');

      final failed = phoneDb
          .allTracks()
          .where((t) => t.syncState == SyncState.failed)
          .toList();
      expect(failed, hasLength(1));
    },
  );
}
