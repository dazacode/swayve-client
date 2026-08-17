import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/audio/sync_profile.dart';
import '../../core/database/app_database.dart';
import '../../core/models/sync_status.dart';
import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/cancellation.dart';
import '../../core/utils/file_hash.dart';
import '../connection/library_client.dart';
import 'like_outbox.dart';
import 'sync_run.dart';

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

  /// Shared with every request a run makes, so stopping reaches the transfer
  /// itself rather than waiting for it to end on its own.
  final _cancel = CancelSignal();

  bool get isCancelled => _cancel.isCancelled;

  /// Stops the run as soon as the current transfer can be torn down.
  ///
  /// What has already arrived stays on disk. The next run picks the file up
  /// from that byte, which is the difference between stopping a sync and
  /// throwing away however much of a song had come over.
  void cancel() => _cancel.cancel();

  /// Arms the signal for a new run. Deliberately not done inside [download]:
  /// a stop pressed while the library was still being checked would otherwise
  /// be forgotten the moment the transfers began.
  void beginRun() => _cancel.reset();

  /// Pulls the computer's metadata, merges it into the local database and
  /// reports what still needs transferring.
  ///
  /// Metadata is always merged — even when nothing needs downloading — so the
  /// phone's library reflects retagged songs.
  /// [deviceId] names the computer this library came from, and is what makes a
  /// phone paired with more than one of them coherent. Every row merged here is
  /// stamped with it, and only rows carrying it are considered when working out
  /// what has been deleted — without that, refreshing from one computer would
  /// read the *other* computer's entire library as orphaned and offer to throw
  /// it away.
  ///
  /// Null means "this phone has one library and it is this one", which is what
  /// every caller did before there could be two. It keeps the old behaviour
  /// exactly: rows are stamped with nothing, orphans are anything the answer
  /// did not mention, and the library version is the single global one.
  Future<SyncPlan> refreshMetadata(
    LibraryClient client, {
    SyncProfile profile = SyncProfile.original,
    String? deviceId,
    bool pruneArtistProfiles = true,
  }) async {
    return mergeLibrary(
      await client.library(),
      artworkFrom: client,
      profile: profile,
      deviceId: deviceId,
      pruneArtistProfiles: pruneArtistProfiles,
    );
  }

  /// Merges an already-fetched [remote] library and reports what it means.
  ///
  /// Split out of [refreshMetadata] so the destructive half — deciding which
  /// of this phone's rows a computer has stopped advertising — can be run
  /// against a payload written by hand. That decision reads every row when a
  /// phone is paired with a single computer, and it now has to leave a second
  /// kind of library alone; proving it does should not require standing up a
  /// server.
  ///
  /// [artworkFrom] is the client the covers are fetched through, or null to
  /// skip that step and the artist profiles with it — which is what a test
  /// merging a hand-written payload wants, and what nothing in the app ever
  /// passes.
  Future<SyncPlan> mergeLibrary(
    RemoteLibrary remote, {
    LibraryClient? artworkFrom,
    SyncProfile profile = SyncProfile.original,
    String? deviceId,
    bool pruneArtistProfiles = true,
  }) async {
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

    // What this phone has hearted and not yet managed to tell the computer.
    // Read once, before the merge, because the merge is where the computer's
    // answer would otherwise overwrite it.
    final outbox = LikeOutbox.load(_db);

    final merged = <Track>[];
    final remoteIds = <String>{};
    final likes = <String, DateTime?>{};

    for (final entry in remote.tracks) {
      final incoming = entry.track;
      remoteIds.add(incoming.id);

      // The computer owns likes, so its answer is taken — except about the
      // songs this phone is still trying to correct it on, where the phone is
      // the one holding the newer fact.
      final likedAt = outbox.resolve(incoming.hash, incoming.likedAt);
      if (remote.keepsLikes) likes[incoming.hash] = likedAt;

      final held = downloadedByHash[incoming.hash];
      final existing = _db.trackById(incoming.id);

      merged.add(incoming.copyWith(
        likedAt: likedAt,
        clearLiked: likedAt == null,
        // Whose music this is. Stamped on every merge rather than only on the
        // first, so a song that moved from one paired computer to another
        // follows the machine that is actually advertising it now.
        originDeviceId: deviceId,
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

    // Written to the overlay separately, because `tracks` has no column for it
    // — which is the same thing that makes a like survive a rescan on the
    // computer. Skipped entirely against an older computer: it said nothing
    // about likes, and clearing this phone's hearts because a desktop is a
    // version behind would be the most destructive possible reading of
    // silence.
    if (remote.keepsLikes) _db.setLikes(likes);

    // Rows *this computer* no longer advertises. Their audio stays on the
    // phone — deleting a user's music without asking is not the app's call —
    // but the sync screen offers to free the space.
    //
    // Scoped to this device's own rows first. A phone paired with a laptop and
    // a desktop holds two libraries in one table, and every song belonging to
    // the machine that is not answering right now would otherwise look exactly
    // like a song that had been deleted from the one that is.
    //
    // Music from a plugin is never a candidate, whichever computer is talking.
    // The `deviceId == null` case above means "this phone has one library and
    // it is this one" — which was true before plugins put a second kind of
    // library in the same table, and would now have a phone paired with a
    // single computer treat every song YouTube Music ever supplied as a song
    // that computer had deleted. A computer is not in a position to have an
    // opinion about a plugin's catalogue.
    final orphaned = localTracks
        .where((t) => !t.isPluginTrack)
        .where((t) => deviceId == null || t.originDeviceId == deviceId)
        .where((t) => !remoteIds.contains(t.id))
        .where((t) => !remoteIds.contains(t.hash))
        .toList();

    _db.setIntSetting(
      deviceId == null
          ? SettingKeys.libraryVersion
          : SettingKeys.libraryVersionFor(deviceId),
      remote.version,
    );
    if (artworkFrom != null) {
      await _syncArtwork(artworkFrom, remote.tracks);
      await _syncArtistProfiles(artworkFrom, prune: pruneArtistProfiles);
    }
    _library.reload();

    // What this sync could go and fetch. Plugin music is left out for the same
    // reason it is left out of the orphan check above: it does not come from a
    // computer, so it cannot be part of a run that talks to one — and a plan
    // that counted it would tell somebody their library was 200 songs behind
    // and then fetch 180.
    final missing = _db
        .allTracks()
        .where((t) => !t.isPluginTrack)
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
      // Nothing a plugin supplied. A quality profile describes a conversion a
      // computer performs on a file it owns, and a service that hands over one
      // rendition has no other for this app to prefer — so a plugin download
      // is never "at the wrong quality", it is simply what there was. Counted,
      // it would put a plugin's whole downloaded catalogue behind an offer to
      // re-fetch it at a setting that means nothing to it.
      if (track.isPluginTrack) return false;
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
      if (_cancel.isCancelled) return;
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

      // Point every track in the album at the cached image — except a
      // plugin's own. `albumKey` is a grouping, not an identity: it falls
      // back to albumArtist+album whenever a plugin hands over no release
      // id, so a plugin single can land in the same bucket as an unrelated
      // computer album and quietly inherit its cover. A plugin's artwork is
      // its service's to publish, not this sync's to decide — and unlike the
      // rest of what this method writes, which lands in the artwork cache or
      // an overlay, `updateArtworkPath` rewrites the `tracks` row itself, so
      // getting this one wrong is not something a later correction undoes.
      for (final track in _db.allTracks()) {
        if (track.isPluginTrack) continue;
        if (track.albumKey == entry.key && track.artworkPath != target.path) {
          _db.updateArtworkPath(track.id, target.path);
        }
      }
    }
  }

  /// Mirrors the computer's artist profiles, pictures included.
  ///
  /// Part of the metadata half of a sync rather than the transfer half: it is
  /// a few kilobytes of text plus a handful of small images, it costs nothing
  /// next to one song, and it means a phone that never downloads any audio
  /// still knows who the artists are.
  ///
  /// The phone is a reader here, never an author. Whatever the computer says
  /// is what the phone holds, including the removal of a profile that was
  /// reverted over there — with one exception: the image path names a file on
  /// *this* device, which the computer has no way of knowing.
  ///
  /// [prune] is false when this phone is paired with more than one computer.
  /// Artist details are keyed by artist and carry no notion of which machine
  /// they came from, so "the computer no longer has this profile" and "this
  /// computer has never heard of this artist" are the same answer — and acting
  /// on it would have each computer's sync delete the other's biographies. The
  /// cost of keeping them is a few kilobytes of text that may name an artist
  /// nobody has songs by any more, which nothing in the interface ever shows.
  Future<void> _syncArtistProfiles(
    LibraryClient client, {
    bool prune = true,
  }) async {
    if (_cancel.isCancelled) return;

    final List<RemoteArtistProfile> remote;
    try {
      remote = await client.artistProfiles();
    } on LibraryClientException {
      // An older computer with no such route, or one that answered badly.
      // Neither is worth failing a sync over; the phone simply keeps the
      // profiles it already had.
      return;
    }

    await _paths.artistImageDir.create(recursive: true);
    final seen = <String>{};

    for (final entry in remote) {
      if (_cancel.isCancelled) return;
      final key = entry.profile.key;
      if (key.isEmpty) continue;
      seen.add(key);

      // Named after the artist rather than after the bytes, unlike on the
      // computer: the phone is mirroring one picture per artist and has no
      // reason to keep two copies of anything, while a stable name means a
      // re-sync overwrites in place instead of littering the directory.
      final target = File(_paths.artistImageFile(cacheKeyFor(key)));
      String? imagePath;

      if (entry.hasImage) {
        if (!target.existsSync()) {
          final bytes = await client.artistImage(entry.imageKey);
          if (bytes != null && bytes.isNotEmpty) {
            try {
              await target.writeAsBytes(bytes, flush: true);
            } catch (_) {
              // A picture is optional; never block a sync on one.
            }
          }
        }
        if (target.existsSync()) imagePath = target.path;
      } else if (target.existsSync()) {
        // The picture was removed on the computer. The cached copy goes too,
        // or the phone would keep showing a photograph nobody chose any more.
        await _safeDelete(target);
      }

      _db.saveArtistProfile(entry.profile.copyWith(
        imagePath: imagePath,
        clearImage: imagePath == null,
      ));
    }

    // Profiles the computer no longer has. Unlike downloaded audio, there is
    // nothing here worth keeping against the owner's wishes — the text came
    // from the computer in the first place, and it has been reverted there.
    if (!prune) return;
    final stale = _db
        .allArtistProfiles()
        .keys
        .where((key) => !seen.contains(key))
        .toList();
    if (stale.isNotEmpty) _db.deleteArtistProfiles(stale);
  }

  /// Transfers [tracks], verifying each file before it counts as downloaded.
  ///
  /// Reports progress through [onStatus] after every meaningful change so the
  /// UI can show "12 of 36" plus the current song.
  ///
  /// [completedBefore] and [runTotal] are what make a resumed sync read as one
  /// job rather than a series of fresh starts: a run of 700 songs that stopped
  /// at 431 comes back as "431 of 700", not as a new run of 269.
  Future<SyncStatus> download({
    required LibraryClient client,
    required List<Track> tracks,
    required void Function(SyncStatus status) onStatus,
    SyncProfile profile = SyncProfile.original,
    int completedBefore = 0,
    int failuresBefore = 0,
    int? runTotal,
    List<String> tail = const [],
  }) async {
    final total = runTotal ?? (completedBefore + tracks.length + tail.length);

    var status = SyncStatus(
      phase: SyncPhase.downloading,
      total: total,
      completed: completedBefore,
      failures: failuresBefore,
    );
    onStatus(status);

    await _paths.tempDir.create(recursive: true);
    var failures = failuresBefore;
    var completed = completedBefore;
    String? lastError;

    /// Writes down what is left, so a launch after this moment continues the
    /// run instead of beginning another one. Saved from [from] inclusive: the
    /// song being transferred right now is not finished, and its partial file
    /// is on disk waiting to be resumed.
    void remember(int from) {
      SyncRun(
        pending: [
          for (var i = from; i < tracks.length; i++) tracks[i].id,
          // Songs this pass is not going to fetch because they live on a
          // different computer, which the controller will visit after this
          // one. They belong in the queue on disk from the first byte: a phone
          // closed half way through a two-computer sync has to come back
          // knowing about both halves, not just the one it happened to be on.
          ...tail,
        ],
        total: total,
        completed: completed,
        profileId: profile.id,
        failures: failures,
      ).save(_db);
    }

    remember(0);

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
      cancel: _cancel,
    );

    for (var index = 0; index < tracks.length; index++) {
      final track = tracks[index];
      if (_cancel.isCancelled) {
        lookahead.stop();
        remember(index);
        status = status.copyWith(
          phase: SyncPhase.idle,
          clearCurrent: true,
          completed: completed,
          failures: failures,
          message: _stoppedMessage(tracks.length - index + tail.length),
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
          cancel: _cancel,
          onProgress: (received, fileTotal) {
            if (fileTotal <= 0) return;
            final fraction = (received / fileTotal).clamp(0.0, 1.0);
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
      } on SyncCancelledException {
        lookahead.stop();
        // Not a failure, and not a download that has to begin again. The row
        // goes back to "not here yet" and the partial file stays exactly where
        // it is, so continuing later costs the rest of one song rather than the
        // whole of it.
        _db.updateSyncState(track.id, SyncState.remote);
        remember(index);
        _library.reload();
        status = status.copyWith(
          phase: SyncPhase.idle,
          completed: completed,
          failures: failures,
          clearCurrent: true,
          message: _stoppedMessage(tracks.length - index + tail.length),
        );
        onStatus(status);
        return status;
      } on LibraryClientException catch (error) {
        failures++;
        lastError = error.userMessage;
        _db.updateSyncState(track.id, SyncState.failed, clearLocalPath: true);

        // A dropped connection or a dead pairing won't fix itself mid-run.
        if (error.kind == ClientErrorKind.unreachable ||
            error.kind == ClientErrorKind.unauthorized ||
            error.kind == ClientErrorKind.storageFull) {
          lookahead.stop();
          // The rest of the queue is kept. A computer that went to sleep
          // half-way through is the ordinary case, and the run should carry on
          // when it wakes rather than be worked out from scratch.
          remember(index);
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

      // After the song, not before it: what is written down has to match what
      // is on disk, or a launch after a crash would skip a file it never got.
      remember(index + 1);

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
    // Only when this pass was the last one. A run spanning two computers calls
    // this once per computer, and clearing the queue after the first would
    // throw away everything still owed by the second — the exact failure the
    // queue exists to prevent.
    if (tail.isEmpty) {
      SyncRun.clear(_db);
    } else {
      remember(tracks.length);
    }
    _library.reload();

    status = SyncStatus(
      // A pass that has a tail behind it has not finished the run, whatever it
      // did with its own share of it. Saying "done" here would put a finished
      // Lock Screen card up half way through.
      phase: failures > 0 && completed == 0
          ? SyncPhase.failed
          : tail.isEmpty
              ? SyncPhase.done
              : SyncPhase.downloading,
      completed: completed,
      total: total,
      failures: failures,
      message: failures == 0
          ? null
          : '$failures ${failures == 1 ? 'song' : 'songs'} could not be '
              'transferred. ${lastError ?? ''}'.trim(),
    );
    onStatus(status);
    return status;
  }

  /// What a stopped run says for itself.
  ///
  /// It names what is left rather than only that it stopped, because the next
  /// question anyone has is whether the songs already transferred are still
  /// there. They are, and the number left is the proof.
  static String _stoppedMessage(int remaining) {
    if (remaining <= 0) return 'Sync stopped.';
    return 'Sync stopped. $remaining ${remaining == 1 ? 'song is' : 'songs are'} '
        'still to come — it picks up where it left off.';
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
    required CancelSignal cancel,
  })  : _client = client,
        _profile = profile,
        _tracks = tracks,
        _cancel = cancel;

  final LibraryClient _client;
  final SyncProfile _profile;
  final List<Track> _tracks;
  final CancelSignal _cancel;

  static const _depth = 4;

  final Map<int, Future<RemoteVariant?>> _pending = {};
  bool _stopped = false;

  /// Makes sure the next few tracks after [index] are being prepared.
  void advance(int index) {
    if (_stopped || _cancel.isCancelled || !_profile.convertsAnything) return;
    for (var i = index; i < index + _depth && i < _tracks.length; i++) {
      _pending.putIfAbsent(
        i,
        () => _client
            .variant(trackId: _tracks[i].id, profile: _profile, cancel: _cancel)
            // A failure here is not this request's problem to report. The
            // transfer that follows will hit the same wall and say so properly.
            .catchError((Object _) => null),
      );
    }
  }

  /// The answer for [index], waiting for it if it is still in flight.
  ///
  /// This wait is where a stopped sync used to sit for several seconds looking
  /// as though the button had done nothing: the computer answers only once it
  /// has finished encoding the song, and nothing about that is interruptible
  /// from here without the signal.
  Future<RemoteVariant?> take(int index) async {
    if (_stopped || !_profile.convertsAnything) return null;
    if (_cancel.isCancelled) throw const SyncCancelledException();

    final pending = _pending.remove(index);
    if (pending != null) return pending;
    return _client.variant(
      trackId: _tracks[index].id,
      profile: _profile,
      cancel: _cancel,
    );
  }

  void stop() {
    _stopped = true;
    _pending.clear();
  }
}
