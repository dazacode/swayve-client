/// Deciding whether a song is what somebody typed, and how well.
///
/// Split out of the coordinator because it is the half with no I/O in it: no
/// sources, no futures, no notifications, just a query and a track and a
/// number. That is also the half that has to be right — a federated search
/// that fans out perfectly and then ranks badly reads as broken, because the
/// only thing anybody sees is the order.
///
/// ## Matching by name rather than by title
///
/// A song has one canonical title and a second layer of names beside it — the
/// romanization, the translation, whatever aliases the source published; see
/// `AlternateNames`. Matching against [Track.title] alone means somebody
/// typing *Oyasumi ga Kowai* or *I'm Afraid to Sleep* is told おやすみがこわい
/// does not exist, while it sits in their library with the heart filled in. So
/// everything here matches over a *set* of names, and the canonical title is
/// simply the first of them.
///
/// ## Where the name-flattening comes from
///
/// `normalizeForSearch` and `searchableNames` belong to
/// `lib/core/localization/search_text.dart`, which knows about scripts,
/// transliteration tables and translation provenance. They are called from
/// here rather than reimplemented, and the one thing this file adds is an
/// override — see [installSearchText] — so that a test can state a song's
/// alternate names inline instead of building a track with a stored
/// alternate-names blob for every assertion about ranking.
library;

import '../localization/search_text.dart';
import '../models/track.dart';
import 'search_model.dart';

// ---------------------------------------------------------------- the seam

/// Folds a raw string down to what two spellings of the same name have in
/// common. `normalizeForSearch` unless a test says otherwise.
typedef NormalizeText = String Function(String raw);

/// Every name a track can be found by — its title, its credits, and every
/// romanization, translation and alias known for them. `searchableNames`
/// unless a test says otherwise.
typedef TrackNames = List<String> Function(Track track);

NormalizeText? _normalize;
TrackNames? _names;

/// Puts something else in front of the localization functions.
///
/// For tests, and for nothing else. The production answer is the one in
/// `search_text.dart` and there is no wiring to forget — this file calls it by
/// default, so a build that never touches [installSearchText] searches
/// correctly. Anything installed here must be taken back out again with
/// [resetSearchText]; it is global state, deliberately, because threading a
/// normalization policy through every scoring call to serve one test would be
/// the tail wagging the dog.
void installSearchText({NormalizeText? normalize, TrackNames? names}) {
  _normalize = normalize ?? _normalize;
  _names = names ?? _names;
}

/// Puts the two functions back to the real ones.
void resetSearchText() {
  _normalize = null;
  _names = null;
}

/// [raw], folded to the form two spellings of one name share.
///
/// Idempotent, because `normalizeForSearch` is: both sides of every comparison
/// come through here and one of them — anything out of [searchableNamesFor] —
/// has usually been through already.
String normalizeForMatching(String raw) =>
    (_normalize ?? normalizeForSearch)(raw);

// -------------------------------------------------------------- the query

/// A query, taken apart once so that scoring a thousand tracks does not take
/// it apart a thousand times.
class SearchQuery {
  SearchQuery._(this.raw, this.phrase, this.terms);

  factory SearchQuery(String raw) {
    final phrase = normalizeForMatching(raw);
    final terms = phrase.split(' ').where((t) => t.isNotEmpty).toList();
    return SearchQuery._(raw, phrase, terms);
  }

  /// What was typed, untouched. Kept for the interface, never for matching.
  final String raw;

  /// The whole query normalized — what a phrase match is measured against.
  final String phrase;

  /// The query's words, normalized, in the order they were typed.
  final List<String> terms;

  bool get isEmpty => terms.isEmpty;
}

// -------------------------------------------------------------- the scoring

/// How much a match in each family of names is worth.
///
/// Not equal, because they are not equally likely to be what was meant. Typing
/// two words that both land in a title is somebody naming a song; the same two
/// words landing in an album name is a weaker claim on the same query. The
/// spread is small on purpose — it breaks ties between comparable matches
/// rather than burying an artist result under a title one.
const _titleWeight = 1.0;
const _artistWeight = 0.86;
const _albumWeight = 0.72;

/// How well one term sits in one name, from "this is the name" down to "the
/// letters happen to be in there somewhere".
///
/// The gaps are what stop ranking feeling random. An exact or leading match is
/// nearly always what was meant, a whole word is usually what was meant, and a
/// run of letters inside a longer word almost never is — so the last of those
/// scores less than half the first, and no amount of availability weighting
/// below can lift it past one.
double _termQuality(String name, String term) {
  if (name == term) return 1.0;
  if (name.startsWith('$term ')) return 0.9;

  var start = 0;
  while (start < name.length) {
    final at = name.indexOf(term, start);
    if (at == -1) break;
    final atWordStart = at == 0 || name.codeUnitAt(at - 1) == 0x20;
    final end = at + term.length;
    final atWordEnd = end == name.length || name.codeUnitAt(end) == 0x20;
    if (atWordStart && atWordEnd) return 0.75;
    if (atWordStart) return 0.6;
    start = at + 1;
  }
  return name.contains(term) ? 0.35 : 0.0;
}

/// The same scale for the query taken as one phrase.
///
/// Kept apart from the per-term scores rather than folded into them because it
/// answers a different question: the terms say *are all of these words here*,
/// and this says *are they here together, in this order*. "graduation kanye"
/// and "kanye graduation" match the same songs and only one of them is the
/// record's name, and this is the difference between them.
double _phraseQuality(String name, String phrase) {
  if (phrase.isEmpty) return 0.0;
  if (name == phrase) return 1.0;
  if (name.startsWith('$phrase ')) return 0.8;
  if (name.contains(' $phrase ') || name.endsWith(' $phrase')) return 0.5;
  return name.contains(phrase) ? 0.2 : 0.0;
}

/// The names a track can be found by, sorted into the families that are
/// weighted differently.
///
/// Every extra name the localization layer supplies — romanizations,
/// translations, aliases — is filed with the titles unless it is literally the
/// artist or album string already on the row. That is a deliberate
/// over-credit: an alias that is really an artist's other name scores a
/// fraction higher than it should, which nudges a ranking, while filing it
/// under the weakest family risks pushing a genuine title alternate below a
/// substring match. Ranking a song slightly too high and failing to find it at
/// all are not comparable mistakes.
class _NamedTrack {
  _NamedTrack(this.track)
      : titles = <String>[],
        artists = <String>[],
        albums = <String>[] {
    final artist = normalizeForMatching(track.artist);
    final albumArtist = normalizeForMatching(track.albumArtist);
    final album = normalizeForMatching(track.album);
    if (artist.isNotEmpty) artists.add(artist);
    if (albumArtist.isNotEmpty && albumArtist != artist) {
      artists.add(albumArtist);
    }
    if (album.isNotEmpty) albums.add(album);

    for (final name in (_names ?? searchableNames)(track)) {
      final normalized = normalizeForMatching(name);
      if (normalized.isEmpty) continue;
      if (artists.contains(normalized) || albums.contains(normalized)) continue;
      if (!titles.contains(normalized)) titles.add(normalized);
    }
    // The canonical title is guaranteed present even if the installed name
    // function forgot it — a resolver that only returned romanizations would
    // otherwise make a song unfindable under the name printed on the row.
    final title = normalizeForMatching(track.title);
    if (title.isNotEmpty && !titles.contains(title)) titles.insert(0, title);
  }

  final Track track;
  final List<String> titles;
  final List<String> artists;
  final List<String> albums;
}

/// Every name [track] can be found by, normalized and de-duplicated.
///
/// The title, the credits, the release, and every romanization, translation
/// and alias the localization layer knows for them. Exposed so that a caller
/// which only wants to know *whether* something matched — `LibraryStore.search`
/// does — can ask the same question this file's scoring asks, rather than
/// keeping a second, quietly different idea of what a song is called.
List<String> searchableNamesFor(Track track) {
  final named = _NamedTrack(track);
  return [...named.titles, ...named.artists, ...named.albums];
}

/// How well [track] answers [query], from 0 (not at all) to 1.
///
/// Zero for any track that does not carry **every** word of the query
/// somewhere, which is what somebody typing several words means — narrow it
/// with each one — and is the rule `LibraryStore.search` already works to.
double relevanceOf(Track track, SearchQuery query) {
  if (query.isEmpty) return 0.0;
  final named = _NamedTrack(track);

  var total = 0.0;
  for (final term in query.terms) {
    final best = _bestOver(named, (name) => _termQuality(name, term));
    // One word of the query that appears nowhere. The track is not a match at
    // all, however well the other words did — anything else would have
    // "kanye graduation" return every song Kanye ever made.
    if (best <= 0.0) return 0.0;
    total += best;
  }
  final terms = total / query.terms.length;
  final phrase = _bestOver(named, (name) => _phraseQuality(name, query.phrase));

  // Four parts words to one part phrase. The words decide whether this is a
  // match; the phrase decides which of the matches was meant.
  return (terms * 0.8 + phrase * 0.2).clamp(0.0, 1.0);
}

/// The best score [quality] gives over any of the track's names, with each
/// family's weight applied.
double _bestOver(_NamedTrack named, double Function(String name) quality) {
  var best = 0.0;
  for (final name in named.titles) {
    final score = quality(name) * _titleWeight;
    if (score > best) best = score;
  }
  for (final name in named.artists) {
    final score = quality(name) * _artistWeight;
    if (score > best) best = score;
  }
  for (final name in named.albums) {
    final score = quality(name) * _albumWeight;
    if (score > best) best = score;
  }
  return best;
}

// --------------------------------------------------------- availability

/// What being easy to play is worth, on the same scale as [relevanceOf].
///
/// §11 asks for availability to weigh in the ranking "unless another result is
/// significantly more textually relevant", and this is where that *unless*
/// is enforced: the largest bonus here is 0.15, while the gap between a
/// leading match and a mid-word one is over 0.5. So a better match always
/// wins, and availability only ever decides between results that matched about
/// as well as each other — which is exactly the case where "the one you can
/// already play" is the right answer.
///
/// Three tiers rather than two, because the brief names three: a copy on this
/// phone plays with everything switched off, a copy on a computer that is
/// awake plays over the house network, and a copy behind a service needs a
/// trip out to the internet. They are genuinely ordered and the ordering is
/// what somebody would choose if asked.
double availabilityBonusFor(Iterable<SearchSource> sources) {
  var best = 0.0;
  for (final source in sources) {
    final bonus = switch (source) {
      SearchSource(isThisDevice: true) => 0.15,
      SearchSource(isPlugin: true, availability: SourceAvailability.ready) =>
        0.06,
      SearchSource(availability: SourceAvailability.ready) => 0.10,
      _ => 0.0,
    };
    if (bonus > best) best = bonus;
  }
  return best;
}

// ------------------------------------------------------------- top result

/// How far clear of the runner-up a result has to be to be *the* answer.
const topResultMargin = 0.15;

/// How good a result has to be before it can be *the* answer at all.
///
/// Roughly "a whole word of the query is a whole word of the title". Below
/// that the app is guessing, and a Top Result that is a guess is worse than no
/// Top Result: it is the one row drawn twice the size of the others, and being
/// wrong there is what teaches somebody to stop reading it.
const topResultFloor = 0.6;

/// The one result that stands clearly above the rest, or null when none does.
///
/// Null is the ordinary answer for a vague query and it is not a failure. The
/// alternative — always promoting the head of the list — produces a Top Result
/// that carries no information, because it is true by construction.
ResolvedTrack? standoutOf(List<ResolvedTrack> ranked) {
  if (ranked.isEmpty) return null;
  final head = ranked.first;
  if (head.score < topResultFloor) return null;
  if (ranked.length == 1) return head;
  return head.score - ranked[1].score >= topResultMargin ? head : null;
}
