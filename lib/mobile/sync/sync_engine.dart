import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/models/sync_status.dart';
import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/file_hash.dart';
import '../connection/library_client.dart';

/// Compares the computer's library with the phone's copy and transfers what's
/// missing.
///
/// Comparison is by content hash, not by filename or path, so renaming a file
/// on the computer never causes a re-download.
class SyncEngine {
  SyncEngine({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
  })  : _db = database,
        _library = library,
        _paths = paths;

  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;

  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// Pulls the computer's metadata, merges it into the local database and
  /// reports what still needs transferring.
  ///
  /// Metadata is always merged — even when nothing needs downloading — so the
  /// phone's library reflects retagged songs.
  Future<SyncPlan> refreshMetadata(LibraryClient client) async {
    final remote = await client.library();

    final localTracks = _db.allTracks();
    final downloadedByHash = <String, Track>{};
    for (final track in localTracks) {
      if (track.syncState == SyncState.downloaded && track.localPath != null) {
        if (File(track.localPath!).existsSync()) {
          downloadedByHash[track.hash] = track;
        } else {
          // The audio file vanished (restored backup, manual cleanup). Reset it
          // so sync offers it again instead of failing at playback time.
          _db.updateSyncState(track.id, SyncState.remote, clearLocalPath: true);
        }
      }
    }

    final merged = <Track>[];
    final remoteIds = <String>{};

    for (final entry in remote.tracks) {
      final incoming = entry.track;
      remoteIds.add(incoming.id);

      final held = downloadedByHash[incoming.hash];
      final existing = _db.trackById(incoming.id);

      merged.add(incoming.copyWith(
        // Keep whatever this device already has for the same audio.
        localPath: held?.localPath,
        syncState: held != null ? SyncState.downloaded : SyncState.remote,
        artworkPath: existing?.artworkPath ?? held?.artworkPath,
        dateAdded: existing?.dateAdded ?? incoming.dateAdded,
        lastPlayed: existing?.lastPlayed ?? held?.lastPlayed,
        playCount: existing?.playCount ?? held?.playCount ?? 0,
      ));
    }

    _db.upsertTracks(merged);

    // Rows the computer no longer advertises. Their audio stays on the phone —
    // deleting a user's music without asking is not the app's call — but the
    // sync screen offers to free the space.
    final orphaned = localTracks
        .where((t) => !remoteIds.contains(t.id))
        .where((t) => !remoteIds.contains(t.hash))
        .toList();

    _db.setIntSetting(SettingKeys.libraryVersion, remote.version);
    await _syncArtwork(client, remote.tracks);
    _library.reload();

    final missing = _db
        .allTracks()
        .where((t) => t.syncState != SyncState.downloaded)
        .toList()
      ..sort((a, b) {
        final byAlbum = a.albumKey.compareTo(b.albumKey);
        if (byAlbum != 0) return byAlbum;
        return (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
      });

    return SyncPlan(
      missing: missing,
      orphaned: orphaned,
      libraryVersion: remote.version,
    );
  }

  /// Downloads cover art once per album, not once per track.
  Future<void> _syncArtwork(
    LibraryClient client,
    List<RemoteTrack> remoteTracks,
  ) async {
    final wanted = <String, RemoteTrack>{};
    for (final entry in remoteTracks) {
      if (!entry.hasArtwork) continue;
      final key = entry.track.albumKey;
      wanted.putIfAbsent(key, () => entry);
    }

    for (final entry in wanted.entries) {
      if (_cancelled) return;
      final target = File(_paths.artworkFile(cacheKeyFor(entry.key)));

      if (!target.existsSync()) {
        final bytes = await client.artwork(entry.value.track.id);
        if (bytes == null || bytes.isEmpty) continue;
        try {
          await target.writeAsBytes(bytes, flush: true);
        } catch (_) {
          continue; // Artwork is optional; never block a sync on it.
        }
      }

      // Point every track in the album at the cached image.
      for (final track in _db.allTracks()) {
        if (track.albumKey == entry.key && track.artworkPath != target.path) {
          _db.updateArtworkPath(track.id, target.path);
        }
      }
    }
  }

  /// Transfers [tracks], verifying each file before it counts as downloaded.
  ///
  /// Reports progress through [onStatus] after every meaningful change so the
  /// UI can show "12 of 36" plus the current song.
  Future<SyncStatus> download({
    required LibraryClient client,
    required List<Track> tracks,
    required void Function(SyncStatus status) onStatus,
  }) async {
    _cancelled = false;

    var status = SyncStatus(
      phase: SyncPhase.downloading,
      total: tracks.length,
    );
    onStatus(status);

    await _paths.tempDir.create(recursive: true);
    var failures = 0;
    var completed = 0;
    String? lastError;

    for (final track in tracks) {
      if (_cancelled) {
        status = status.copyWith(
          phase: SyncPhase.idle,
          clearCurrent: true,
          message: 'Sync stopped.',
        );
        onStatus(status);
        return status;
      }

      status = status.copyWith(
        currentTitle: track.title,
        currentArtist: track.artist,
        currentFileProgress: 0,
      );
      onStatus(status);

      _db.updateSyncState(track.id, SyncState.downloading);

      final partial = File(p.join(_paths.tempDir.path, '${track.id}.part'));
      try {
        await client.downloadAudio(
          trackId: track.id,
          target: partial,
          expectedSize: track.fileSize,
          onProgress: (received, total) {
            if (total <= 0) return;
            final fraction = (received / total).clamp(0.0, 1.0);
            // Throttle: only publish on ~2% moves to avoid rebuilding the UI
            // for every network chunk.
            final previous = status.currentFileProgress ?? 0;
            if (fraction - previous >= 0.02 || fraction >= 1) {
              status = status.copyWith(currentFileProgress: fraction);
              onStatus(status);
            }
          },
        );

        final actualHash = await hashFile(partial);
        if (actualHash != track.hash) {
          await _safeDelete(partial);
          throw LibraryClientException(
            ClientErrorKind.corrupt,
            'Checksum mismatch for "${track.title}".',
          );
        }

        final destination = File(_paths.audioFile(track.id, track.format));
        if (destination.existsSync()) await _safeDelete(destination);
        await partial.rename(destination.path);

        _db.updateSyncState(
          track.id,
          SyncState.downloaded,
          localPath: destination.path,
        );
        completed++;
      } on LibraryClientException catch (error) {
        failures++;
        lastError = error.userMessage;
        _db.updateSyncState(track.id, SyncState.failed, clearLocalPath: true);

        // A dropped connection or a dead pairing won't fix itself mid-run.
        if (error.kind == ClientErrorKind.unreachable ||
            error.kind == ClientErrorKind.unauthorized ||
            error.kind == ClientErrorKind.storageFull) {
          _library.reload();
          status = status.copyWith(
            phase: SyncPhase.failed,
            completed: completed,
            failures: failures,
            message: error.userMessage,
            clearCurrent: true,
          );
          onStatus(status);
          return status;
        }
      } catch (error) {
        failures++;
        lastError = 'Could not save "${track.title}".';
        _db.updateSyncState(track.id, SyncState.failed, clearLocalPath: true);
      }

      status = status.copyWith(
        completed: completed,
        failures: failures,
        currentFileProgress: 0,
      );
      onStatus(status);

      if (completed % 5 == 0) _library.reload();
    }

    _db.setSetting(
      SettingKeys.lastSyncAt,
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    _library.reload();

    status = SyncStatus(
      phase: failures > 0 && completed == 0 ? SyncPhase.failed : SyncPhase.done,
      completed: completed,
      total: tracks.length,
      failures: failures,
      message: failures == 0
          ? null
          : '$failures ${failures == 1 ? 'song' : 'songs'} could not be '
              'transferred. ${lastError ?? ''}'.trim(),
    );
    onStatus(status);
    return status;
  }

  /// Deletes downloaded audio for tracks the computer no longer has.
  Future<int> removeDownloads(List<Track> tracks, {bool deleteRows = false}) async {
    var freed = 0;
    for (final track in tracks) {
      final path = track.localPath;
      if (path != null) {
        final file = File(path);
        if (file.existsSync()) {
          freed += file.lengthSync();
          await _safeDelete(file);
        }
      }
      if (deleteRows) {
        _db.deleteTracks([track.id]);
      } else {
        _db.updateSyncState(track.id, SyncState.remote, clearLocalPath: true);
      }
    }
    _library.reload();
    return freed;
  }

  Future<void> _safeDelete(File file) async {
    try {
      await file.delete();
    } catch (_) {
      // Best effort — a locked file will be overwritten on the next attempt.
    }
  }
}
