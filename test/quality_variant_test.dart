@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/sync_status.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;

/// A converted file is a different file, and the whole transfer has to agree
/// about that.
///
/// The failure this guards against is quiet and total: check the received
/// bytes against the *source's* hash and every download at a converting
/// quality fails as corrupt, while checking against nothing at all would let a
/// truncated file through. So the hash the phone verifies must be the hash of
/// the bytes the computer actually sent, and the phone must record what it now
/// holds rather than what the computer holds.
void main() {
  late Directory sandbox;
  late AppPaths desktopPaths;
  late AppPaths phonePaths;
  late AppDatabase desktopDb;
  late AppDatabase phoneDb;
  late LibraryServer server;
  late LibraryClient client;
  late LibraryStore phoneLibrary;
  late SyncEngine engine;
  late int port;
  late Track sourceTrack;

  /// Stands in for a FLAC: bytes that are unmistakably not an m4a, sized so
  /// that "did the right file arrive" has an obvious answer.
  final flacBytes = List<int>.generate(240 * 1024, (i) => (i * 7) & 0xff);

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_variant_');

    desktopPaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'pc')),
      makeCurrent: false,
    );
    phonePaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'phone')),
    );

    desktopDb = AppDatabase.open(desktopPaths.databaseFile);
    phoneDb = AppDatabase.open(phonePaths.databaseFile);
    phoneLibrary = LibraryStore(phoneDb);
    engine = SyncEngine(
      database: phoneDb,
      library: phoneLibrary,
      paths: phonePaths,
    );

    final music = Directory(p.join(sandbox.path, 'music'))..createSync();
    final file = File(p.join(music.path, 'song.flac'))
      ..writeAsBytesSync(flacBytes);
    final hash = await hashFile(file);

    sourceTrack = Track(
      id: 'track-1',
      hash: hash,
      title: 'A Song',
      artist: 'An Artist',
      albumArtist: 'An Artist',
      album: 'An Album',
      duration: const Duration(minutes: 4),
      format: 'flac',
      fileSize: flacBytes.length,
      sourcePath: file.path,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      spec: const AudioSpec(
        codec: AudioCodec.flac,
        sampleRate: 44100,
        bitDepth: 16,
        bitrate: 900000,
        channels: 2,
      ),
    );
    desktopDb.upsertTrack(sourceTrack);
    // The phone knows about it from a metadata sync; it just hasn't the audio.
    phoneDb.upsertTrack(sourceTrack.copyWith(sourcePath: ''));

    final pairing = PairingManager(desktopDb);
    // No transcoder is wired up: this is a computer that cannot convert, which
    // is exactly the fallback path every build has to get right.
    server = LibraryServer(
      database: desktopDb,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: 1,
        trackCount: 1,
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: '9.9.9',
      ),
    );

    final started = await server.start(preferredPort: 47611);
    expect(started.isRunning, isTrue, reason: started.error);
    port = started.port!;

    final code = pairing.begin().code;
    final device = pairing.redeem(
      code: code,
      deviceId: 'phone-under-test',
      deviceName: 'Test Phone',
    )!;

    client = LibraryClient(
      baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: port),
      token: device.token,
    );
  });

  tearDown(() async {
    client.close();
    await server.stop();
    desktopDb.dispose();
    phoneDb.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  test('a computer that cannot convert says so instead of failing', () async {
    final variant = await client.variant(
      trackId: sourceTrack.id,
      profile: SyncProfile.balanced,
    );

    expect(variant, isNotNull);
    expect(
      variant!.profileId,
      SyncProfile.original.id,
      reason: 'the request was answered, just not with a conversion',
    );
    expect(variant.converted, isFalse);
    expect(variant.hash, sourceTrack.hash);
    expect(variant.size, flacBytes.length);
  });

  test('asking for the originals never involves the variant route', () async {
    // Nothing to negotiate, so nothing is asked. This is also what a build
    // predating quality profiles does, and it has to keep working.
    expect(
      await client.variant(
        trackId: sourceTrack.id,
        profile: SyncProfile.original,
      ),
      isNull,
    );
  });

  test('the audio response describes the bytes it is sending', () async {
    final target = File(p.join(sandbox.path, 'received.bin'));
    final outcome = await client.downloadAudio(
      trackId: sourceTrack.id,
      target: target,
      profile: SyncProfile.balanced,
    );

    expect(outcome.received, flacBytes.length);
    expect(outcome.variantHash, sourceTrack.hash);
    expect(outcome.variantProfile, SyncProfile.original.id);
    expect(await hashFile(target), outcome.variantHash);
  });

  test('a download records what this phone now holds', () async {
    final statuses = <SyncStatus>[];
    final result = await engine.download(
      client: client,
      tracks: [phoneDb.trackById(sourceTrack.id)!],
      profile: SyncProfile.balanced,
      onStatus: statuses.add,
    );

    expect(result.failures, 0, reason: result.message);
    expect(result.completed, 1);

    phoneLibrary.reload();
    final stored = phoneLibrary.trackById(sourceTrack.id)!;

    expect(stored.syncState, SyncState.downloaded);
    expect(File(stored.localPath!).existsSync(), isTrue);
    expect(await hashFile(File(stored.localPath!)), sourceTrack.hash);

    // Nothing was converted, so the phone holds the computer's own file and
    // says exactly that rather than inventing an AAC bitrate for it.
    expect(stored.localProfile, SyncProfile.original.id);
    expect(stored.heldSpec.codec, AudioCodec.flac);
    expect(stored.heldSize, flacBytes.length);
  });

  test('bytes that do not match the advertised hash are thrown away', () async {
    // The source changes underneath the index — an edited tag, a re-rip —
    // so what the server sends no longer hashes to what the row claims.
    File(
      sourceTrack.sourcePath!,
    ).writeAsBytesSync(List<int>.filled(flacBytes.length, 9));

    final result = await engine.download(
      client: client,
      tracks: [phoneDb.trackById(sourceTrack.id)!],
      profile: SyncProfile.balanced,
      onStatus: (_) {},
    );

    expect(result.completed, 0);
    expect(result.failures, 1);

    phoneLibrary.reload();
    final stored = phoneLibrary.trackById(sourceTrack.id)!;
    expect(stored.syncState, SyncState.failed);
    expect(
      stored.localPath,
      isNull,
      reason: 'a file that failed its checksum must not be playable',
    );
  });

  test(
    'a missing source is reported as missing, not as a conversion fault',
    () async {
      File(sourceTrack.sourcePath!).deleteSync();

      expect(
        () => client.variant(
          trackId: sourceTrack.id,
          profile: SyncProfile.balanced,
        ),
        returnsNormally,
      );

      final target = File(p.join(sandbox.path, 'gone.bin'));
      await expectLater(
        client.downloadAudio(
          trackId: sourceTrack.id,
          target: target,
          profile: SyncProfile.balanced,
        ),
        throwsA(
          isA<LibraryClientException>().having(
            (e) => e.kind,
            'kind',
            ClientErrorKind.missing,
          ),
        ),
      );
    },
  );
}
