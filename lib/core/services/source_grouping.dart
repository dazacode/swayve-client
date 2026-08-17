/// Sorting a run of tracks into the libraries they came from.
///
/// Originally private to Explore (`_groupBySource`/`_SourceGroup`), and
/// promoted here so the artist and album detail pages can label a source the
/// same way a search result already does — the same bucketing, the same
/// names, the same order.
library;

import '../models/music_library.dart';
import '../models/track.dart';
import '../../mobile/mobile_controller.dart';

/// One run of tracks, and the library they came from.
class SourceGroup {
  const SourceGroup({required this.label, required this.tracks});

  final String label;
  final List<Track> tracks;
}

/// The bucket for tracks whose computer this phone no longer knows.
const unknownSourceId = '';

/// Sorts [tracks] into one [SourceGroup] per library.
///
/// Resolved from [Track.originDeviceId] rather than by asking
/// `MobileController.libraryFor` per row, and the difference is not
/// stylistic: composing a [MusicLibrary] counts that library's songs out of
/// the mirror, so asking once per track would walk the whole track table
/// once per track.
///
/// [libraries] is handed in rather than fetched, for the same reason —
/// composing the list is itself the expensive part, and a caller that
/// already has it (as every screen that shows a library list does) should
/// not pay for it twice. Groups come back in [libraries]' own order — this
/// phone first — so results read in the same order as the sources they are
/// labelled with.
List<SourceGroup> groupTracksBySource(
  List<Track> tracks,
  MobileController mobile,
  List<MusicLibrary> libraries,
) {
  if (tracks.isEmpty) return const [];

  final names = {for (final library in libraries) library.id: library.name};
  final order = {
    for (var i = 0; i < libraries.length; i++) libraries[i].id: i,
  };

  final buckets = <String, List<Track>>{};
  for (final track in tracks) {
    // Held here wins over held anywhere else: a downloaded copy plays with
    // every computer in the house switched off, and that is the one thing
    // worth saying about where a song is.
    final id = track.isPlayableOffline
        ? MusicLibrary.thisDeviceId
        : (mobile.deviceForTrack(track)?.id ?? unknownSourceId);
    buckets.putIfAbsent(id, () => <Track>[]).add(track);
  }

  final ids = buckets.keys.toList()
    ..sort((a, b) {
      final rankA = order[a] ?? libraries.length;
      final rankB = order[b] ?? libraries.length;
      return rankA.compareTo(rankB);
    });

  return [
    for (final id in ids)
      SourceGroup(
        // "Not connected" rather than a device id: the row is still worth
        // showing — the song is in the library and it is liked or listed —
        // and there is no name left to offer for it.
        label: names[id] ?? 'Not connected',
        tracks: buckets[id]!,
      ),
  ];
}
