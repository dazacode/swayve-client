/// The rules for arranging a play queue.
///
/// These are pure list operations, kept out of `PlayerController` so they can
/// be tested without an audio backend — the controller is otherwise impossible
/// to exercise off a real device.
library;

import 'dart:math';

import '../models/track.dart';

/// Returns [tracks] in a random order, with [anchor] moved to the front.
///
/// Anchoring is what keeps the song you are listening to playing when shuffle
/// is switched on mid-album: only what comes after it is re-rolled. Passing a
/// null anchor shuffles freely, which is what an album's Shuffle button wants —
/// there, starting on track one every time would defeat the point.
List<Track> rollShuffled(List<Track> tracks, {Track? anchor, Random? random}) {
  final rolled = [...tracks]..shuffle(random);
  if (anchor == null) return rolled;

  final at = rolled.indexWhere((track) => track.id == anchor.id);
  if (at <= 0) return rolled;

  rolled
    ..removeAt(at)
    ..insert(0, anchor);
  return rolled;
}

/// Moves the item at [from] to [to], where [to] is the destination index
/// *after* the item has been lifted out.
///
/// That is the convention `ReorderableListView.onReorderItem` reports, and
/// getting it wrong shifts every drag by one position.
List<T> moveItem<T>(List<T> items, int from, int to) {
  if (from < 0 || from >= items.length || from == to) return [...items];

  final moved = [...items];
  final item = moved.removeAt(from);
  moved.insert(to.clamp(0, moved.length), item);
  return moved;
}
