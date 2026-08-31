/// Deciding whether a MusicBrainz artist result is actually the artist that
/// was asked for.
///
/// ## Why a score is not enough
///
/// MusicBrainz's search index returns a Lucene relevance score, and the
/// obvious implementation of this feature — the one SimpMusic ships — takes
/// the top result and calls it the artist. That works for `Radiohead` and
/// fails for every act named after a common word. Search `Alaska` and the
/// index will hand back a well-populated Spanish singer at score 100 because
/// she is the best *match in the database* for that string; she is not the
/// bedroom producer whose album is sitting in this library. The page then
/// shows somebody else's brand mark, at poster size, as the title of the
/// page — which is a worse failure than showing no logo at all, because it
/// looks deliberate.
///
/// So a candidate has to clear two independent bars: the index has to be
/// confident ([kMinimumArtistScore]), *and* the name it returned has to be
/// the name that was searched for once both sides are folded down. Either
/// alone lets the wrong artist through; a hundred-score result whose name is
/// not the queried name is precisely the case the score cannot see.
///
/// The fold is [normalizeArtistForMatching], the same one the metadata
/// resolver compares artist credits with — case, diacritics, punctuation,
/// full-width characters, `&` and `+` both reading as "and". So `Björk` finds
/// `Bjork`, `SIGUR RÓS` finds `Sigur Rós`, and `Tyler, The Creator` finds
/// `Tyler the Creator`.
///
/// A false negative here costs a text title, which is what the header shows
/// anyway. A false positive costs someone else's identity on the page. The
/// asymmetry is the whole argument for erring strict.
library;

import '../metadata/musicbrainz.dart';
import '../metadata/resolver/normalization.dart';

/// Below this, the search index was guessing.
///
/// MusicBrainz scores an exact, unambiguous name match at 100 and drops away
/// quickly. 90 keeps a result whose name differs only in ways the fold below
/// is about to erase anyway, and drops the long tail of "contains one of
/// these words" hits that a short or common name pulls in.
const int kMinimumArtistScore = 90;

/// The MBID for [name], or null when nothing answered confidently enough.
///
/// Null is the ordinary answer for most of a library and means the artist is
/// not in MusicBrainz under this spelling — not that anything failed. See the
/// library doc above for why both bars have to be cleared.
String? pickArtistMbid(String name, List<ArtistMatch> candidates) {
  final wanted = normalizeArtistForMatching(name);
  if (wanted.isEmpty) return null;

  for (final candidate in candidates) {
    if (candidate.id.isEmpty) continue;
    if (candidate.score < kMinimumArtistScore) continue;
    if (normalizeArtistForMatching(candidate.name) != wanted) continue;
    return candidate.id;
  }
  return null;
}
