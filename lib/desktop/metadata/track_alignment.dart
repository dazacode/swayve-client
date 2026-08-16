/// Working out which file is which song, before anything is written.
///
/// ## The circular reasoning this replaces
///
/// Pairing used to be positional: our tracks sorted by their track numbers,
/// their tracks in release order, then `ours[i]` gets `theirs[i]`'s title. The
/// comment defending it said titles cannot be trusted "because the whole reason
/// someone reaches for this is that the titles are wrong" — which is true, and
/// is exactly why the *numbers* cannot be trusted either. A rip that lost its
/// titles lost its track numbers in the same accident. The old pairing sorted
/// by the metadata it was about to replace and then trusted that order, so on
/// the libraries this feature exists for it was assigning names at random and
/// reporting success.
///
/// It also silently mis-assigned whenever the counts agreed but the contents
/// did not: a release with a hidden track, a reissue with a bonus disc, a rip
/// missing track four. Every song after the gap took the name of the one
/// before it, and nothing anywhere said so.
///
/// ## What is trusted instead
///
/// The audio file. [Track.duration] is read from the file's own headers by the
/// scanner, not from a tag a tagger wrote — it is the one fact about a song
/// that survives every bad rip, every lost tag and every renamed folder. A
/// MusicBrainz release carries [ReleaseTrack.lengthMs] for the same songs.
/// Matching those two is evidence; matching index to index is an assumption.
///
/// Titles are used, but only when ours are worth anything: `titleNeedsWork`
/// already knows what a filename, an index and a shrug look like, and a title
/// that fails it contributes nothing rather than contributing noise. Track
/// numbers are a tie-break and never more, for the reason above.
///
/// ## What comes out
///
/// A pairing per file, with the evidence that produced it, and an honest
/// [AlignmentConfidence]. Anything that cannot be matched is *left alone* — the
/// caller writes album-level facts over it and keeps its title, which is the
/// difference between fixing eleven songs and damaging twelve.
library;

import 'dart:math' as math;

import '../../core/models/track.dart';
import 'library_health.dart';
import '../../core/metadata/musicbrainz.dart';

/// How much the evidence supports the pairing as a whole.
enum AlignmentConfidence {
  /// Every file matched, and matched on the file's own duration. This is a
  /// pressing we can name.
  certain,

  /// Everything matched, but some of it leaned on titles rather than on
  /// duration. Almost always right; worth showing before it is written.
  likely,

  /// Something did not line up: files with no match, songs on the release with
  /// no file, or two candidates too close to choose between. The caller must
  /// not write track-level facts on this without being told to.
  unsure,
}

/// One file, and the song on the release it turned out to be.
class TrackPairing {
  const TrackPairing({
    required this.track,
    required this.match,
    required this.score,
    required this.evidence,
  });

  final Track track;

  /// Null when nothing on the release could be matched to this file with any
  /// confidence. That is a real answer and the caller must respect it.
  final ReleaseTrack? match;

  /// What the evidence added up to. Zero for an unmatched file.
  final double score;

  /// Why, in words, for the review screen and for the note the caller returns.
  /// "3:42 against 3:42" is the sentence that makes this feature trustworthy.
  final String evidence;

  bool get isMatched => match != null;
}

/// The whole answer for one album.
class AlignmentResult {
  const AlignmentResult({
    required this.pairings,
    required this.unmatchedReleaseTracks,
    required this.confidence,
    required this.summary,
    required this.usedFallbackOrder,
  });

  /// One per file, in the order they were handed in.
  final List<TrackPairing> pairings;

  /// Songs on the release that no file could be matched to — a rip missing a
  /// track, or a release that is simply not this pressing.
  final List<ReleaseTrack> unmatchedReleaseTracks;

  final AlignmentConfidence confidence;

  /// One sentence naming what happened, for the interface to repeat.
  final String summary;

  /// True when there was no discriminating evidence anywhere and the release
  /// order was assumed. Never silently: this is what the old behaviour did
  /// always, and it is now both a last resort and a thing that has to be
  /// admitted to.
  final bool usedFallbackOrder;

  int get matchedCount => pairings.where((p) => p.isMatched).length;

  /// Whether the caller may write track titles without asking first.
  bool get isTrustworthy => confidence != AlignmentConfidence.unsure;
}

/// How far two durations may differ and still be the same recording.
///
/// MusicBrainz lengths come off the disc's own table of contents and agree with
/// a clean rip to well under a second. Two seconds absorbs a lossy encoder's
/// padding and a rip that trimmed silence; beyond twenty the two are simply not
/// the same performance, and a scoring curve that still gave them credit would
/// be inventing agreement.
const _exactWithin = Duration(seconds: 2);
const _differentBeyond = Duration(seconds: 20);

/// The floor a pairing must clear to be believed.
///
/// Calibrated so that duration alone is enough (a clean duration match scores
/// 1.0) and a title alone is enough (0.6), but a weak duration with nothing
/// behind it is not.
const _minScore = 0.55;

/// How much better the best candidate must be than the runner-up.
///
/// Two songs of the same length on one record is ordinary — an album of
/// three-minute pop songs has several. When the two best candidates are this
/// close the evidence genuinely does not distinguish them, and picking the
/// higher one would be the old behaviour wearing a better argument.
const _ambiguityMargin = 0.12;

/// Whether our numbering is complete enough to be evidence in its own right.
///
/// A single track number means nothing — it is wrong exactly as often as the
/// title beside it. But a *whole album* whose numbering is complete, has no
/// gaps, no duplicates, and covers precisely the positions the release lists is
/// a different claim: it says the tags came off something that knew what the
/// record was, even if the titles are filenames.
///
/// This is the difference between checking and assuming, and it is the only
/// thing the old positional pairing could have done and did not. It sorted by
/// track number and paired by index without ever asking whether the numbering
/// was complete, so a rip missing track four — where the numbers run
/// 1,2,3,5,6 — paired five files against the first five songs and renamed four
/// of them wrongly while reporting success.
bool _numberingLinesUp(List<Track> ours, List<ReleaseTrack> theirs) {
  if (ours.length != theirs.length) return false;

  ({int disc, int number})? key(int? disc, int? number) =>
      number == null ? null : (disc: disc ?? 1, number: number);

  final mine = <({int disc, int number})>{};
  for (final track in ours) {
    final k = key(track.discNumber, track.trackNumber);
    if (k == null) return false;
    // A duplicate is a numbering that cannot be a record.
    if (!mine.add(k)) return false;
  }

  final yours = <({int disc, int number})>{};
  for (final track in theirs) {
    final k = key(track.discNumber, track.position);
    if (k == null) return false;
    if (!yours.add(k)) return false;
  }

  return mine.length == yours.length && mine.containsAll(yours);
}

/// Matches [ours] against [theirs] using what the files themselves say.
AlignmentResult alignTracks(List<Track> ours, List<ReleaseTrack> theirs) {
  if (ours.isEmpty) {
    return AlignmentResult(
      pairings: const [],
      unmatchedReleaseTracks: theirs,
      confidence: AlignmentConfidence.unsure,
      summary: 'There are no songs here to match.',
      usedFallbackOrder: false,
    );
  }

  // Checked once for the whole album, not per pair: a numbering is either a
  // complete description of a record or it is noise, and one track number in
  // isolation cannot tell you which.
  final numbered = _numberingLinesUp(ours, theirs);

  // Every candidate pairing, scored. An album is a few dozen songs at the very
  // most, so the whole matrix is a few hundred comparisons — cheaper than the
  // one network request that fetched the tracklist.
  final candidates = <_Candidate>[];
  for (var i = 0; i < ours.length; i++) {
    for (var j = 0; j < theirs.length; j++) {
      final scored = _score(ours[i], theirs[j], numberingLinesUp: numbered);
      if (scored.score <= 0) continue;
      candidates.add(_Candidate(i, j, scored.score, scored.evidence));
    }
  }

  // An empty candidate list means one of two completely different things, and
  // telling them apart is the difference between a useful last resort and the
  // old bug wearing a disguise.
  //
  // Either there was nothing to compare — a release carrying no track lengths,
  // against files whose titles are all filenames — in which case assuming the
  // release's order is a guess, but it is the only move available and the
  // caller can be told what it is worth.
  //
  // Or there was plenty to compare and every comparison *failed*, which is not
  // an absence of evidence but a pile of it: this is not that record. Falling
  // back to the running order there would take a release the audio has just
  // ruled out and write it over the library anyway.
  final canCompareLengths = ours.any((t) => t.duration > Duration.zero) &&
      theirs.any((t) => t.length != null);
  final canCompareTitles = ours.any((t) => !titleNeedsWork(t));
  final hadSomethingToGoOn = canCompareLengths || canCompareTitles;

  if (candidates.isEmpty && !hadSomethingToGoOn) {
    return _fallbackToOrder(ours, theirs);
  }

  // Best first. Greedy rather than an optimal assignment, and the reason is
  // that the dominant signal is very discriminating: durations inside one album
  // are mostly distinct, so the best pair is almost always unambiguous and
  // greedy and optimal agree. Where they would disagree is precisely where two
  // candidates are within [_ambiguityMargin] of each other — and there the
  // right answer is not a cleverer algorithm, it is to say so.
  candidates.sort((a, b) => b.score.compareTo(a.score));

  final matchFor = List<_Candidate?>.filled(ours.length, null);
  final takenTheirs = <int>{};
  var ambiguous = false;

  for (final candidate in candidates) {
    if (matchFor[candidate.ours] != null) continue;
    if (takenTheirs.contains(candidate.theirs)) continue;

    // Is anything else nearly as good a claim on either side?
    final rival = candidates.firstWhere(
      (other) =>
          other != candidate &&
          (other.ours == candidate.ours || other.theirs == candidate.theirs) &&
          matchFor[other.ours] == null &&
          !takenTheirs.contains(other.theirs) &&
          candidate.score - other.score < _ambiguityMargin,
      orElse: () => candidate,
    );
    if (!identical(rival, candidate)) ambiguous = true;

    matchFor[candidate.ours] = candidate;
    takenTheirs.add(candidate.theirs);
  }

  final pairings = <TrackPairing>[];
  var weakest = 1.0;
  for (var i = 0; i < ours.length; i++) {
    final candidate = matchFor[i];
    if (candidate == null || candidate.score < _minScore) {
      pairings.add(TrackPairing(
        track: ours[i],
        match: null,
        score: 0,
        evidence: 'Nothing on this release matches this file.',
      ));
      continue;
    }
    weakest = math.min(weakest, candidate.score);
    pairings.add(TrackPairing(
      track: ours[i],
      match: theirs[candidate.theirs],
      score: candidate.score,
      evidence: candidate.evidence,
    ));
  }

  final matched = pairings.where((p) => p.isMatched).length;
  final leftOver = [
    for (var j = 0; j < theirs.length; j++)
      if (!takenTheirs.contains(j) ||
          !pairings.any((p) => identical(p.match, theirs[j])))
        theirs[j],
  ];

  final confidence = _judge(
    total: ours.length,
    matched: matched,
    leftOver: leftOver.length,
    weakest: weakest,
    ambiguous: ambiguous,
  );

  return AlignmentResult(
    pairings: pairings,
    unmatchedReleaseTracks: leftOver,
    confidence: confidence,
    summary: _summarise(
      total: ours.length,
      matched: matched,
      leftOver: leftOver.length,
      confidence: confidence,
      ambiguous: ambiguous,
    ),
    usedFallbackOrder: false,
  );
}

AlignmentConfidence _judge({
  required int total,
  required int matched,
  required int leftOver,
  required double weakest,
  required bool ambiguous,
}) {
  if (matched < total || leftOver > 0 || ambiguous) {
    return AlignmentConfidence.unsure;
  }
  // Every file matched. Whether that is "certain" turns on what it matched
  // *on*: a full sweep carried by durations is a pressing we have identified,
  // while one carried by titles is a good guess about a record whose titles
  // were already fine.
  return weakest >= 0.95
      ? AlignmentConfidence.certain
      : AlignmentConfidence.likely;
}

String _summarise({
  required int total,
  required int matched,
  required int leftOver,
  required AlignmentConfidence confidence,
  required bool ambiguous,
}) {
  final songs = total == 1 ? 'song' : 'songs';
  if (confidence == AlignmentConfidence.certain) {
    return 'All $total $songs matched this release by length.';
  }
  if (confidence == AlignmentConfidence.likely) {
    return 'All $total $songs matched, some by title rather than by length.';
  }
  final parts = <String>[];
  if (matched < total) {
    final missed = total - matched;
    parts.add('$missed of $total ${missed == 1 ? 'file' : 'files'} could not '
        'be matched to anything on this release');
  }
  if (leftOver > 0) {
    parts.add('$leftOver ${leftOver == 1 ? 'song' : 'songs'} on the release '
        '${leftOver == 1 ? 'has' : 'have'} no file here');
  }
  if (ambiguous) {
    parts.add('two songs are too close in length to tell apart');
  }
  return '${parts.join(', ')}.'.replaceFirstMapped(
    RegExp('^.'),
    (m) => m[0]!.toUpperCase(),
  );
}

/// The old behaviour, kept only for the case where nothing else is possible.
AlignmentResult _fallbackToOrder(List<Track> ours, List<ReleaseTrack> theirs) {
  final pairs = math.min(ours.length, theirs.length);
  return AlignmentResult(
    pairings: [
      for (var i = 0; i < ours.length; i++)
        TrackPairing(
          track: ours[i],
          match: i < pairs ? theirs[i] : null,
          score: 0,
          evidence: i < pairs
              ? 'Assumed from the running order — nothing here could be checked.'
              : 'Nothing on this release matches this file.',
        ),
    ],
    unmatchedReleaseTracks: [
      for (var j = pairs; j < theirs.length; j++) theirs[j],
    ],
    confidence: AlignmentConfidence.unsure,
    summary: 'This release lists no track lengths and these files have no '
        'titles worth checking, so nothing could be verified. The running '
        'order is a guess.',
    usedFallbackOrder: true,
  );
}

/// One possible pairing and what it is worth.
class _Candidate {
  const _Candidate(this.ours, this.theirs, this.score, this.evidence);
  final int ours;
  final int theirs;
  final double score;
  final String evidence;
}

typedef _Scored = ({double score, String evidence});

/// What the evidence says about this file being this song.
_Scored _score(
  Track ours,
  ReleaseTrack theirs, {
  required bool numberingLinesUp,
}) {
  var score = 0.0;
  final reasons = <String>[];

  // 1. Duration, from the file's own headers. The only evidence here that no
  //    tagger can have got wrong.
  final theirLength = theirs.length;
  if (theirLength != null && ours.duration > Duration.zero) {
    final delta = (ours.duration - theirLength).abs();
    if (delta > _differentBeyond) {
      // Not the same recording. Nothing else can rescue this pairing, because
      // everything else is a string somebody typed.
      return (score: 0, evidence: '');
    }
    final durationScore = delta <= _exactWithin
        ? 1.0
        : 1 -
            (delta - _exactWithin).inMilliseconds /
                (_differentBeyond - _exactWithin).inMilliseconds;
    score += durationScore;
    reasons.add(delta <= _exactWithin
        ? '${_mmss(ours.duration)} against ${_mmss(theirLength)}'
        : '${_mmss(ours.duration)} against ${_mmss(theirLength)}, '
            '${delta.inSeconds}s apart');
  }

  // 2. The title, but only when ours is worth reading. A library of
  //    `01_track01.mp3` has titles that would match everything equally badly,
  //    and scoring them would turn noise into a decision.
  if (!titleNeedsWork(ours)) {
    final similarity = _similarity(ours.title, theirs.title);
    if (similarity >= 0.85) {
      score += 0.6 * similarity;
      reasons.add('the title already matches');
    } else if (similarity >= 0.6) {
      score += 0.3 * similarity;
      reasons.add('a similar title');
    }
  }

  // 3. The numbering. On its own it is a tie-break and nothing more, because a
  //    single track number is wrong exactly as often as the title beside it.
  //    But when the album's numbering has been checked and found complete —
  //    every position present, none twice, and exactly the ones the release
  //    lists — it is a real claim about the record and can carry a pairing by
  //    itself. That check is what the old positional code never made.
  if (ours.trackNumber != null && ours.trackNumber == theirs.position) {
    if (numberingLinesUp) {
      score += 0.6;
      reasons.add('the numbering on this album is complete and matches');
    } else {
      score += 0.15;
      if (score >= _minScore) reasons.add('same track number');
    }
  }
  if (ours.discNumber != null && ours.discNumber == theirs.discNumber) {
    score += 0.05;
  }

  if (score <= 0) return (score: 0, evidence: '');
  return (
    score: score,
    evidence: reasons.isEmpty ? 'Weak evidence.' : '${reasons.join(', ')}.',
  );
}

/// `3:42`, which is how a person reads a duration.
String _mmss(Duration value) {
  final minutes = value.inMinutes;
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

/// How alike two titles are, from 0 to 1.
///
/// Normalised first, because the differences that matter to a person are not
/// the ones that matter to a string: case, punctuation and the gap between
/// `Don't` and `Dont` are all noise here, while `Intro` against `Interlude` is
/// not.
double _similarity(String a, String b) {
  final left = _normalise(a);
  final right = _normalise(b);
  if (left.isEmpty || right.isEmpty) return 0;
  if (left == right) return 1;

  final distance = _levenshtein(left, right);
  final longest = math.max(left.length, right.length);
  return math.max(0, 1 - distance / longest);
}

String _normalise(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\s]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Plain Levenshtein over two rows, which is all the memory it needs.
///
/// Titles are a few dozen characters and an album is a few dozen titles, so the
/// whole grid for one album is smaller than a single decoded cover.
int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  var previous = List<int>.generate(b.length + 1, (i) => i);
  var current = List<int>.filled(b.length + 1, 0);

  for (var i = 0; i < a.length; i++) {
    current[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      current[j + 1] = math.min(
        math.min(current[j] + 1, previous[j + 1] + 1),
        previous[j] + cost,
      );
    }
    final swap = previous;
    previous = current;
    current = swap;
  }
  return previous[b.length];
}
