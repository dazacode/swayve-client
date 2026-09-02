/// Ranking records somebody already has, so Home can ask *dig something up?*
/// without ever claiming to know what they would like.
///
/// This is not a recommender and it must never be dressed as one. It does not
/// model taste, it has no notion of what two records have in common, and it
/// cannot introduce anything: every album or track it can possibly return is
/// one the person is already able to press play on, out of a library they
/// built or a source they connected themselves. What it does is arithmetic on
/// facts about their *own* listening — how often they played this artist, how
/// often they played this record, which songs on it they hearted, when it
/// arrived, which songs they let run to the end, which they skipped, how
/// recently anything in its genre or era came round, how much of the record
/// is still sitting unplayed, and how recently the whole thing came round
/// again. That is the entire model. There is nothing underneath it that
/// understands music.
///
/// Saying so matters here more than it would elsewhere, because the shape of
/// this file is exactly the shape of the thing the rest of the app has refused
/// to build. Home's own doc comment — *no recommendations, no discovery, this
/// is a library the user already owns* — and the note over `_RecentlyAdded` are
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
/// This now surfaces more than one album, and the reasoning that keeps that
/// from becoming the recommendation wall this file argues against is the same
/// reasoning as everywhere else in it: bounded, and honest about each row.
/// [digCandidates] hands back at most `shelfSize` picks (three, by default) —
/// not a scroll, not an infinite feed, a shelf you could point at and count on
/// one hand — and every one of those picks still carries its own provenance.
/// A wall of "you might like" rows works by hiding where each one came from
/// behind a single unexplained heading; three capped rows that each say
/// plainly which shelf they came off are still just three facts, stated
/// plainly, three times. The count changed; the honesty requirement did not.
///
/// A pick can now be a whole album ([AlbumPick]) or a single track on one
/// ([TrackPick]). A track-level pick is still a fact rather than an inference
/// — "you have this record and you have not played this particular song on
/// it" is exactly as countable as "you have not played this record at all",
/// which is the thing [digCandidates] has always been willing to say. It is
/// offered, rather than the whole album, only when the facts say the album
/// itself is not really the honest unit to point at — see the doc comment on
/// [_shouldSurfaceTrack] for the exact condition and why it is drawn there.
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
/// * **The genre/era gap** answers a different question than arrival recency
///   does. Arrival asks "what's new"; this asks "what corner of the library
///   have I been away from" — a person who has spent a month on one artist's
///   discography has not touched jazz, or the eighties, in that time, whether
///   or not anything jazz or eighties-dated arrived recently. See the doc
///   comment on [_genreGapWeight] for how the bucket and the decay are built.
/// * **Unplayed-track density** rewards a record where most of the songs have
///   never been played, because "you own this and have barely started it" is
///   as countable a fact as any other in this sum, and it is often a truer
///   answer to "what's worth digging up" than a record's raw play count is.
///   See [_unplayedDensityWeight] for how it also decides whether a pick
///   surfaces as a whole album or as one specific song.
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
/// rather than draw a heading over a gap. [digCandidatesForArtist] declines on
/// its own, smaller terms — see [minimumArtistAlbumsToDig] — because twenty
/// albums is not a bar one artist's own discography can sensibly be asked to
/// clear.
library;

import 'dart:math' as math;

import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';

/// One thing worth suggesting, and where the person can already reach it.
///
/// Sealed rather than a single class carrying a nullable track, because the
/// two shapes answer different questions on screen — "open this album" versus
/// "open this album, cued to this song" — and a nullable field would leave
/// every reader re-deriving which one it was looking at from whether the
/// field happened to be set.
sealed class DiscoveryPick {
  const DiscoveryPick({required this.provenance});

  /// Where this record lives, as a finished clause ready to sit under the
  /// title: "From Alex's Library", "From YouTube", "On this iPhone".
  ///
  /// Required rather than optional, and a sentence rather than a library id,
  /// because provenance is the promise this whole module rests on. A suggestion
  /// with no source attached is indistinguishable from a recommendation
  /// conjured out of nothing, and the moment one of these rows can be drawn
  /// without saying where it came from, some layout will draw it that way.
  /// Every subclass carries it for the same reason and inherits nothing that
  /// waives it.
  final String provenance;
}

/// A whole album worth suggesting.
///
/// The ordinary shape of a pick, and still the only shape most of the time —
/// see [_shouldSurfaceTrack] for the narrow condition that produces a
/// [TrackPick] instead.
class AlbumPick extends DiscoveryPick {
  const AlbumPick({required this.album, required super.provenance});

  final Album album;
}

/// One specific, unplayed song on an album worth suggesting.
///
/// Not a smaller, riskier claim than [AlbumPick] — a different and equally
/// countable one. "You have this record and have not played this song on it"
/// is exactly as verifiable in ten seconds as anything else this file scores
/// on; it is simply a fact about one track rather than about twelve. [album]
/// travels alongside [track] rather than being looked up from it, because the
/// screen this feeds needs the album's own artwork and its own place to
/// navigate to — a pick that named only the song would leave the caller
/// re-deriving the record it belongs to.
class TrackPick extends DiscoveryPick {
  const TrackPick({
    required this.track,
    required this.album,
    required super.provenance,
  });

  final Track track;
  final Album album;
}

/// How many albums a library needs before this will offer an opinion.
///
/// Public because it is a product boundary rather than an implementation
/// detail: a caller deciding whether to lay out the section at all is asking
/// the same question, and should ask it in the same words.
const int minimumAlbumsToDig = 20;

/// How many albums one artist's own discography needs, and what has to be
/// true about it, before [digCandidatesForArtist] will offer an opinion.
///
/// [minimumAlbumsToDig] is a statement about a whole library being large
/// enough that a pick reads as chosen rather than as "the only handful of
/// things you own" — twenty is out of reach for almost every single artist's
/// own catalogue, so reusing it here would silence this function for nearly
/// everybody it exists to serve. The question this floor answers is a
/// narrower one: is there enough here to have an opinion about *this artist
/// specifically*. Two albums is the least "dig something up" can mean scoped
/// to one artist — with one there is nothing to dig past, only the record
/// already open — and at least one of the two has to still hold a track with
/// a zero play count, because an artist whose entire discography has already
/// been played through has nothing left to surface that the library screen
/// is not already showing in full.
const int minimumArtistAlbumsToDig = 2;

/// Ranked picks worth suggesting, best first. Empty when the library is too
/// thin to have an honest opinion.
///
/// [libraries] is every source currently visible, this phone included, and is
/// handed in rather than fetched for the reason `groupTracksBySource` gives:
/// composing that list counts tracks, so a function that rebuilt it per album
/// would walk the whole library once per album.
///
/// [limit] and [shelfSize] answer two different questions. [limit] is how many
/// albums get ranked and scored at all — the pool the shelf is drawn from —
/// and stays the wider of the two so that the diversity pass below has
/// somewhere to draw an alternative from. [shelfSize] is how many picks
/// actually come back, and is the number Home is expected to lay out: three
/// capped rows, not a pool's worth.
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
  int shelfSize = 3,
}) {
  if (limit <= 0 || shelfSize <= 0) return const [];
  if (albums.length < minimumAlbumsToDig) return const [];

  final ranked = _rankAlbums(albums, now: now).take(limit).toList();
  if (ranked.isEmpty) return const [];

  final byId = {for (final library in libraries) library.id: library};
  final pool = [
    for (final entry in ranked)
      _RankedPick(_buildPick(entry, byId), entry.score),
  ];
  return _diversify(pool, shelfSize);
}

/// Ranked picks from one artist's own albums, best first.
///
/// [albums] is expected to already be scoped to a single artist — this
/// function does no artist filtering of its own, in the same way
/// [digCandidates] does no library filtering of its own. It shares
/// [_rankAlbums] and every helper below it with [digCandidates]; the only
/// things that differ are the floor a discography has to clear (see
/// [minimumArtistAlbumsToDig]) and that there is no separate ranking-pool
/// size, because an artist's own catalogue rarely needs one — [limit] is both
/// how many albums get ranked and how many picks come back.
List<DiscoveryPick> digCandidatesForArtist({
  required List<Album> albums,
  required List<MusicLibrary> libraries,
  required DateTime now,
  int limit = 3,
}) {
  if (limit <= 0) return const [];
  if (albums.length < minimumArtistAlbumsToDig) return const [];
  final hasUnplayedTrack = albums.any(
    (album) => album.tracks.any((track) => track.playCount == 0),
  );
  if (!hasUnplayedTrack) return const [];

  final ranked = _rankAlbums(albums, now: now);
  if (ranked.isEmpty) return const [];

  final byId = {for (final library in libraries) library.id: library};
  final pool = [
    for (final entry in ranked)
      _RankedPick(_buildPick(entry, byId), entry.score),
  ];
  return _diversify(pool, limit);
}

// ---------------------------------------------------------------------------
// Ranking
// ---------------------------------------------------------------------------

/// Every album in [albums] that clears [_baselineScore], scored and sorted
/// best first. Shared by [digCandidates] and [digCandidatesForArtist] so the
/// two never drift into scoring the same facts two different ways.
List<_ScoredAlbum> _rankAlbums(List<Album> albums, {required DateTime now}) {
  // Counted once across the whole list handed in, for the same reason a
  // single pass built [artistPlays] before this file grew a second map: both
  // terms that read these ask about more than the one album currently being
  // scored, so rebuilding either map inside the scoring loop would make this
  // quadratic in the number of albums for no benefit.
  final artistPlays = <String, int>{};
  final bucketLastPlayed = <String, DateTime>{};
  for (final album in albums) {
    for (final track in album.tracks) {
      artistPlays.update(
        track.artistKey,
        (total) => total + track.playCount,
        ifAbsent: () => track.playCount,
      );
      final bucket = _genreBucketFor(track);
      final played = track.lastPlayed;
      if (bucket != null && played != null) {
        final existing = bucketLastPlayed[bucket];
        if (existing == null || played.isAfter(existing)) {
          bucketLastPlayed[bucket] = played;
        }
      }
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
    final entry = _score(
      album,
      artistPlays: artistPlays,
      bucketLastPlayed: bucketLastPlayed,
      now: now,
      day: day,
    );
    if (entry.score < _baselineScore) continue;
    scored.add(entry);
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
  return scored;
}

/// Turns one scored album into the pick a screen actually draws, choosing
/// between [AlbumPick] and [TrackPick] via [_shouldSurfaceTrack].
DiscoveryPick _buildPick(_ScoredAlbum entry, Map<String, MusicLibrary> byId) {
  final provenance = _provenanceFor(entry.album, byId);
  if (_shouldSurfaceTrack(entry)) {
    final track = _firstUnplayedTrack(entry.album);
    if (track != null) {
      return TrackPick(
        track: track,
        album: entry.album,
        provenance: provenance,
      );
    }
  }
  return AlbumPick(album: entry.album, provenance: provenance);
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

/// How much the genre/era gap and the unplayed-track density each count for.
///
/// Set at the same weight as [_likedWeight] and [_completionWeight] — the
/// second tier, below the two affinity terms that define "you like this" and
/// above the jitter that only breaks ties. Both are secondary signals in
/// exactly that sense: neither should be able to drag a record nobody has
/// ever pressed play on above one somebody plays constantly, but both should
/// be able to matter, which a jitter-sized weight would not let them do. Kept
/// equal to each other on purpose, because there is no honest argument that a
/// quiet genre matters more than a quiet half of a record or the other way
/// round — either would be picking a winner this file has no basis to pick.
const double _genreGapWeight = 1.5;
const double _unplayedDensityWeight = 1.5;

const double _artistPlaysForFullMark = 60;
const double _albumPlaysForFullMark = 25;
const double _likesForFullMark = 5;
const double _completionsForFullMark = 20;

/// A record halves in freshness every month, so something imported this week
/// is loud, last month's is half as loud, and last year's is silent without
/// ever having been cut off on a particular day.
const double _arrivalHalfLifeDays = 30;

/// How long a genre or era bucket stays "recently visited", in the same
/// half-life shape [_arrivalHalfLifeDays] uses for arrival.
///
/// Longer than arrival's month, and deliberately so: how recently something
/// was *added* and how recently a whole pocket of the library was *played*
/// move on different clocks. A person's rotation turns over inside a month —
/// that is what arrival is tuned to — but which broad corner of their library
/// they have been in shifts on a slower, more seasonal cadence. A fortnight
/// away from one genre is nothing; six weeks is closer to the point where
/// there is honestly something to say about the gap.
const double _genreGapHalfLifeDays = 45;

/// How long a record stays "just played". A fortnight is roughly the point
/// where putting an album on again feels like a choice rather than a repeat.
const double _repetitionWindowDays = 14;

/// The fraction of a record's tracks that has to sit at a zero play count
/// before [_shouldSurfaceTrack] will even consider naming one specific song
/// instead of the whole album.
///
/// Half, because that is the point past which "most of this record is
/// unplayed" stops being an exaggeration. Below half, most of the songs on
/// the record have already been heard, and pointing at one specific unplayed
/// track would be overstating how little has been explored — the honest
/// pick at that point is still the whole album. At or above half, "you have
/// this and have barely started it" is a claim the tracklist itself backs up.
const double _trackPickUnplayedFractionThreshold = 0.5;

/// How many *played* tracks a record needs before a high unplayed fraction is
/// allowed to turn into a [TrackPick].
///
/// A record nobody has played at all is not "half-explored", it is brand new
/// to this listener, and [_arrivalWeight] is already the term that speaks for
/// that case — surfacing a single track off it would be re-stating arrival
/// recency in a more specific costume. Two plays is the least that can support
/// "this person has actually been into this record and stalled partway
/// through it" rather than "this person has not started it yet", which is why
/// the floor sits at two rather than at one or at zero.
const int _trackPickMinimumPlayedTracks = 2;

/// The score a pick has to clear to be worth showing.
///
/// Set above what the jitter alone can produce ([_jitterWeight] tops out at
/// 0.5) so that no album is ever suggested purely because the dice landed well
/// on it. Something has to be true about a record — somebody played it, hearted
/// part of it, finished it, or it has just arrived — before it is offered.
const double _baselineScore = 1.0;

/// How close two picks' scores have to be before the source-variety pass in
/// [_diversify] will treat them as interchangeable.
///
/// Set comfortably above [_jitterWeight]'s own 0.5 ceiling, so two picks whose
/// only real difference is which way today's jitter happened to fall read as
/// tied — which is the case this pass exists to catch, since ordering two
/// picks by a coin flip and then insisting on that exact order over source
/// variety would be taking the jitter more seriously than it deserves. Still
/// well under the weight of any single counted term (every one of them is at
/// least 1.5), so two picks that differ because of an actual fact — a play
/// count, a like, a skip — are never waved through as a tie.
const double _nearTieEpsilon = 0.6;

class _ScoredAlbum {
  const _ScoredAlbum(
    this.album,
    this.score, {
    required this.unplayedFraction,
    required this.playedTrackCount,
  });

  final Album album;
  final double score;

  /// Fraction of [album]'s tracks with a zero play count. Feeds both the
  /// unplayed-density term in [_score] and the [TrackPick] decision in
  /// [_shouldSurfaceTrack].
  final double unplayedFraction;

  /// How many of [album]'s tracks have been played at least once. See
  /// [_trackPickMinimumPlayedTracks].
  final int playedTrackCount;
}

_ScoredAlbum _score(
  Album album, {
  required Map<String, int> artistPlays,
  required Map<String, DateTime> bucketLastPlayed,
  required DateTime now,
  required int day,
}) {
  var albumPlays = 0;
  var likes = 0;
  var completions = 0;
  var skips = 0;
  var unplayedCount = 0;
  DateTime? lastPlayed;
  for (final Track track in album.tracks) {
    albumPlays += track.playCount;
    completions += track.completedCount;
    skips += track.skipCount;
    if (track.liked) likes++;
    if (track.playCount == 0) unplayedCount++;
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

  final artistAffinity = _saturate(
    artistPlays[artistKey] ?? 0,
    _artistPlaysForFullMark,
  );
  final albumAffinity = _saturate(albumPlays, _albumPlaysForFullMark);
  final liked = _saturate(likes, _likesForFullMark);
  final completed = _saturate(completions, _completionsForFullMark);

  final arrival = math
      .pow(0.5, _daysBetween(album.dateAdded, now) / _arrivalHalfLifeDays)
      .toDouble();

  // Full penalty for something played this minute, fading to nothing at the
  // edge of the window. A flat "played in the last fortnight" flag was the
  // first version and it behaved worse than no term at all: an album crossed
  // the fourteen-day line and jumped the length of the shelf overnight.
  final sinceLastPlay = lastPlayed == null
      ? null
      : _daysBetween(lastPlayed, now);
  final repetition =
      sinceLastPlay == null || sinceLastPlay >= _repetitionWindowDays
      ? 0.0
      : 1 - (sinceLastPlay / _repetitionWindowDays);

  // Skips against skips *plus* plays rather than against plays alone. The plain
  // ratio divides by zero for a record nobody has finished, and it is unbounded
  // above, so one album could out-weigh every positive term put together.
  final attempts = skips + albumPlays;
  final skipRate = attempts == 0 ? 0.0 : skips / attempts;

  // The genre/era gap: bucketed the same way the pre-pass in [_rankAlbums]
  // bucketed every track it fed into [bucketLastPlayed], and read off the
  // album's first track for the same reason `artistKey` is a few lines up —
  // an album does not really have one genre of its own to ask, and picking
  // the lead track's answer is more honest than inventing a second way to
  // summarise a record that could disagree with itself track to track. No
  // bucket — no genre and no year on that track — contributes nothing rather
  // than guessing at one; see [_genreBucketFor].
  final bucket = _genreBucketFor(album.tracks.first);
  double genreGap;
  if (bucket == null) {
    genreGap = 0.0;
  } else {
    final bucketPlayed = bucketLastPlayed[bucket];
    if (bucketPlayed == null) {
      // Nothing anywhere in the given albums has ever been played in this
      // bucket. That is the largest gap this term can describe, so it is
      // worth the full bonus rather than an undefined one.
      genreGap = 1.0;
    } else {
      final daysSince = _daysBetween(bucketPlayed, now);
      final bucketFreshness = math
          .pow(0.5, daysSince / _genreGapHalfLifeDays)
          .toDouble();
      // Inverted from arrival's shape rather than copied outright: arrival
      // rewards a small gap (freshly added), this rewards a large one
      // (nothing in the bucket played for a while), so the freshness curve is
      // subtracted from one rather than used directly.
      genreGap = 1 - bucketFreshness;
    }
  }

  final unplayedFraction = unplayedCount / album.tracks.length;
  final playedTrackCount = album.tracks.length - unplayedCount;

  // Gated on having at least one played track, same as the [TrackPick]
  // decision this term also feeds is gated on [_trackPickMinimumPlayedTracks]
  // played tracks: a record nobody has ever pressed play on is not "half
  // explored", it is brand new to this listener, and [_arrivalWeight] is
  // already the term that speaks for that. Without this gate, every untouched
  // album in a library — the exact records [minimumAlbumsToDig] and
  // [_baselineScore] exist to keep silent — would earn the full density bonus
  // for free, since a never-played album is trivially 100% unplayed.
  final unplayedDensity = playedTrackCount > 0 ? unplayedFraction : 0.0;

  final total =
      _artistAffinityWeight * artistAffinity +
      _albumAffinityWeight * albumAffinity +
      _likedWeight * liked +
      _arrivalWeight * arrival +
      _completionWeight * completed -
      _recentRepetitionPenalty * repetition -
      _skipPenalty * skipRate +
      _genreGapWeight * genreGap +
      _unplayedDensityWeight * unplayedDensity +
      _jitterWeight * _jitter(album.key, day);

  return _ScoredAlbum(
    album,
    total,
    unplayedFraction: unplayedFraction,
    playedTrackCount: playedTrackCount,
  );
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

/// Which genre-or-era bucket [track] counts toward, for the gap term in
/// [_score] and the pre-pass in [_rankAlbums].
///
/// Genre wins when it is there, because a tagged genre is a stated fact and a
/// release year is a proxy for one. Falling back to the decade rather than the
/// exact year keeps the bucket coarse enough to actually go quiet and loud
/// again — a per-year bucket would rarely see two tracks in the whole of a
/// personal library, which would make "nothing in this bucket has been played"
/// the default answer for almost everything rather than a real signal. A track
/// with neither a genre nor a year has nothing this term can honestly bucket it
/// under, and returns null rather than a guess — see [_score], where a null
/// bucket contributes nothing.
String? _genreBucketFor(Track track) {
  final genre = track.genre?.trim();
  if (genre != null && genre.isNotEmpty) return 'genre:${genre.toLowerCase()}';
  final year = track.year;
  if (year == null) return null;
  final decade = (year ~/ 10) * 10;
  return 'decade:$decade';
}

/// Whether [entry] should surface as a [TrackPick] naming one song rather
/// than as an [AlbumPick] naming the whole record.
///
/// All three conditions have to hold, and each rules out a different way this
/// could be dishonest:
///
/// * [_ScoredAlbum.unplayedFraction] has to clear
///   [_trackPickUnplayedFractionThreshold] — most of the record has to
///   actually be unplayed, or naming one song overstates how little of it has
///   been heard.
/// * [_ScoredAlbum.playedTrackCount] has to clear
///   [_trackPickMinimumPlayedTracks] — this has to be a record the person has
///   genuinely been into and stalled on, not one they have not started, which
///   [_arrivalWeight] already speaks for.
/// * The record has to be weak *without* the unplayed-density term — score
///   minus its own contribution from that term must fall under
///   [_baselineScore]. This is the condition that actually answers "is a
///   single song the honest unit here": if the record would have cleared the
///   bar on its other merits — plays, likes, completions — then whatever is
///   pulling it onto the shelf is bigger than "half of it sits unplayed", and
///   the honest pick is still the whole album. Only when the density term is
///   the thing doing the work does naming the specific unplayed song, instead
///   of the record it sits on, tell the truer story.
bool _shouldSurfaceTrack(_ScoredAlbum entry) {
  if (entry.unplayedFraction < _trackPickUnplayedFractionThreshold) {
    return false;
  }
  if (entry.playedTrackCount < _trackPickMinimumPlayedTracks) return false;
  final withoutDensityTerm =
      entry.score - _unplayedDensityWeight * entry.unplayedFraction;
  return withoutDensityTerm < _baselineScore;
}

/// The specific unplayed track [_buildPick] names when [_shouldSurfaceTrack]
/// says to, or null for the album that has none — which [_shouldSurfaceTrack]
/// should already have ruled out, but a pick built off it must not crash if
/// it somehow has not.
///
/// Chosen by disc-then-track order via [compareTracksInAlbum] rather than by
/// any measure of "best" unplayed track, because there is no fact this file
/// is willing to score a single song by here — the whole point of this pick is
/// "you have not started this part of the record yet", and the first place on
/// the record that is still true is where the tracklist itself says it is.
Track? _firstUnplayedTrack(Album album) {
  final unplayed = album.tracks.where((track) => track.playCount == 0).toList()
    ..sort(compareTracksInAlbum);
  return unplayed.isEmpty ? null : unplayed.first;
}

// ---------------------------------------------------------------------------
// Source variety
// ---------------------------------------------------------------------------

/// A ranked pick paired with the score it was ranked on, which [AlbumPick]
/// and [TrackPick] do not carry themselves — a pick is a fact for the screen
/// to draw, not a number, and the score has no business surviving past the
/// ranking that produced it except here, where [_diversify] still needs it.
class _RankedPick {
  const _RankedPick(this.pick, this.score);

  final DiscoveryPick pick;
  final double score;
}

/// Reorders the front of [pool] so two adjacent picks rarely share the same
/// [DiscoveryPick.provenance], without ever changing which picks are in play.
///
/// This is a reorder, not a filter: it never drops a pick that made the cut on
/// score, and it never returns more or fewer than `min(shelfSize, pool.length)`
/// picks. What it does is notice when two picks that landed next to each other
/// are close enough in score to be a coin flip either way — see
/// [_nearTieEpsilon] — and, only then, swap one of them for a same-tier
/// alternative from further down [pool] that would break up the repeat. A
/// shelf that reads "From Alex's Library" three times running looks like it
/// only has one source to offer, even when the ranking that produced it was
/// perfectly fair; this is the fix for the look of that, not for the ranking
/// itself, which is why it only ever acts inside a tie.
///
/// Deliberately not a general constraint solver: each position is considered
/// once, left-to-right, against the one before it, and a swap candidate is
/// used at most once. A shelf this small does not need more than that, and a
/// solver that tried to jointly optimise every position would trade a rule
/// anyone can state in a sentence for one that has to be run to be understood.
List<DiscoveryPick> _diversify(List<_RankedPick> pool, int shelfSize) {
  if (pool.isEmpty || shelfSize <= 0) return const [];
  final size = math.min(shelfSize, pool.length);
  final selected = pool.take(size).toList();
  final claimed = <int>{};
  for (var i = 1; i < selected.length; i++) {
    if (selected[i].pick.provenance != selected[i - 1].pick.provenance) {
      continue;
    }
    for (var j = size; j < pool.length; j++) {
      if (claimed.contains(j)) continue;
      final candidate = pool[j];
      // `pool` is sorted best-score-first, so once a later candidate falls
      // more than the epsilon behind the pick it would replace, every
      // candidate after it is even further behind — nothing past this point
      // can still be a near tie.
      if (selected[i].score - candidate.score > _nearTieEpsilon) break;
      if (candidate.pick.provenance == selected[i - 1].pick.provenance) {
        continue;
      }
      selected[i] = candidate;
      claimed.add(j);
      break;
    }
  }
  return [for (final entry in selected) entry.pick];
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
