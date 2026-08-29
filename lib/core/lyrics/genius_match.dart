/// Verifying that a Genius search hit is really the song that is playing.
///
/// Genius's search is a text index, not a matcher — it will happily return
/// five songs called "Bloom" for a query about the sixth. The confidence
/// scorer already solves exactly this problem for MusicBrainz candidates
/// (`confidence_scorer.dart`), so this reuses it rather than inventing a
/// second opinion about what "close enough" means.
library;

import '../metadata/resolver/confidence_scorer.dart';
import '../metadata/resolver/metadata_candidate.dart';
import '../metadata/resolver/metadata_query.dart';
import '../metadata/resolver/normalization.dart';
import '../models/track.dart';
import 'genius_client.dart';
import 'genius_models.dart';

/// One Genius hit, scored against the track it is being checked against.
class GeniusMatch {
  const GeniusMatch({required this.hit, required this.score});

  final GeniusSongHit hit;
  final ConfidenceScore score;
}

/// Searches Genius for [track] and scores every hit that comes back.
///
/// Returns all of them, best first, rather than only the top one — the
/// caller decides what tier is good enough to trust, and a "not this song?"
/// override needs the full ranked list to offer as alternatives. An empty
/// Genius search answers with an empty list, which is a normal outcome, not
/// a failure worth throwing over.
Future<List<GeniusMatch>> matchGeniusSong(Track track, GeniusClient client) async {
  // Genius's search is a text index, not this app's scorer — it ranks on
  // the query's own words, so a query still carrying "(feat. Travis
  // Scott)" or "(Version 1)" is a query about three things instead of one,
  // and a Genius Community ranking page that happens to name the same
  // guest or album can out-rank the real song in Genius's own top results
  // before this app's scoring ever gets a look at them. [extractVersion]
  // already exists to solve exactly this shape of problem for the
  // resolver; reusing it here — rather than sending [track.title]
  // unmangled — is what keeps the real song reachable in the first place.
  final title = extractVersion(track.title).core;
  final hits = await client.search('${track.artist} $title');
  return scoreHits(track, hits);
}

/// The pure half of [matchGeniusSong]: scoring a list of hits already in
/// hand against [track], with no network involved.
///
/// Split out so a test can exercise the scoring and sorting behaviour
/// directly, against hand-built [GeniusSongHit]s, without going anywhere near
/// [GeniusClient].
List<GeniusMatch> scoreHits(Track track, List<GeniusSongHit> hits) {
  final query = MetadataQuery.fromTrack(track);

  final matches = [
    for (final hit in hits)
      GeniusMatch(hit: hit, score: scoreCandidate(query, _candidateFor(hit))),
  ];

  matches.sort((a, b) => b.score.value.compareTo(a.score.value));
  return matches;
}

/// Maps one Genius hit onto the shape the scorer takes.
///
/// Genius search results carry no duration, album, year or ISRC, and those
/// stay null rather than guessed at — the scorer already treats a missing
/// field on either side as neutral (0.5) rather than as a mismatch, which is
/// exactly the right reading of "Genius simply doesn't say".
MetadataCandidate _candidateFor(GeniusSongHit hit) => MetadataCandidate(
      sourceId: 'genius',
      title: hit.title,
      providerItemId: hit.id,
      artists: [hit.primaryArtistName],
      sourceUrl: hit.url,
    );
