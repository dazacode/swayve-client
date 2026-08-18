/// Ranking records somebody already has, so Home can ask *dig something up?*
/// without ever claiming to know what they would like.
///
/// This is not a recommender and it must never be dressed as one. It does not
/// model taste, it has no notion of what two records have in common, and it
/// cannot introduce anything: every album it can possibly return is one the
/// person is already able to press play on, out of a library they built or a
/// source they connected themselves. What it does is arithmetic on facts about
/// their *own* listening — how often they played this artist, how often they
/// played this record, which songs on it they hearted, when it arrived, which
/// songs they let run to the end, which they skipped, and how recently the
/// whole thing came round again. That is the entire model. There is nothing
/// underneath it that understands music.
///
/// Saying so matters here more than it would elsewhere, because the shape of
/// this file is exactly the shape of the thing the rest of the app has refused
/// to build. Home's own doc comment — *no recommendations, no discovery, this
/// is a library the user already owns* — and the note over `_SongCard` are
/// product decisions, not gaps. This does not overturn them; it stays inside
/// them by being honest twice over. The heading it feeds is "Dig something
/// up", which asks rather than claims, and every pick carries [DiscoveryPick.
/// provenance] naming the shelf it came off. "Made for you", "Because you
/// listened to", "Your daily mix" and every phrasing in that family are
/// forbidden downstream of this function, and the reason is not squeamishness
/// about the words: those headings promise a system that knows you, and this
/// one only knows what you pressed. A heading that oversells a sum of play
/// counts is the interface telling a small lie about itself, and it is the kind
/// that gets believed.
///
/// ## Why each term is in the sum
///
/// The formula is deliberately dumb, and dumb is the requirement rather than a
/// stage on the way to something cleverer. Every term is a fact a person could
/// verify about their own library in ten seconds, which means a pick is always
/// defensible — and it means the whole thing can be tested with a handful of
/// hand-built tracks instead of a fixture nobody can reason about.
///
/// * **Artist affinity** and **album affinity** are the two halves of "you like
///   this". They overlap on purpose: a record you have played by a person you
///   play constantly should outrank the same record by somebody you have heard
///   once, and separating the two terms is what lets a barely-touched album by
///   a favourite artist climb at all. Both are compressed — see [_saturate] —
///   because raw totals let one obsession own the entire shelf.
/// * **Liked tracks** is the one signal somebody stated out loud rather than
///   leaked by pressing play, so it counts even where the play counts are thin.
/// * **Arrival recency** is what keeps the shelf moving without a scheduler.
///   New music is the thing most likely to be worth an evening, and it decays
///   rather than expiring so nothing falls off a cliff on a particular day.
/// * **Completions** separate a record that was played from one that was
///   *listened to*. Play counts alone cannot: a song abandoned at eight seconds
///   counts the same as one heard to the end, which is how a track somebody
///   keeps bailing out of ends up looking like a favourite.
/// * **Recent repetition** is subtracted because the question is "what have I
///   not put on lately", and an album from last night answers it badly however
///   much it is loved. It is the term that stops this collapsing into a
///   most-played list, which is a thing the library screen already is.
/// * **Skip rate** is subtracted for the same honesty reason completions are
///   added, from the other side: a record whose songs get cut off is one the
///   person has already told us about, quietly, many times.
/// * **The jitter** is last and small. Without it the shelf is frozen until the
///   underlying counts move, so somebody who ignores it sees the same twelve
///   records for a fortnight and correctly concludes the section is dead. It is
///   seeded from the album key and the calendar day, so it turns the shelf over
///   at midnight and holds it still for the rest of the day — a shelf that
///   reshuffles on every rebuild is not a suggestion, it is a slot machine, and
///   an unseeded `Random()` would also make every test here a coin toss. `now`
///   is a parameter rather than a call to `DateTime.now()` inside the function
///   for exactly that reason: the whole result must be reproducible from its
///   arguments.
///
/// ## Why it can decline to answer
///
/// [digCandidates] returns nothing at all below [minimumAlbumsToDig], and
/// nothing whose score fails [_baselineScore]. An app with six albums picking
/// one of them is not digging anything up — it is choosing at random and
/// dressing the result as an opinion, which is the same lie in a smaller
/// costume. The caller is expected to hide the entire section on an empty list
/// rather than draw a heading over a gap.
library;

import 'dart:math' as math;

import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';

/// One album worth suggesting, and where the person can already reach it.
class DiscoveryPick {
  const DiscoveryPick({required this.album, required this.provenance});

  final Album album;

  /// Where this record lives, as a finished clause ready to sit under the
  /// title: "From Alex's Library", "From YouTube", "On this iPhone".
  ///
  /// Required rather than optional, and a sentence rather than a library id,
  /// because provenance is the promise this whole module rests on. A suggestion
  /// with no source attached is indistinguishable from a recommendation
  /// conjured out of nothing, and the moment one of these rows can be drawn
  /// without saying where it came from, some layout will draw it that way.
  final String provenance;
}

/// How many albums a library needs before this will offer an opinion.
///
/// Public because it is a product boundary rather than an implementation
/// detail: a caller deciding whether to lay out the section at all is asking
/// the same question, and should ask it in the same words.
const int minimumAlbumsToDig = 20;

/// Ranked albums worth suggesting, best first. Empty when the library is too
/// thin to have an honest opinion.
///
/// [libraries] is every source currently visible, this phone included, and is
/// handed in rather than fetched for the reason `groupTracksBySource` gives:
/// composing that list counts tracks, so a function that rebuilt it per album
/// would walk the whole library once per album.
///
/// [now] is the instant the shelf is being drawn for. Two calls with the same
/// [now] over the same library return the same list in the same order, which is
/// what makes this testable and what stops the section rearranging itself under
/// somebody's thumb mid-scroll.
List<DiscoveryPick> digCandidates({
  required List<Album> albums,
  required List<MusicLibrary> libraries,
  required DateTime now,
  int limit = 12,
}) {
  if (limit <= 0) return const [];
  if (albums.length < minimumAlbumsToDig) return const [];

  // Counted once across the whole library rather than re-derived per album.
  // Artist affinity asks about every record a person owns by somebody, so the
  // alternative — scanning the album list again inside the scorer — is the
  // quadratic version of the same answer.
  final artistPlays = <String, int>{};
  for (final album in albums) {
    for (final track in album.tracks) {
      artistPlays.update(
        track.artistKey,
        (total) => total + track.playCount,
        ifAbsent: () => track.playCount,
      );
    }
  }

  final day = _calendarDay(now);
  final scored = <_ScoredAlbum>[];
  for (final album in albums) {
    // An album with no tracks has no facts behind it and no `dateAdded` to
    // read — `Album.dateAdded` reduces over the track list and throws on an
    // empty one. Grouping cannot produce one today; this is here so that a
    // future caller assembling albums by hand gets a skipped row rather than a
    // crash on the home screen.
    if (album.tracks.isEmpty) continue;
    final score = _score(album, artistPlays: artistPlays, now: now, day: day);
    if (score < _baselineScore) continue;
    scored.add(_ScoredAlbum(album, score));
  }

  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    // Two albums can genuinely tie — two records added the same day, never
    // played, by an artist never played. The key is the only stable thing left
    // to sort on, and sorting on nothing would leave the order at the mercy of
    // whatever order the caller's grouping happened to produce.
    return a.album.key.compareTo(b.album.key);
  });

  final byId = {for (final library in libraries) library.id: library};
  return [
    for (final entry in scored.take(limit))
      DiscoveryPick(
        album: entry.album,
        provenance: _provenanceFor(entry.album, byId),
      ),
  ];
}

// ---------------------------------------------------------------------------
// The formula
// ---------------------------------------------------------------------------

/// Weights, all applied to a quantity already squashed into 0..1 by
/// [_saturate], the arrival decay or a plain ratio.
///
/// Normalising first and weighting second is what makes the numbers arguable.
/// The obvious alternative — multiply raw counts by small constants — reads as
/// a formula but is not one anybody can hold in their head, because the range
/// of each term then depends on how much music the person happens to own.
const double _artistAffinityWeight = 2.0;
const double _albumAffinityWeight = 2.5;
const double _likedWeight = 1.5;
const double _arrivalWeight = 2.0;
const double _completionWeight = 1.5;
const double _recentRepetitionPenalty = 3.0;
const double _skipPenalty = 2.5;
const double _jitterWeight = 0.5;

/// Where each count stops making a difference. Sixty plays of an artist and
/// twenty-five of a record are "a lot" in a personal library; past that the
/// term is already full and further plays say nothing new.
const double _artistPlaysForFullMark = 60;
const double _albumPlaysForFullMark = 25;
const double _likesForFullMark = 5;
const double _completionsForFullMark = 20;

/// A record halves in freshness every month, so something imported this week
/// is loud, last month's is half as loud, and last year's is silent without
/// ever having been cut off on a particular day.
const double _arrivalHalfLifeDays = 30;

/// How long a record stays "just played". A fortnight is roughly the point
/// where putting an album on again feels like a choice rather than a repeat.
const double _repetitionWindowDays = 14;

/// The score a pick has to clear to be worth showing.
///
/// Set above what the jitter alone can produce ([_jitterWeight] tops out at
/// 0.5) so that no album is ever suggested purely because the dice landed well
/// on it. Something has to be true about a record — somebody played it, hearted
/// part of it, finished it, or it has just arrived — before it is offered.
const double _baselineScore = 1.0;

class _ScoredAlbum {
  const _ScoredAlbum(this.album, this.score);

  final Album album;
  final double score;
}

double _score(
  Album album, {
  required Map<String, int> artistPlays,
  required DateTime now,
  required int day,
}) {
  var albumPlays = 0;
  var likes = 0;
  var completions = 0;
  var skips = 0;
  DateTime? lastPlayed;
  for (final Track track in album.tracks) {
    albumPlays += track.playCount;
    completions += track.completedCount;
    skips += track.skipCount;
    if (track.liked) likes++;
    final played = track.lastPlayed;
    if (played != null && (lastPlayed == null || played.isAfter(lastPlayed))) {
      lastPlayed = played;
    }
  }

  // The album's artist, read off its own tracks rather than off `Album.artist`.
  // That field is a display string; `artistKey` is the normalised form
  // `groupIntoArtists` buckets by, and the two must agree or the lookup silently
  // misses for every artist whose tags differ in case or whitespace.
  final artistKey = album.tracks.first.artistKey;

  final artistAffinity =
      _saturate(artistPlays[artistKey] ?? 0, _artistPlaysForFullMark);
  final albumAffinity = _saturate(albumPlays, _albumPlaysForFullMark);
  final liked = _saturate(likes, _likesForFullMark);
  final completed = _saturate(completions, _completionsForFullMark);

  final arrival = math.pow(
    0.5,
    _daysBetween(album.dateAdded, now) / _arrivalHalfLifeDays,
  ).toDouble();

  // Full penalty for something played this minute, fading to nothing at the
  // edge of the window. A flat "played in the last fortnight" flag was the
  // first version and it behaved worse than no term at all: an album crossed
  // the fourteen-day line and jumped the length of the shelf overnight.
  final sinceLastPlay =
      lastPlayed == null ? null : _daysBetween(lastPlayed, now);
  final repetition = sinceLastPlay == null || sinceLastPlay >= _repetitionWindowDays
      ? 0.0
      : 1 - (sinceLastPlay / _repetitionWindowDays);

  // Skips against skips *plus* plays rather than against plays alone. The plain
  // ratio divides by zero for a record nobody has finished, and it is unbounded
  // above, so one album could out-weigh every positive term put together.
  final attempts = skips + albumPlays;
  final skipRate = attempts == 0 ? 0.0 : skips / attempts;

  return _artistAffinityWeight * artistAffinity +
      _albumAffinityWeight * albumAffinity +
      _likedWeight * liked +
      _arrivalWeight * arrival +
      _completionWeight * completed -
      _recentRepetitionPenalty * repetition -
      _skipPenalty * skipRate +
      _jitterWeight * _jitter(album.key, day);
}

/// A count on a 0..1 scale where [fullMark] is as high as it is worth counting.
///
/// Logarithmic rather than linear so that the tenth play of a record matters
/// much less than the second — which is how people actually differ from each
/// other about their own music, and which stops the one album somebody left on
/// repeat all summer from being the only thing this ever suggests.
double _saturate(num value, double fullMark) {
  if (value <= 0) return 0;
  return (math.log(1 + value) / math.log(1 + fullMark)).clamp(0.0, 1.0);
}

/// Whole and fractional days from [earlier] to [now], never negative.
///
/// Clamped at zero because clocks move backwards — a phone correcting itself
/// after a flight leaves rows stamped in the future, and a negative age would
/// otherwise turn the arrival term into a number greater than one.
double _daysBetween(DateTime earlier, DateTime now) {
  final minutes = now.difference(earlier).inMinutes;
  return minutes <= 0 ? 0 : minutes / (60 * 24);
}

/// The day the shelf is being drawn on, as the reader's calendar has it.
///
/// Local rather than an epoch-day count in UTC, because the shelf should turn
/// over at the reader's own midnight. A UTC day boundary reshuffles the home
/// screen mid-evening for half the world.
int _calendarDay(DateTime now) => now.year * 10000 + now.month * 100 + now.day;

/// A stable number in 0..1 for this album on this day.
///
/// Hand-rolled rather than `Object.hash` or `String.hashCode`: those are only
/// promised to be consistent within a single run of a program, and this one has
/// to be consistent between two runs a second apart on the same day — otherwise
/// the shelf reshuffles every time the app is reopened, which is precisely the
/// slot machine the jitter exists to avoid. The arithmetic stays well inside
/// the range every Dart target represents exactly, so two devices agree.
///
/// The day leads the string and the album key follows, which is not
/// cosmetic — it is the difference between this working and not. With the day
/// appended instead, moving from one date to the next changes only the last
/// character, which shifts every album's hash by the same amount and leaves the
/// shelf in precisely the order it was in yesterday. Fed in first, that change
/// is stirred through every character after it and the whole shelf turns over.
double _jitter(String albumKey, int day) {
  var hash = 17;
  for (final unit in '$day@$albumKey'.codeUnits) {
    hash = (hash * 31 + unit) & 0x3fffffff;
  }
  return (hash % 1000) / 1000;
}

// ---------------------------------------------------------------------------
// Provenance
// ---------------------------------------------------------------------------

/// Which library holds this album, phrased for the screen.
///
/// Resolved off [Track.originDeviceId] against [MusicLibrary.id], which is the
/// same identity `groupTracksBySource` buckets by. That function is not called
/// here and the difference is worth stating: it needs a `MobileController` to
/// resolve a device per row, and it deliberately answers "held here" ahead of
/// "belongs to" so that a downloaded copy reads as this phone's. Both are right
/// for a list of songs and wrong for this. A pick is a suggestion about a
/// *record*, and the interesting thing to say about a record is whose shelf it
/// came off — a phone that has quietly cached four of the twelve tracks has not
/// made it this phone's album.
String _provenanceFor(Album album, Map<String, MusicLibrary> byId) {
  final counts = <String, int>{};
  for (final Track track in album.tracks) {
    final origin = track.originDeviceId;
    // Null or naming a library this phone no longer knows both mean the same
    // thing to a reader: it is here. Null is what the computer writes for its
    // own files and what a row written before multi-device pairing carries, and
    // an id with no library behind it has nothing left to name — "From a
    // computer you unpaired last week" is not a place anybody can go.
    final id = origin == null || !byId.containsKey(origin)
        ? MusicLibrary.thisDeviceId
        : origin;
    counts.update(id, (total) => total + 1, ifAbsent: () => 1);
  }

  final ids = counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      if (byCount != 0) return byCount;
      // A genuine split down the middle — six tracks here, six on a computer —
      // reads as this phone's, because the copy that plays with everything else
      // switched off is the one worth naming. Failing that, the id, so the
      // sentence never depends on track order.
      if (a == MusicLibrary.thisDeviceId) return -1;
      if (b == MusicLibrary.thisDeviceId) return 1;
      return a.compareTo(b);
    });

  return _label(byId[ids.first]);
}

/// The clause for one library.
///
/// "On" for this phone and "From" for everything else, because the preposition
/// is the whole point: one of these is where you are and the rest are places
/// the music is coming to you from. A plugin's catalogue takes the same "From"
/// as a paired computer and there is deliberately no branch on
/// [MusicLibrary.isPluginLibrary] — "From YouTube" and "From Alex's Library"
/// are the same sentence about the same kind of fact, and singling out plugins
/// would be the app editorialising about where somebody's music ought to come
/// from.
String _label(MusicLibrary? library) {
  // No library in the list claims to be this phone. Only reachable if a caller
  // hands in a partial list, and the honest answer is still that the music is
  // here, just without a name to put on it.
  if (library == null) return 'On this device';
  if (library.isOnThisDevice) return 'On ${_asMidSentence(library.name)}';
  return 'From ${library.name}';
}

/// The device's own name, fit to follow a preposition.
///
/// The phone's library is named after the device — "This iPhone" as the setup
/// screen writes it — and "On This iPhone" reads as a proper noun somebody
/// forgot to check. Only the leading "This" is touched: every other name in the
/// list belongs to a person or a machine and is theirs to capitalise.
String _asMidSentence(String name) =>
    name.startsWith('This ') ? 'this ${name.substring(5)}' : name;
