/// How much of the phone the music is allowed to have, and what goes first
/// when it wants more.
///
/// Compressing every song is only half of fitting a library onto a phone. The
/// other half is admitting that a library grows and a phone does not, which is
/// what Apple Music's "Optimize Storage" is for: it removes downloads you have
/// not listened to when space runs short, and keeps a floor of music that never
/// gets taken.
///
/// The shape here is deliberately the other way up from Apple's. Theirs is a
/// floor — "always keep at least 4 GB" — measured against free space on the
/// device, which means the same setting behaves differently on a full phone
/// than an empty one and nobody can predict when it will act. This is a
/// ceiling: music may use this much, and when it would exceed it, the songs
/// played longest ago are removed until it doesn't. One number, one meaning,
/// and a screen that can show exactly what will go before it goes.
library;

import 'dart:io';

import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';

/// A budget of null means no limit — download until the phone says stop.
typedef StorageBudget = int?;

/// What a clean-up would do, worked out before anything is deleted.
class EvictionPlan {
  const EvictionPlan({
    required this.tracks,
    required this.bytes,
    required this.usedBefore,
    required this.budget,
  });

  const EvictionPlan.nothing(this.usedBefore, this.budget)
      : tracks = const [],
        bytes = 0;

  /// In the order they would be removed: least recently played first.
  final List<Track> tracks;

  /// How much space removing them frees.
  final int bytes;

  final int usedBefore;
  final StorageBudget budget;

  bool get isEmpty => tracks.isEmpty;
  int get usedAfter => usedBefore - bytes;
}

/// Keeps the downloaded library inside a size the owner chose.
class StorageManager {
  StorageManager({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
  })  : _db = database,
        _library = library,
        _paths = paths;

  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;

  /// Sizes offered in settings. Deliberately round numbers rather than a
  /// slider: nobody has an opinion about 6.4 GB.
  static const budgetChoices = <int>[
    2 * 1024 * 1024 * 1024,
    4 * 1024 * 1024 * 1024,
    8 * 1024 * 1024 * 1024,
    16 * 1024 * 1024 * 1024,
    32 * 1024 * 1024 * 1024,
    64 * 1024 * 1024 * 1024,
  ];

  // ------------------------------------------------------------------ state

  /// The cap, or null when there isn't one.
  StorageBudget get budget {
    final raw = _db.getIntSetting(SettingKeys.storageBudgetBytes, fallback: 0);
    return raw <= 0 ? null : raw;
  }

  set budget(StorageBudget value) => _db.setIntSetting(
        SettingKeys.storageBudgetBytes,
        value == null || value <= 0 ? 0 : value,
      );

  /// Whether a sync may remove old downloads to make room for new ones.
  ///
  /// Off by default. Deleting someone's music to make space for other music is
  /// a reasonable thing to want and an unreasonable thing to assume.
  bool get autoFree => _db.getBoolSetting(SettingKeys.autoFreeSpace);

  set autoFree(bool value) =>
      _db.setBoolSetting(SettingKeys.autoFreeSpace, value);

  int get usedBytes => _library.storageUsedBytes;

  /// How much of the budget is left, or null when there is no budget.
  int? get remainingBytes {
    final cap = budget;
    if (cap == null) return null;
    final left = cap - usedBytes;
    return left < 0 ? 0 : left;
  }

  /// 0..1 against the budget, or null when there is no budget.
  double? get fractionUsed {
    final cap = budget;
    if (cap == null || cap <= 0) return null;
    return (usedBytes / cap).clamp(0.0, 1.0);
  }

  bool get isOverBudget {
    final cap = budget;
    return cap != null && usedBytes > cap;
  }

  // -------------------------------------------------------------- evicting

  /// Which downloads would go to get back under the budget, in order.
  ///
  /// [incomingBytes] is space about to be needed by a sync that hasn't run
  /// yet, so a plan can be made before the download rather than after the
  /// phone is already full.
  EvictionPlan planEviction({int incomingBytes = 0, Set<String> keep = const {}}) {
    final cap = budget;
    final used = usedBytes;
    if (cap == null) return EvictionPlan.nothing(used, null);

    final target = used + incomingBytes;
    if (target <= cap) return EvictionPlan.nothing(used, cap);

    final toFree = target - cap;
    final candidates = _evictionOrder(keep);

    final chosen = <Track>[];
    var freed = 0;
    for (final track in candidates) {
      if (freed >= toFree) break;
      final size = track.heldSize;
      if (size <= 0) continue;
      chosen.add(track);
      freed += size;
    }

    return EvictionPlan(
      tracks: chosen,
      bytes: freed,
      usedBefore: used,
      budget: cap,
    );
  }

  /// Downloaded tracks, least worth keeping first.
  ///
  /// Least recently played wins over least often played: a song heard fifty
  /// times two years ago is a song someone has moved on from, and one heard
  /// once last night is the reason they opened the app. A track never played
  /// falls back to when it arrived, so a fresh sync isn't immediately eaten by
  /// the clean-up that follows it.
  List<Track> _evictionOrder(Set<String> keep) {
    final candidates = _library.downloadedTracks
        .where((track) => !keep.contains(track.id))
        .where((track) => track.localPath != null)
        .toList();

    candidates.sort((a, b) {
      final aWhen = a.lastPlayed ?? a.dateAdded;
      final bWhen = b.lastPlayed ?? b.dateAdded;
      final byTime = aWhen.compareTo(bWhen);
      if (byTime != 0) return byTime;
      // Same age: let the larger one go, so fewer songs are lost per gigabyte.
      return b.heldSize.compareTo(a.heldSize);
    });
    return candidates;
  }

  /// The songs at the front of the queue for removal, for a screen that wants
  /// to show what "free up space" would actually cost.
  List<Track> nextToGo({int limit = 20, Set<String> keep = const {}}) =>
      _evictionOrder(keep).take(limit).toList();

  /// Carries out [plan], deleting audio and marking those tracks as not
  /// downloaded. Their rows stay: the songs are still in the library, they are
  /// simply not on this phone any more, which is exactly what the sync screen
  /// then offers to fix.
  Future<int> apply(EvictionPlan plan) async {
    if (plan.isEmpty) return 0;

    var freed = 0;
    for (final track in plan.tracks) {
      final path = track.localPath;
      if (path != null) {
        final file = File(path);
        try {
          if (file.existsSync()) {
            freed += file.lengthSync();
            await file.delete();
          }
        } catch (_) {
          // Locked or already gone. Clearing the row regardless would claim
          // space that is still occupied, so leave this one alone and let the
          // next sweep take it.
          continue;
        }
      }
      _db.updateSyncState(track.id, SyncState.remote, clearLocalPath: true);
    }

    _library.reload();
    return freed;
  }

  /// Frees at least [bytes], oldest first. Returns what it actually recovered.
  Future<int> freeUp(int bytes, {Set<String> keep = const {}}) async {
    if (bytes <= 0) return 0;

    final candidates = _evictionOrder(keep);
    final chosen = <Track>[];
    var planned = 0;
    for (final track in candidates) {
      if (planned >= bytes) break;
      final size = track.heldSize;
      if (size <= 0) continue;
      chosen.add(track);
      planned += size;
    }

    return apply(
      EvictionPlan(
        tracks: chosen,
        bytes: planned,
        usedBefore: usedBytes,
        budget: budget,
      ),
    );
  }

  /// Deletes downloaded audio the library no longer has a row for.
  ///
  /// Files are named by track id, so a row deleted while the app was closed —
  /// or a failed migration — can strand audio that nothing will ever play and
  /// nothing counts. Not a common case; a silent gigabyte when it happens.
  Future<int> removeStrandedFiles() async {
    final dir = _paths.audioDir;
    if (!dir.existsSync()) return 0;

    // Every row the library holds, not the ones it is currently listing. This
    // deletes files, so it must reason about the table rather than about the
    // phone's hidden-tracks filter — a set built from what is on screen would
    // be a delete pass driven by a display setting.
    final known = <String>{
      for (final track in _library.allTracks) track.id,
    };

    var freed = 0;
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        final id = name.contains('.') ? name.split('.').first : name;
        if (known.contains(id)) continue;
        try {
          final size = entity.lengthSync();
          await entity.delete();
          freed += size;
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      return freed;
    }
    return freed;
  }
}
