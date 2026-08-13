/// A transfer that was interrupted rather than finished.
///
/// A sync of a real library is not a thing that completes in one sitting. Seven
/// hundred songs over Wi-Fi is tens of minutes, and in tens of minutes a phone
/// gets locked, put in a pocket, switched to another app, or has the app killed
/// outright by iOS to reclaim memory. Without a record of what was in progress,
/// every one of those events means the next launch starts a *new* run: the
/// counter goes back to zero and the app appears to have thrown away work it
/// actually still has.
///
/// So the queue is written down after every song. What is stored is only the
/// order of what is left — the audio already on disk is recorded in the track
/// table as it lands, and is what makes resuming cheap: nothing is fetched
/// twice, and the count carries on from where it stopped.
library;

import 'dart:convert';

import '../../core/database/app_database.dart';

/// The state of an unfinished sync, as it survives an app launch.
class SyncRun {
  const SyncRun({
    required this.pending,
    required this.total,
    required this.completed,
    required this.profileId,
    this.failures = 0,
  });

  /// Track ids still to fetch, in the order they will be fetched.
  final List<String> pending;

  /// How many songs the run set out to transfer. Kept so the progress bar
  /// measures the whole job rather than restarting its scale at each resume.
  final int total;

  /// How many have landed so far.
  final int completed;

  /// The quality the run started at. A profile changed mid-run makes the
  /// partial files on disk describe something else, so resuming checks this.
  final String profileId;

  /// How many songs failed during the run so far.
  final int failures;

  bool get isEmpty => pending.isEmpty;

  /// How many are left, which is the number worth showing someone.
  int get remaining => pending.length;

  Map<String, Object?> toJson() => {
        'pending': pending,
        'total': total,
        'completed': completed,
        'profile': profileId,
        'failures': failures,
      };

  static SyncRun? fromJson(Map<String, Object?> json) {
    final raw = json['pending'];
    if (raw is! List) return null;
    final pending = [
      for (final entry in raw)
        if (entry is String && entry.isNotEmpty) entry,
    ];
    if (pending.isEmpty) return null;

    return SyncRun(
      pending: pending,
      total: (json['total'] as num?)?.toInt() ?? pending.length,
      completed: (json['completed'] as num?)?.toInt() ?? 0,
      profileId: (json['profile'] as String?) ?? 'original',
      failures: (json['failures'] as num?)?.toInt() ?? 0,
    );
  }

  // ------------------------------------------------------------- persistence

  /// Reads the interrupted run, or null when the last one finished.
  ///
  /// A stored run that cannot be parsed is discarded rather than thrown: the
  /// worst case for a bad record is that one sync starts over, and that is a
  /// far better outcome than a phone that cannot get past its own start-up.
  static SyncRun? load(AppDatabase db) {
    final raw = db.getSetting(SettingKeys.pendingSyncRun);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      return fromJson(decoded);
    } catch (_) {
      db.deleteSetting(SettingKeys.pendingSyncRun);
      return null;
    }
  }

  void save(AppDatabase db) {
    if (isEmpty) {
      clear(db);
      return;
    }
    db.setSetting(SettingKeys.pendingSyncRun, jsonEncode(toJson()));
  }

  static void clear(AppDatabase db) =>
      db.deleteSetting(SettingKeys.pendingSyncRun);
}
