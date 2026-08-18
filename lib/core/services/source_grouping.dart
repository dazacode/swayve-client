/// Sorting a run of tracks into the libraries they came from.
///
/// Originally private to Explore (`_groupBySource`/`_SourceGroup`), and
/// promoted here so the artist and album detail pages can label a source the
/// same way a search result already does — the same bucketing, the same
/// names, the same order.
library;

import '../models/music_library.dart';
import '../models/track.dart';
import '../search/source_attribution.dart';
import '../../mobile/mobile_controller.dart';

/// The rule for *which* library a song belongs to, and the words for the case
/// where there is no answer, both live one layer down — in
/// `source_attribution.dart`, which has no network layer behind it and can
/// therefore be asked the same question by the federated search. Re-exported
/// so that everything already importing this file for [groupTracksBySource]
/// keeps finding them where it always did.
export '../search/source_attribution.dart'
    show sourceIdFor, unknownSourceId, unknownSourceLabel;

/// One run of tracks, and the library they came from.
class SourceGroup {
  const SourceGroup({required this.label, required this.tracks});

  final String label;
  final List<Track> tracks;
}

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
  // Built once, out of the loop. The whole reason [libraries] is handed in is
  // that composing it is expensive, and rebuilding a key set per track would
  // hand that saving straight back.
  final known = names.keys.toSet();

  final buckets = <String, List<Track>>{};
  for (final track in tracks) {
    final id = sourceIdFor(
      track,
      known,
      fallback: (t) => mobile.deviceForTrack(t)?.id,
    );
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
        // A name rather than a device id, and [unknownSourceLabel] rather than
        // nothing when there is no name left: the row is still worth showing —
        // the song is in the library and it is liked or listed — and saying so
        // beats hiding it.
        label: names[id] ?? unknownSourceLabel,
        tracks: buckets[id]!,
      ),
  ];
}
