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
  const SourceGroup({
    required this.id,
    required this.label,
    required this.tracks,
  });

  /// The library id this run was bucketed under — see [sourceIdFor]. Kept
  /// alongside [label] rather than making a caller re-derive it, so a chip
  /// that wants to select "the source this heading names" can compare ids
  /// instead of comparing display strings.
  final String id;
  final String label;
  final List<Track> tracks;
}

/// The bucket for tracks whose computer this phone no longer knows.
const unknownSourceId = '';

/// Which library [track] belongs to, as the id [groupTracksBySource] buckets
/// by and a library's own [MusicLibrary.id] is spelled.
///
/// The one place this app decides "whose music is this" for a track outside
/// of `MobileController.libraryFor` (which composes a whole [MusicLibrary]
/// and is too costly to call per row — see [groupTracksBySource]). Exported
/// so a source *filter* can ask the identical question a source *heading*
/// already answers, and the two can never name two different libraries for
/// the same track.
String sourceIdFor(Track track, MobileController mobile) {
  // Held here wins over held anywhere else: a downloaded copy plays with
  // every computer in the house switched off, and that is the one thing
  // worth saying about where a song is.
  if (track.isPlayableOffline) return MusicLibrary.thisDeviceId;
  // A plugin's own origin string is already the library id `libraries`
  // carries for it — see `MusicLibrary.pluginId`'s factory — so a plugin
  // track resolves directly rather than through `deviceForTrack`, which only
  // ever knows about paired computers and would otherwise answer "unknown"
  // for every plugin result that has not been downloaded yet.
  final pluginId = track.pluginId;
  if (pluginId != null) return track.originDeviceId!;
  return mobile.deviceForTrack(track)?.id ?? unknownSourceId;
}

/// Sorts [tracks] into one [SourceGroup] per library.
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
  final order = {for (var i = 0; i < libraries.length; i++) libraries[i].id: i};

  final buckets = <String, List<Track>>{};
  for (final track in tracks) {
    final id = sourceIdFor(track, mobile);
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
        id: id,
        // "Not connected" rather than a device id: the row is still worth
        // showing — the song is in the library and it is liked or listed —
        // and there is no name left to offer for it.
        label: names[id] ?? 'Not connected',
        tracks: buckets[id]!,
      ),
  ];
}
