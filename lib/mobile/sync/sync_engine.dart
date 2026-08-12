import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/audio/sync_profile.dart';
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
  Future<SyncPlan> refreshMetadata(
    LibraryClient client, {
    SyncProfile profile = SyncProfile.original,
  }) async {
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
        // And what that copy actually is. The incoming row describes the file
        // on the computer; without this, re-reading the library would every
        // time overwrite a converted phone copy with the source's numbers and
        // the storage screen would start counting FLAC it does not hold.
        localSpec: held?.localSpec,
        localProfile: held?.localProfile,
        localSize: held?.localSize,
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
      otherQuality: tracksAtOtherQuality(_db.allTracks(), profile),
    );
  }

  /// Downloaded tracks whose stored copy came from a different profile.
  ///
  /// A profile that would have left a file alone anyway doesn't count as a
  /// mismatch: an MP3 fetched under "Original" and an MP3 that "Balanced"
  /// declines to touch are the same bytes, and offering to re-download them
  /// would be offering to do nothing slowly.
  static List<Track> tracksAtOtherQuality(
    Iterable<Track> tracks,
    SyncProfile profile,
  ) {
    return tracks.where((track) {
      if (track.syncState != SyncState.downloaded) return false;
      final stored = SyncProfile.fromId(
        track.localProfile ?? SyncProfile.original.id,
      );
      if (stored.id == profile.id) return false;
      // What each profile would do with this source. Same answer, same file.
      return stored.deliveredSpec(track.spec) != profile.deliveredSpec(track.spec);
    }).toList();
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
    SyncProfile profile = SyncProfile.original,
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

    // Converting is far slower than transferring: several seconds of encoding
    // for a file that crosses a LAN in under one. Asking about the songs
    // further down the list while the current one comes over keeps the
    // computer's encoders busy, so the two costs overlap instead of adding up.
    // Nothing here depends on the answers arriving — a lookahead that fails is
    // simply asked again when its turn comes.
    final lookahead = _VariantLookahead(
      client: client,
      profile: profile,
      tracks: tracks,
    );

    for (var index = 0; index < tracks.length; index++) {
      final track = tracks[index];
      if (_cancelled) {
        lookahead.stop();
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

      try {
        lookahead.advance(index);
        final variant = await lookahead.take(index);

        // What is coming, and how it must be checked. Without an answer the
        // computer is sending the file as it stands, so the track's own hash
        // is the right one — which is also exactly what a computer too old to
        // know about quality profiles does.
        final expectedHash = variant?.hash ?? track.hash;
        final expectedSize = variant?.size ?? track.fileSize;
        final format = variant?.format ?? track.format;
        final appliedProfile = variant?.profileId ?? SyncProfile.original.id;

        // The partial is named for the quality as well as the track. Changing
        // the setting mid-sync would otherwise append the new file's bytes to
        // the old file's start, and the only sign would be a checksum failure
        // on a download that looked fine.
        final partial = File(
          p.join(_paths.tempDir.path, '${track.id}.$appliedProfile.part'),
        );

        final outcome = await client.downloadAudio(
          trackId: track.id,
          target: partial,
          expectedSize: expectedSize,
          profile: profile,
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

        // The response's own header wins over what was promised earlier. They
        // agree in every ordinary case; when they don't, the bytes that just
        // arrived are the ones being checked.
        final checkAgainst = outcome.variantHash ?? expectedHash;

        final actualHash = await hashFile(partial);
        if (actualHash != checkAgainst) {
          await _safeDelete(partial);
          throw LibraryClientException(
            ClientErrorKind.corrupt,
            'Checksum mismatch for "${track.title}".',
          );
        }

        final storedSize = await partial.length();
        final destination = File(_paths.audioFile(track.id, format));
        if (destination.existsSync()) await _safeDelete(destination);
        await partial.rename(destination.path);

        // Older copies of the same song under a different quality are now
        // dead weight; the row can only point at one file.
        await _removeOtherFormats(track.id, keep: destination.path);

        _db.recordDownload(
          track.id,
          localPath: destination.path,
          spec: variant?.spec ?? track.spec,
          profileId: outcome.variantProfile ?? appliedProfile,
          size: storedSize,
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
          lookahead.stop();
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

  /// Deletes any other stored file for [trackId], whatever its extension.
  ///
  /// Downloading the same song at a new quality writes `<id>.m4a` beside the
  /// `<id>.flac` that was there before. Only one of them is ever played, and
  /// the one that isn't would sit on the phone forever — precisely the space
  /// this whole feature exists to reclaim.
  Future<void> _removeOtherFormats(String trackId, {required String keep}) async {
    final dir = _paths.audioDir;
    if (!dir.existsSync()) return;
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (entity.path == keep) continue;
        if (p.basenameWithoutExtension(entity.path) != trackId) continue;
        await _safeDelete(entity);
      }
    } catch (_) {
      // Housekeeping. A failure here wastes space, never correctness.
    }
  }

  Future<void> _safeDelete(File file) async {
    try {
      await file.delete();
    } catch (_) {
      // Best effort — a locked file will be overwritten on the next attempt.
    }
  }
}

/// Asks the computer about songs before their turn comes.
///
/// A converted file has to be encoded before it can be sent, and encoding is
/// what a sync actually spends its time on. Running a few of those requests
/// ahead of the transfer means the computer is producing song forty-two while
/// the phone is still receiving song forty.
///
/// Deliberately small: this is a phone talking to a desktop over a home
/// network, and thirty simultaneous encodes would make that desktop unpleasant
/// to use for as long as the sync lasted.
class _VariantLookahead {
  _VariantLookahead({
    required LibraryClient client,
    required SyncProfile profile,
    required List<Track> tracks,
  })  : _client = client,
        _profile = profile,
        _tracks = tracks;

  final LibraryClient _client;
  final SyncProfile _profile;
  final List<Track> _tracks;

  static const _depth = 4;

  final Map<int, Future<RemoteVariant?>> _pending = {};
  bool _stopped = false;

  /// Makes sure the next few tracks after [index] are being prepared.
  void advance(int index) {
    if (_stopped || !_profile.convertsAnything) return;
    for (var i = index; i < index + _depth && i < _tracks.length; i++) {
      _pending.putIfAbsent(
        i,
        () => _client
            .variant(trackId: _tracks[i].id, profile: _profile)
            // A failure here is not this request's problem to report. The
            // transfer that follows will hit the same wall and say so properly.
            .catchError((Object _) => null),
      );
    }
  }

  /// The answer for [index], waiting for it if it is still in flight.
  Future<RemoteVariant?> take(int index) async {
    if (_stopped || !_profile.convertsAnything) return null;
    final pending = _pending.remove(index);
    if (pending != null) return pending;
    try {
      return await _client.variant(
        trackId: _tracks[index].id,
        profile: _profile,
      );
    } catch (_) {
      return null;
    }
  }

  void stop() {
    _stopped = true;
    _pending.clear();
  }
}
