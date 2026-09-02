import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../core/models/track.dart';
import '../../core/utils/file_hash.dart';
// Reused rather than reimplemented — the same mapping the WebDAV and sync
// servers already use to tell a client what a track is. Nothing about it is
// desktop-specific; see `PhoneImportService`'s own cross-layer import for the
// same argument made at greater length.
import '../../desktop/server/ranged_file_response.dart' show audioContentType;

import 'library_push_progress.dart';

/// Something went wrong that the caller has to be told about rather than
/// recover from — a push already running. One track failing to upload is not
/// this: that is recorded per-track and reported at the end, the same
/// distinction `IntakeException` draws.
class LibraryPushException implements Exception {
  const LibraryPushException(this.message);
  final String message;

  @override
  String toString() => 'LibraryPushException: $message';
}

/// The host's end of the SDK's cancellation contract, for a push run.
///
/// The same three lines as every other production implementation of this in
/// the app — see `plugin_catalog.dart`'s `_Deadline` — kept local rather than
/// shared because the contract is small enough that a shared class would cost
/// more to find and import than to write again.
class _PushCancellation implements SwayveCancellationToken {
  final Completer<void> _completer = Completer<void>();

  @override
  bool get isCancelled => _completer.isCompleted;

  @override
  Future<void> get whenCancelled => _completer.future;

  @override
  void throwIfCancelled() {
    if (isCancelled) throw const SwayvePluginCancelledException();
  }

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// Pushes a chosen set of local tracks up to a plugin's `personal_library_push`
/// provider, one track at a time.
///
/// Modeled on `IntakeService`: a `ChangeNotifier` a screen can watch for live
/// progress, a `plan` step that measures what a selection would actually do
/// before anything is sent, and a `start` that runs the transfer and keeps
/// going past a single track's failure. What it does not carry is
/// `IntakeService`'s journal — a push has nothing to resume after a crash the
/// way a multi-thousand-file intake does, and every track it sends either
/// lands on the provider's own service or does not; there is no local state a
/// dead run could leave half-written.
///
/// The host owns the whole loop because no plugin can read the device
/// filesystem — see `SwayveLibraryPushProvider`'s own doc comment — so this is
/// the one piece of code in the app that reads a track's bytes off disk and
/// hands them to a plugin rather than to the player.
class LibraryPushService extends ChangeNotifier {
  bool _running = false;
  bool _disposed = false;

  DateTime _startedAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _totalFiles = 0;
  int _totalBytes = 0;
  int _doneFiles = 0;
  int _doneBytes = 0;
  int _uploadedFiles = 0;
  int _alreadyPresentFiles = 0;
  int _failedFiles = 0;
  String? _currentName;

  final List<LibraryPushFailure> _failures = [];

  _PushCancellation? _cancellation;

  bool get isRunning => _running;

  LibraryPushProgress? get progress {
    if (!_running) return null;
    return LibraryPushProgress(
      startedAt: _startedAt,
      totalFiles: _totalFiles,
      totalBytes: _totalBytes,
      doneFiles: _doneFiles,
      doneBytes: _doneBytes,
      uploadedFiles: _uploadedFiles,
      alreadyPresentFiles: _alreadyPresentFiles,
      failedFiles: _failedFiles,
      currentName: _currentName,
    );
  }

  // ------------------------------------------------------------------- plan

  /// Measures what pushing [tracks] would actually do: fetches the
  /// provider's own dedup hashes (when it has any — see
  /// `SwayveLibraryPushProvider.dedupAlgorithm`) and buckets the selection by
  /// them.
  ///
  /// Every track with a readable local file is hashed, streamed off disk
  /// rather than held in memory — the same care `IntakeService` takes and for
  /// the same reason: this runs before anybody has agreed to send a single
  /// byte anywhere, and it may be run again after a selection changes.
  Future<LibraryPushPlan> plan(
    List<Track> tracks, {
    required SwayveLibraryPushProvider provider,
  }) async {
    final algorithm = provider.dedupAlgorithm;
    final known = algorithm == null
        ? const <String>{}
        : await provider.knownUploadHashes();

    final newTracks = <Track>[];
    final alreadyPresent = <Track>[];

    for (final track in tracks) {
      if (algorithm == null) {
        newTracks.add(track);
        continue;
      }
      final path = track.playablePath;
      if (path == null) {
        // Nothing to hash yet, so it cannot be shown to be a duplicate of
        // anything. It is still offered — `start` is what reports the file
        // as failed, with a sentence a person can act on.
        newTracks.add(track);
        continue;
      }
      String hash;
      try {
        hash = await hashFileMd5(File(path));
      } catch (_) {
        newTracks.add(track);
        continue;
      }
      (known.contains(hash) ? alreadyPresent : newTracks).add(track);
    }

    return LibraryPushPlan(
      tracks: tracks,
      newTracks: newTracks,
      alreadyPresentTracks: alreadyPresent,
      totalBytes: tracks.fold(0, (total, track) => total + track.heldSize),
    );
  }

  // -------------------------------------------------------------- the run

  /// Sends [tracks] to [provider], one at a time, and returns what happened.
  ///
  /// [uploadKnownDuplicatesAnyway] decides what happens to a track whose
  /// content hash already matched [provider]'s dedup list: skipped locally by
  /// default — costing no bandwidth for something the service already has —
  /// or sent regardless, deliberately not called "overwrite" anywhere in this
  /// app, because the upload protocol behind any given provider does not
  /// promise it replaces rather than duplicates.
  ///
  /// One track failing does not stop the run — the same decision
  /// `IntakeService` makes for the same reason: a selection of forty tracks is
  /// forty separate chances to fail, on a provider whose service and network
  /// this app does not control.
  Future<LibraryPushResult> start({
    required List<Track> tracks,
    required SwayveLibraryPushProvider provider,
    bool uploadKnownDuplicatesAnyway = false,
  }) async {
    if (_running) {
      throw const LibraryPushException('A push is already running.');
    }

    _running = true;
    _startedAt = DateTime.now();
    _totalFiles = tracks.length;
    _totalBytes = tracks.fold(0, (total, track) => total + track.heldSize);
    _doneFiles = 0;
    _doneBytes = 0;
    _uploadedFiles = 0;
    _alreadyPresentFiles = 0;
    _failedFiles = 0;
    _currentName = null;
    _failures.clear();
    final cancellation = _cancellation = _PushCancellation();
    _notify();

    final algorithm = provider.dedupAlgorithm;
    var known = const <String>{};
    if (algorithm != null) {
      try {
        known = await provider.knownUploadHashes(cancel: cancellation);
      } catch (_) {
        // A dedup check that cannot be reached is not a reason to refuse the
        // whole run — it only means every track is sent as if none of them
        // were already there, which is what a provider with no dedup concept
        // at all already means for `algorithm == null`.
      }
    }

    try {
      for (final track in tracks) {
        if (cancellation.isCancelled) break;

        _currentName = track.title;
        _notify();

        final bytes = track.heldSize;
        final path = track.playablePath;
        if (path == null) {
          _fail(
            track,
            bytes,
            reason: "Swayve doesn't have this song's file anymore.",
          );
          continue;
        }

        final Uint8List data;
        try {
          data = await File(path).readAsBytes();
        } catch (error) {
          _fail(
            track,
            bytes,
            reason: "Swayve couldn't read this file.",
            detail: error.toString(),
          );
          continue;
        }

        final contentHash = algorithm == null ? '' : _digest(data, algorithm);
        final knownDuplicate = algorithm != null && known.contains(contentHash);

        if (knownDuplicate && !uploadKnownDuplicatesAnyway) {
          _settle(bytes, outcome: SwayveUploadOutcome.alreadyPresent);
          continue;
        }

        final item = SwayveUploadItem(
          bytes: data,
          fileName: p.basename(path),
          mimeType: audioContentType(track.format),
          contentHash: contentHash,
          title: track.title,
          artist: track.artist,
          album: track.album.trim().isEmpty ? null : track.album,
          knownDuplicate: knownDuplicate,
        );

        final SwayveUploadResult result;
        try {
          result = await provider.uploadTrack(item, cancel: cancellation);
        } on SwayvePluginException catch (error) {
          _fail(
            track,
            bytes,
            reason: "Swayve couldn't send this song.",
            detail: error.message,
          );
          continue;
        } catch (error) {
          _fail(
            track,
            bytes,
            reason: "Swayve couldn't send this song.",
            detail: error.toString(),
          );
          continue;
        }

        if (result.outcome == SwayveUploadOutcome.failed) {
          _fail(
            track,
            bytes,
            reason: "The upload didn't go through.",
            detail: result.message,
          );
        } else {
          _settle(bytes, outcome: result.outcome);
        }
      }
    } finally {
      _running = false;
      _currentName = null;
      _cancellation = null;
      _notify();
    }

    return LibraryPushResult(
      uploaded: _uploadedFiles,
      alreadyPresent: _alreadyPresentFiles,
      failed: List.unmodifiable(_failures),
      stopped: cancellation.isCancelled,
    );
  }

  /// Stops after the track in flight. Nothing already sent is undone — there
  /// is nothing to undo, and a track a provider has already accepted staying
  /// accepted is the honest outcome of having sent it.
  void cancel() => _cancellation?.cancel();

  String _digest(Uint8List bytes, SwayveUploadHashAlgorithm algorithm) =>
      switch (algorithm) {
        SwayveUploadHashAlgorithm.md5 => md5.convert(bytes).toString(),
      };

  void _settle(int bytes, {required SwayveUploadOutcome outcome}) {
    switch (outcome) {
      case SwayveUploadOutcome.uploaded:
        _uploadedFiles++;
      case SwayveUploadOutcome.alreadyPresent:
        _alreadyPresentFiles++;
      case SwayveUploadOutcome.failed:
        _failedFiles++;
    }
    _doneFiles++;
    _doneBytes += bytes;
    _notify();
  }

  void _fail(Track track, int bytes, {required String reason, String? detail}) {
    _failedFiles++;
    _doneFiles++;
    _doneBytes += bytes;
    _failures.add(
      LibraryPushFailure(name: track.title, reason: reason, detail: detail),
    );
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
