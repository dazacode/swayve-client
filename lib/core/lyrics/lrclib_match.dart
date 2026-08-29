/// Verifying that an LRCLIB search hit is really the song that is playing.
///
/// [LrclibClient.get] already handles the common case with one cheap, exact
/// round trip. This is only ever reached once that has already come back
/// empty — see its own doc comment for why an exact miss there is not the
/// same fact as "LRCLIB has nothing". LRCLIB's search is the same kind of
/// text index Genius's is — `genius_match.dart`'s doc comment makes the same
/// point — so this reuses the identical confidence scorer rather than
/// inventing a second opinion about "close enough" for lyrics.
library;

import '../metadata/resolver/confidence_scorer.dart';
import '../metadata/resolver/metadata_candidate.dart';
import '../metadata/resolver/metadata_query.dart';
import '../models/track.dart';
import 'lrclib_client.dart';

/// One LRCLIB search hit, scored against the track it is being checked
/// against.
class LrclibMatch {
  const LrclibMatch({required this.result, required this.score});

  final LrclibSearchResult result;
  final ConfidenceScore score;
}

/// Scores every hit LRCLIB's search answered with, best first.
///
/// An instrumental result is dropped before scoring rather than merely
/// scored low: it can share a title and artist perfectly and still have
/// nothing for `LyricsStage` to show, which no amount of confidence in it
/// being "the right recording" changes.
List<LrclibMatch> scoreLrclibHits(Track track, List<LrclibSearchResult> hits) {
  final query = MetadataQuery.fromTrack(track);

  final matches = [
    for (final hit in hits)
      if (!hit.instrumental)
        LrclibMatch(result: hit, score: scoreCandidate(query, _candidateFor(hit))),
  ];

  matches.sort((a, b) => b.score.value.compareTo(a.score.value));
  return matches;
}

/// Maps one LRCLIB hit onto the shape the scorer takes.
///
/// Unlike a Genius hit, LRCLIB does carry a duration and, often, an album —
/// both handed to the scorer rather than left null, since LRCLIB's own data
/// is exactly what `get`'s exact lookup already trusted for those two
/// fields.
MetadataCandidate _candidateFor(LrclibSearchResult hit) => MetadataCandidate(
      sourceId: 'lrclib',
      title: hit.trackName,
      providerItemId: '${hit.id}',
      artists: [hit.artistName],
      album: hit.albumName,
      duration: hit.durationSeconds == null
          ? null
          : Duration(seconds: hit.durationSeconds!),
    );
