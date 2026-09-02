import 'track.dart';

/// High-level connection state between the phone and its paired computer.
///
/// Named `LinkState` rather than `ConnectionState` to avoid colliding with
/// Flutter's own `ConnectionState` from `AsyncSnapshot`.
enum LinkState {
  /// No computer paired yet.
  unpaired,

  /// Paired but the computer can't be reached (asleep, off, different network).
  offline,

  /// Looking for the computer on the local network.
  searching,

  /// Reachable, but one of the two apps is too old to work with the other.
  /// Downloaded music still plays; only syncing is blocked.
  incompatible,

  /// Reachable and authenticated.
  connected,
}

/// What a sync run is currently doing.
enum SyncPhase { idle, checking, downloading, done, failed }

/// A snapshot of an in-flight or finished sync, rendered by the UI.
class SyncStatus {
  const SyncStatus({
    this.phase = SyncPhase.idle,
    this.completed = 0,
    this.total = 0,
    this.currentTitle,
    this.currentArtist,
    this.currentFileProgress,
    this.message,
    this.failures = 0,
  });

  final SyncPhase phase;
  final int completed;
  final int total;
  final String? currentTitle;
  final String? currentArtist;

  /// 0..1 progress of the file currently transferring, when the size is known.
  final double? currentFileProgress;

  final String? message;
  final int failures;

  bool get isRunning =>
      phase == SyncPhase.checking || phase == SyncPhase.downloading;

  /// Overall progress across the whole run, including the partial file.
  double? get progress {
    if (total == 0) return null;
    final partial = currentFileProgress ?? 0;
    return ((completed + partial) / total).clamp(0.0, 1.0);
  }

  SyncStatus copyWith({
    SyncPhase? phase,
    int? completed,
    int? total,
    String? currentTitle,
    String? currentArtist,
    double? currentFileProgress,
    String? message,
    int? failures,
    bool clearCurrent = false,
    bool clearMessage = false,
  }) {
    return SyncStatus(
      phase: phase ?? this.phase,
      completed: completed ?? this.completed,
      total: total ?? this.total,
      currentTitle: clearCurrent ? null : (currentTitle ?? this.currentTitle),
      currentArtist: clearCurrent
          ? null
          : (currentArtist ?? this.currentArtist),
      currentFileProgress: clearCurrent
          ? null
          : (currentFileProgress ?? this.currentFileProgress),
      message: clearMessage ? null : (message ?? this.message),
      failures: failures ?? this.failures,
    );
  }
}

/// The difference between the computer's library and this phone's copy.
class SyncPlan {
  const SyncPlan({
    required this.missing,
    required this.orphaned,
    required this.libraryVersion,
    this.otherQuality = const [],
  });

  /// Tracks the computer has that this phone hasn't downloaded yet.
  final List<Track> missing;

  /// Tracks stored on the phone that no longer exist on the computer.
  final List<Track> orphaned;

  /// Tracks that are downloaded, but were fetched at a different quality than
  /// the one now chosen.
  ///
  /// Never counted as missing. Changing the setting must not silently start a
  /// thousand-song re-download, and the copies already here play perfectly —
  /// so this is an offer the sync screen makes, not work it schedules.
  final List<Track> otherQuality;

  final int libraryVersion;

  bool get isEmpty => missing.isEmpty && orphaned.isEmpty;

  /// Rough size of what still has to come over, from the computer's own file
  /// sizes. An over-estimate whenever a profile will shrink them on the way.
  int get missingBytes =>
      missing.fold(0, (total, track) => total + track.fileSize);
}
