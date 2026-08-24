/// Grouping candidates from different sources that are clearly the same
/// recording, without merging ones that might not be.
///
/// §11: "when uncertain, preserve them as separate candidates." So the bar
/// here is deliberately high — near-identical title, near-identical artist,
/// and a duration close enough that no alternate-version curve would call it
/// a different recording. Two sources answering "Bloom (Extended Intro
/// Mix)" within a couple of seconds of each other are the same find reported
/// twice; a MusicBrainz "Bloom" and a YouTube "Bloom (Extended Mix)" are not,
/// however similar the title looks, and are left as two candidates for the
/// scorer to rank separately.
library;

import '../../utils/text_similarity.dart';
import 'metadata_candidate.dart';
import 'normalization.dart';

/// One or more source candidates the merge step judged to be the same
/// recording.
class MergedCandidate {
  const MergedCandidate({required this.candidate, required this.sourceIds});

  /// The representative candidate shown to the rest of the resolver — the
  /// most complete of the group (most non-null fields), ties broken by
  /// which was seen first.
  final MetadataCandidate candidate;

  /// Every source that produced a candidate folded into this group, in the
  /// order they were seen. Multiple independent sources agreeing is itself
  /// evidence, and this is what the confirm screen would show as "found by
  /// 2 sources".
  final List<String> sourceIds;
}

const _coreTitleThreshold = 0.92;
const _artistThreshold = 0.85;
const _mergeDurationTolerance = Duration(seconds: 5);

List<MergedCandidate> mergeCandidates(List<MetadataCandidate> candidates) {
  final groups = <List<MetadataCandidate>>[];

  for (final candidate in candidates) {
    var placed = false;
    for (final group in groups) {
      if (_sameRecording(group.first, candidate)) {
        group.add(candidate);
        placed = true;
        break;
      }
    }
    if (!placed) groups.add([candidate]);
  }

  return [
    for (final group in groups)
      MergedCandidate(
        candidate: _mostComplete(group),
        sourceIds: [for (final c in group) c.sourceId],
      ),
  ];
}

bool _sameRecording(MetadataCandidate a, MetadataCandidate b) {
  final titleA = extractVersion(a.title);
  final titleB = extractVersion(b.title);
  if (titleA.version != titleB.version) return false;

  final titleScore = stringSimilarity(titleA.core, titleB.core);
  if (titleScore < _coreTitleThreshold) return false;

  final artistA = normalizeArtistForMatching(a.primaryArtist);
  final artistB = normalizeArtistForMatching(b.primaryArtist);
  if (artistA.isNotEmpty && artistB.isNotEmpty) {
    if (stringSimilarity(artistA, artistB) < _artistThreshold) return false;
  }

  if (a.duration != null && b.duration != null) {
    final delta = (a.duration! - b.duration!).abs();
    if (delta > _mergeDurationTolerance) return false;
  }

  return true;
}

int _fieldCount(MetadataCandidate c) => [
      c.album,
      c.year,
      c.duration,
      c.artwork,
      c.isrc,
      c.sourceUrl,
      c.artists.isEmpty ? null : c.artists,
    ].where((v) => v != null).length;

MetadataCandidate _mostComplete(List<MetadataCandidate> group) {
  var best = group.first;
  var bestCount = _fieldCount(best);
  for (final candidate in group.skip(1)) {
    final count = _fieldCount(candidate);
    if (count > bestCount) {
      best = candidate;
      bestCount = count;
    }
  }
  return best;
}
