import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/mobile/storage/storage_manager.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;

/// Keeping a growing library inside a phone that does not grow.
///
/// The thing worth guarding here is the order: this deletes someone's music,
/// so it has to take the songs they stopped listening to and no others, and it
/// has to be able to say what it will take before it takes it.
void main() {
  late Directory sandbox;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late StorageManager storage;

  const megabyte = 1024 * 1024;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_storage_');
    paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'storage')));
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    storage = StorageManager(database: db, library: library, paths: paths);
  });

  tearDown(() {
    db.dispose();
    sandbox.deleteSync(recursive: true);
  });

  /// Adds a downloaded track with a real file behind it.
  Track downloaded(
    String id, {
    required int sizeBytes,
    DateTime? lastPlayed,
    DateTime? added,
    String profile = 'balanced',
  }) {
    final file = File(paths.audioFile(id, 'm4a'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(sizeBytes, 0));

    final track = Track(
      id: id,
      hash: 'hash-$id',
      title: id,
      artist: 'Artist',
      albumArtist: 'Artist',
      album: 'Album',
      duration: const Duration(minutes: 4),
      format: 'm4a',
      // The computer's copy is far larger — this is a converted download.
      fileSize: sizeBytes * 5,
      dateAdded: added ?? DateTime(2026, 1, 1),
      lastModified: DateTime(2026, 1, 1),
      localPath: file.path,
      syncState: SyncState.downloaded,
      lastPlayed: lastPlayed,
      spec: const AudioSpec(
        codec: AudioCodec.flac,
        bitDepth: 16,
        sampleRate: 44100,
      ),
      localSpec: const AudioSpec(codec: AudioCodec.aac, bitrate: 192000),
      localProfile: profile,
      localSize: sizeBytes,
    );
    db.upsertTrack(track);
    return track;
  }

  group('what is counted', () {
    test('space used is the size of the local copy, not the computer\'s', () {
      downloaded('a', sizeBytes: 5 * megabyte);
      downloaded('b', sizeBytes: 5 * megabyte);
      library.reload();

      // Each row claims a 25 MB source and a 5 MB download. Counting the
      // former would show 50 MB used on a phone holding 10 MB, and no amount
      // of deleting would ever make that number true.
      expect(library.storageUsedBytes, 10 * megabyte);
    });

    test('a track that is not downloaded counts as nothing', () {
      final track = downloaded('a', sizeBytes: 5 * megabyte);
      db.updateSyncState(track.id, SyncState.remote, clearLocalPath: true);
      library.reload();

      expect(library.storageUsedBytes, 0);
    });

    test('a file the profile declined to touch is not called converted', () {
      // An MP3 fetched under "Balanced": a profile is recorded, and nothing
      // was converted. Reporting otherwise would put "converted to fit this
      // device" under a song that is byte-for-byte what the computer holds.
      const mp3 = AudioSpec(codec: AudioCodec.mp3, bitrate: 320000);
      final track = Track(
        id: 'untouched',
        hash: 'h',
        title: 'Song',
        artist: 'A',
        albumArtist: 'A',
        album: 'Album',
        duration: const Duration(minutes: 4),
        format: 'mp3',
        fileSize: 9 * megabyte,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        syncState: SyncState.downloaded,
        spec: mp3,
        localSpec: mp3,
        localProfile: 'balanced',
        localSize: 9 * megabyte,
      );

      expect(track.wasConverted, isFalse);
    });

    test('a file that really was converted says so', () {
      final track = downloaded('converted', sizeBytes: 5 * megabyte);
      expect(track.wasConverted, isTrue);
      expect(track.heldSpec.codec, AudioCodec.aac);
      expect(track.spec.codec, AudioCodec.flac);
    });

    test('clearing a download forgets what that copy was', () {
      final track = downloaded('a', sizeBytes: 5 * megabyte);
      db.updateSyncState(track.id, SyncState.remote, clearLocalPath: true);
      library.reload();

      final reloaded = library.trackById('a')!;
      expect(reloaded.localSpec, isNull);
      expect(reloaded.localProfile, isNull);
      expect(
        reloaded.heldSpec.codec,
        AudioCodec.flac,
        reason: 'with no local copy, the computer\'s file is what it is',
      );
    });
  });

  group('eviction order', () {
    test('the songs played longest ago go first', () {
      downloaded(
        'recent',
        sizeBytes: 4 * megabyte,
        lastPlayed: DateTime(2026, 8, 1),
      );
      downloaded(
        'ancient',
        sizeBytes: 4 * megabyte,
        lastPlayed: DateTime(2024, 1, 1),
      );
      downloaded(
        'middling',
        sizeBytes: 4 * megabyte,
        lastPlayed: DateTime(2026, 1, 1),
      );
      library.reload();

      final order = storage.nextToGo().map((t) => t.id).toList();
      expect(order, ['ancient', 'middling', 'recent']);
    });

    test('a song never played falls back to when it arrived', () {
      downloaded(
        'never-played',
        sizeBytes: 4 * megabyte,
        added: DateTime(2023, 1, 1),
      );
      downloaded(
        'played-once',
        sizeBytes: 4 * megabyte,
        added: DateTime(2026, 1, 1),
        lastPlayed: DateTime(2026, 6, 1),
      );
      library.reload();

      expect(storage.nextToGo().first.id, 'never-played');
    });

    test('anything named as kept is never offered up', () {
      downloaded('old', sizeBytes: 4 * megabyte, lastPlayed: DateTime(2020));
      downloaded('new', sizeBytes: 4 * megabyte, lastPlayed: DateTime(2026, 8));
      library.reload();

      final order = storage.nextToGo(keep: {'old'}).map((t) => t.id);
      expect(order, isNot(contains('old')));
    });
  });

  group('planning against the budget', () {
    test('no budget means nothing is ever planned for removal', () {
      for (var i = 0; i < 10; i++) {
        downloaded('t$i', sizeBytes: 10 * megabyte);
      }
      library.reload();

      expect(storage.budget, isNull);
      expect(storage.planEviction().isEmpty, isTrue);
      expect(
        storage.planEviction(incomingBytes: 500 * megabyte).isEmpty,
        isTrue,
      );
    });

    test('a plan frees exactly enough and no more', () {
      for (var i = 0; i < 10; i++) {
        downloaded(
          't$i',
          sizeBytes: 10 * megabyte,
          lastPlayed: DateTime(2020 + i, 1, 1),
        );
      }
      library.reload();
      storage.budget = 70 * megabyte;

      final plan = storage.planEviction();
      // 100 MB held against a 70 MB cap: three of the ten have to go.
      expect(plan.tracks, hasLength(3));
      expect(plan.bytes, 30 * megabyte);
      expect(plan.usedAfter, 70 * megabyte);
      expect(plan.tracks.map((t) => t.id), ['t0', 't1', 't2']);
    });

    test('an incoming sync is planned for before it runs, not after', () {
      for (var i = 0; i < 5; i++) {
        downloaded(
          't$i',
          sizeBytes: 10 * megabyte,
          lastPlayed: DateTime(2020 + i, 1, 1),
        );
      }
      library.reload();
      storage.budget = 60 * megabyte;

      // 50 MB held, 60 MB cap: nothing to do until you know 30 MB is coming.
      expect(storage.planEviction().isEmpty, isTrue);

      final plan = storage.planEviction(incomingBytes: 30 * megabyte);
      expect(plan.bytes, greaterThanOrEqualTo(20 * megabyte));
    });

    test('applying a plan deletes the files and frees the space', () async {
      for (var i = 0; i < 4; i++) {
        downloaded(
          't$i',
          sizeBytes: 10 * megabyte,
          lastPlayed: DateTime(2020 + i, 1, 1),
        );
      }
      library.reload();
      storage.budget = 20 * megabyte;

      final plan = storage.planEviction();
      final freed = await storage.apply(plan);

      expect(freed, 20 * megabyte);
      expect(File(paths.audioFile('t0', 'm4a')).existsSync(), isFalse);
      expect(File(paths.audioFile('t3', 'm4a')).existsSync(), isTrue);
      expect(library.storageUsedBytes, 20 * megabyte);
    });

    test('an evicted song stays in the library, it is just not here', () async {
      downloaded('gone', sizeBytes: 10 * megabyte, lastPlayed: DateTime(2020));
      library.reload();
      storage.budget = 1;

      await storage.apply(storage.planEviction());
      library.reload();

      final track = library.trackById('gone');
      expect(track, isNotNull, reason: 'the song is still in the library');
      expect(track!.syncState, SyncState.remote);
      expect(track.localPath, isNull);
    });
  });

  test('audio with no row behind it is found and reclaimed', () async {
    downloaded('real', sizeBytes: 4 * megabyte);
    File(paths.audioFile('orphan', 'm4a'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(3 * megabyte, 0));
    library.reload();

    final freed = await storage.removeStrandedFiles();

    expect(freed, 3 * megabyte);
    expect(File(paths.audioFile('orphan', 'm4a')).existsSync(), isFalse);
    expect(File(paths.audioFile('real', 'm4a')).existsSync(), isTrue);
  });

  group('noticing a quality change', () {
    test('a converted download is flagged when the setting moves', () {
      downloaded('a', sizeBytes: 5 * megabyte, profile: 'balanced');
      library.reload();

      final stale = SyncEngine.tracksAtOtherQuality(
        library.tracks,
        SyncProfile.high,
      );
      expect(stale.map((t) => t.id), ['a']);
    });

    test('and not when the new setting would produce the same file', () {
      // An MP3 fetched under "Original files", with the setting now on
      // "High" — which leaves lossy files alone. Same bytes either way, so
      // offering to fetch it again is offering to do nothing slowly.
      final track = Track(
        id: 'mp3',
        hash: 'h',
        title: 'Song',
        artist: 'A',
        albumArtist: 'A',
        album: 'Album',
        duration: const Duration(minutes: 4),
        format: 'mp3',
        fileSize: 9 * megabyte,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        localPath: p.join(paths.audioDir.path, 'mp3.mp3'),
        syncState: SyncState.downloaded,
        spec: const AudioSpec(codec: AudioCodec.mp3, bitrate: 320000),
        localProfile: 'original',
        localSize: 9 * megabyte,
      );
      db.upsertTrack(track);
      library.reload();

      expect(
        SyncEngine.tracksAtOtherQuality(library.tracks, SyncProfile.high),
        isEmpty,
      );
    });

    test('nothing is flagged when the setting has not moved', () {
      downloaded('a', sizeBytes: 5 * megabyte, profile: 'balanced');
      library.reload();

      expect(
        SyncEngine.tracksAtOtherQuality(library.tracks, SyncProfile.balanced),
        isEmpty,
      );
    });
  });
}
