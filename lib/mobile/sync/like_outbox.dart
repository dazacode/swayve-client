/// Likes made on this phone that the computer has not been told about yet.
///
/// The computer owns the library, so a like made here is a message that has to
/// reach it. The question is what a phone should do when it is tapped with no
/// computer in sight — asleep, on another network, or simply not switched on —
/// and the two honest answers are to queue the like or to refuse the tap.
///
/// **This app queues it.** Refusing was seriously considered and rejected. A
/// phone is the half of this pair that is *usually* away from the computer:
/// that is the entire reason the music was downloaded onto it. A heart that
/// only worked at home would be a heart that mostly did not work, and the
/// failure would land at the worst possible moment — mid-song, on the lock
/// screen, in answer to somebody enjoying something. Refusing also has no
/// honest way to appear on screen: either the heart fills and then empties a
/// moment later, which reads as a bug, or a message explains that liking songs
/// requires a computer, which reads as an apology for a design decision.
///
/// The cost of queueing is that two devices can disagree for a while, and that
/// is a cost this app already pays everywhere else. Downloaded music plays with
/// no computer in sight; a sync that stops halfway keeps its place. This is the
/// same promise applied to one more thing.
///
/// Keyed by content hash, so the queue holds *intentions* rather than events. A
/// song hearted, unhearted and hearted again while offline arrives as one like,
/// because that is the only fact about it that is true. That also bounds the
/// queue: it can never hold more entries than there are songs in the library,
/// however many times the button is pressed.
library;

import 'dart:convert';

import '../../core/database/app_database.dart';

/// One undelivered like.
class PendingLike {
  const PendingLike({
    required this.trackId,
    required this.hash,
    required this.liked,
    required this.at,
  });

  /// The id the computer knew this song by when the like was made. Sent as the
  /// route's path segment, and may be stale — the hash is what actually finds
  /// the song on the other side.
  final String trackId;

  /// SHA-256 of the audio. The identity that survives a rebuild at either end.
  final String hash;

  final bool liked;

  /// When the button was actually pressed, as against when this was delivered.
  /// Sent along so a like made on Tuesday and synced on Friday sits in the
  /// liked list where it belongs.
  final DateTime at;

  Map<String, Object?> toJson() => {
        'trackId': trackId,
        'hash': hash,
        'liked': liked,
        'at': at.millisecondsSinceEpoch,
      };

  static PendingLike? fromJson(Map<String, Object?> json) {
    final hash = (json['hash'] as String?)?.trim();
    final liked = json['liked'];
    if (hash == null || hash.isEmpty || liked is! bool) return null;
    return PendingLike(
      trackId: (json['trackId'] as String?) ?? '',
      hash: hash,
      liked: liked,
      at: DateTime.fromMillisecondsSinceEpoch(
        (json['at'] as num?)?.toInt() ?? 0,
      ),
    );
  }
}

/// The undelivered likes, as they survive an app launch.
class LikeOutbox {
  LikeOutbox([Map<String, PendingLike>? entries])
      : _entries = {...?entries};

  final Map<String, PendingLike> _entries;

  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;
  int get length => _entries.length;

  /// In the order they were made, so the computer hears about them the way
  /// they happened rather than the way a hash map happened to bucket them.
  List<PendingLike> get entries {
    final all = _entries.values.toList()..sort((a, b) => a.at.compareTo(b.at));
    return all;
  }

  bool contains(String hash) => _entries.containsKey(hash);

  /// The truth about [hash], given that the computer has just said [remote].
  ///
  /// This is what stops a library refresh from undoing a like. The computer's
  /// answer is authoritative about every song *except* the ones this phone is
  /// still trying to correct it about — for those, the phone knows something
  /// the computer does not, and taking the computer's word would silently
  /// revert the tap that started all this, moments before the message carrying
  /// it finally went out.
  DateTime? resolve(String hash, DateTime? remote) {
    final pending = _entries[hash];
    if (pending == null) return remote;
    return pending.liked ? pending.at : null;
  }

  /// Records an intention, replacing any earlier one about the same song.
  void record(PendingLike like) => _entries[like.hash] = like;

  /// True when [like] is still exactly what this queue is owed for that song.
  ///
  /// Asked after a delivery, and the reason is a race worth naming: a request
  /// takes a moment, and a heart tapped twice in that moment leaves a *newer*
  /// intention behind the one that just went out. Dropping the entry blind
  /// would drop the newer one with it, and the phone would end up disagreeing
  /// with the computer with nothing left to say about it.
  bool holds(PendingLike like) {
    final current = _entries[like.hash];
    return current != null &&
        current.liked == like.liked &&
        current.at == like.at;
  }

  /// Drops an intention the computer has now heard, or one that can never be
  /// delivered because the song is no longer in its library.
  void forget(String hash) => _entries.remove(hash);

  Map<String, Object?> toJson() => {
        'likes': [for (final like in entries) like.toJson()],
      };

  // ------------------------------------------------------------- persistence

  /// Reads the queue, or an empty one when there is nothing owed.
  ///
  /// A stored queue that cannot be parsed is discarded rather than thrown, for
  /// the same reason [SyncRun.load] discards one: the worst case for a bad
  /// record is a handful of likes that stay on this phone, and that is a far
  /// better outcome than a phone that cannot finish starting up.
  static LikeOutbox load(AppDatabase db) {
    final raw = db.getSetting(SettingKeys.pendingLikes);
    if (raw == null || raw.isEmpty) return LikeOutbox();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return LikeOutbox();
      final list = decoded['likes'];
      if (list is! List) return LikeOutbox();

      final entries = <String, PendingLike>{};
      for (final entry in list) {
        if (entry is! Map<String, Object?>) continue;
        final like = PendingLike.fromJson(entry);
        if (like != null) entries[like.hash] = like;
      }
      return LikeOutbox(entries);
    } catch (_) {
      db.deleteSetting(SettingKeys.pendingLikes);
      return LikeOutbox();
    }
  }

  void save(AppDatabase db) {
    if (isEmpty) {
      clear(db);
      return;
    }
    db.setSetting(SettingKeys.pendingLikes, jsonEncode(toJson()));
  }

  static void clear(AppDatabase db) =>
      db.deleteSetting(SettingKeys.pendingLikes);
}
