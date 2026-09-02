import '../../core/models/track.dart';

/// What a selection would actually do, worked out before anything is sent.
///
/// [newTracks] and [alreadyPresentTracks] are the whole of [tracks], split by
/// whether the provider's own dedup hashes already cover them — the numbers
/// the configure stage shows so "upload anyway" is an informed choice rather
/// than a guess.
class LibraryPushPlan {
  const LibraryPushPlan({
    required this.tracks,
    required this.newTracks,
    required this.alreadyPresentTracks,
    required this.totalBytes,
  });

  /// The full selection, in the order it was made.
  final List<Track> tracks;

  /// Tracks the provider has no record of.
  final List<Track> newTracks;

  /// Tracks whose content hash matched something
  /// `SwayveLibraryPushProvider.knownUploadHashes` already returned.
  final List<Track> alreadyPresentTracks;

  /// What the whole selection weighs, for the configure screen's size line.
  final int totalBytes;

  bool get isEmpty => tracks.isEmpty;
}

/// Live state of a push, for the working screen to draw.
///
/// Byte-weighted across *completed* files only, matching
/// `IntakeProgress.fraction`'s reasoning: a library is small tracks next to
/// large ones, and a file counter would race through the small ones and then
/// appear to stall. There is no equivalent for the file in flight —
/// `SwayveHttpClient` is buffered rather than streamed, so a provider can
/// never report how far into one upload it has got, and this deliberately
/// does not invent a fraction to fill that gap. [currentName] is shown on its
/// own, with no bar under it, while a file is mid-upload.
class LibraryPushProgress {
  const LibraryPushProgress({
    required this.startedAt,
    required this.totalFiles,
    required this.totalBytes,
    required this.doneFiles,
    required this.doneBytes,
    required this.uploadedFiles,
    required this.alreadyPresentFiles,
    required this.failedFiles,
    this.currentName,
  });

  final DateTime startedAt;

  final int totalFiles;
  final int totalBytes;

  /// Files settled so far, whatever became of them.
  final int doneFiles;
  final int doneBytes;

  final int uploadedFiles;
  final int alreadyPresentFiles;
  final int failedFiles;

  /// The track being sent right now, or null between files.
  final String? currentName;

  double? get fraction =>
      totalBytes == 0 ? null : (doneBytes / totalBytes).clamp(0.0, 1.0);
}

/// One track that could not be pushed, and why.
///
/// [reason] is written to be read out loud, the same convention
/// `PhoneImportSkip.reason` follows; [detail] is the underlying failure, kept
/// for diagnostics and never shown.
class LibraryPushFailure {
  const LibraryPushFailure({
    required this.name,
    required this.reason,
    this.detail,
  });

  final String name;
  final String reason;
  final String? detail;

  @override
  String toString() => '$name — $reason${detail == null ? '' : ' ($detail)'}';
}

/// What a push run did.
class LibraryPushResult {
  const LibraryPushResult({
    required this.uploaded,
    required this.alreadyPresent,
    required this.failed,
    required this.stopped,
  });

  /// Tracks the provider accepted as new.
  final int uploaded;

  /// Tracks the provider's service already had, so nothing new was sent.
  final int alreadyPresent;

  /// Everything that failed, in the order it failed.
  final List<LibraryPushFailure> failed;

  /// Whether somebody stopped this part way through. Everything already sent
  /// stayed sent — there is no undo for a push, any more than there is one
  /// for a download.
  final bool stopped;

  bool get pushedNothing => uploaded == 0;
}
