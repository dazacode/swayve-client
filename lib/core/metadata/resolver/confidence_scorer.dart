/// Scoring how well one [MetadataCandidate] answers one [MetadataQuery].
///
/// Implements the spec's §9 weighting: title 30%, artist 25%, duration 20%,
/// version 10%, album 5%, year 5%, other ids 5%. Each component scores 0–1
/// before its weight is applied, so the breakdown stays readable on its own
/// — useful for the confirm screen's "why did this match" line later.
library;

import '../../localization/search_text.dart';
import '../../utils/text_similarity.dart';
import 'metadata_candidate.dart';
import 'metadata_query.dart';
import 'normalization.dart';

/// A confidence bucket, per §9.
enum MatchTier {
  strong, // 90-100
  likely, // 70-89
  possible, // 50-69
  weak; // <50

  static MatchTier forScore(int score) {
    if (score >= 90) return MatchTier.strong;
    if (score >= 70) return MatchTier.likely;
    if (score >= 50) return MatchTier.possible;
    return MatchTier.weak;
  }
}

/// The 0–1 score each signal contributed, before weighting — kept around so
/// a caller can explain a match rather than just state it.
class ScoreBreakdown {
  const ScoreBreakdown({
    required this.title,
    required this.artist,
    required this.duration,
    required this.version,
    required this.album,
    required this.year,
    required this.otherIds,
  });

  final double title;
  final double artist;
  final double duration;
  final double version;
  final double album;
  final double year;
  final double otherIds;
}

const _titleWeight = 0.30;
const _artistWeight = 0.25;
const _durationWeight = 0.20;
const _versionWeight = 0.10;
const _albumWeight = 0.05;
const _yearWeight = 0.05;
const _otherIdsWeight = 0.05;

/// A scored match: the 0–100 confidence, its tier, and the breakdown behind
/// it.
class ConfidenceScore {
  const ConfidenceScore({
    required this.value,
    required this.tier,
    required this.breakdown,
  });

  final int value;
  final MatchTier tier;
  final ScoreBreakdown breakdown;
}

/// Scores [candidate] against [query].
///
/// An exact ISRC or provider-id match short-circuits straight to a strong
/// match (§9: "exact identifiers ... may override ordinary fuzzy scoring") —
/// two records with the same ISRC are the same recording regardless of how
/// differently their titles happen to be typed.
ConfidenceScore scoreCandidate(
  MetadataQuery query,
  MetadataCandidate candidate,
) {
  if (_exactIdMatch(query, candidate)) {
    const breakdown = ScoreBreakdown(
      title: 1,
      artist: 1,
      duration: 1,
      version: 1,
      album: 1,
      year: 1,
      otherIds: 1,
    );
    return const ConfidenceScore(
      value: 99,
      tier: MatchTier.strong,
      breakdown: breakdown,
    );
  }

  final title = _titleScore(query.title, candidate.title);
  final artist = _artistScore(query.artists, candidate.artists);
  final duration = _durationScore(query.duration, candidate.duration);
  final version = _versionScore(query.title, candidate.title);
  final album = _albumScore(query.album, candidate.album);
  final year = _yearScore(query.year, candidate.year);
  final otherIds = _otherIdsScore(query, candidate);

  final breakdown = ScoreBreakdown(
    title: title,
    artist: artist,
    duration: duration,
    version: version,
    album: album,
    year: year,
    otherIds: otherIds,
  );

  final weighted =
      title * _titleWeight +
      artist * _artistWeight +
      duration * _durationWeight +
      version * _versionWeight +
      album * _albumWeight +
      year * _yearWeight +
      otherIds * _otherIdsWeight;

  final value = (weighted * 100).round().clamp(0, 100);
  return ConfidenceScore(
    value: value,
    tier: MatchTier.forScore(value),
    breakdown: breakdown,
  );
}

bool _exactIdMatch(MetadataQuery query, MetadataCandidate candidate) {
  if (query.isrc != null &&
      candidate.isrc != null &&
      query.isrc == candidate.isrc) {
    return true;
  }
  if (query.providerId != null &&
      candidate.providerItemId != null &&
      query.providerId == candidate.providerItemId) {
    return true;
  }
  return false;
}

double _titleScore(String? queryTitle, String candidateTitle) {
  if (queryTitle == null || queryTitle.trim().isEmpty) return 0.5;
  final left = extractVersion(queryTitle).core;
  final right = extractVersion(candidateTitle).core;
  if (left.isEmpty || right.isEmpty) return 0.5;
  return stringSimilarity(left, right);
}

double _artistScore(List<String> queryArtists, List<String> candidateArtists) {
  final left = queryArtists
      .map(normalizeArtistForMatching)
      .where((a) => a.isNotEmpty)
      .toList();
  final right = candidateArtists
      .map(normalizeArtistForMatching)
      .where((a) => a.isNotEmpty)
      .toList();
  if (left.isEmpty || right.isEmpty) return 0.5;

  var best = 0.0;
  for (final a in left) {
    for (final b in right) {
      final score = stringSimilarity(a, b);
      if (score > best) best = score;
    }
  }
  // Also try the credits joined whole, so "sultan and shepard" (one artist
  // string) still scores well against ["sultan", "shepard"] (two credits) —
  // sources disagree about whether a duo is one credit or two.
  final joinedLeft = left.join(' and ');
  final joinedRight = right.join(' and ');
  final joined = stringSimilarity(joinedLeft, joinedRight);
  return best > joined ? best : joined;
}

/// How far two durations may differ before they clearly aren't the same
/// recording, and how much credit a gap in between still deserves.
///
/// Wider than `track_alignment.dart`'s curve on purpose: that file matches
/// same-version recordings within one release, where anything past twenty
/// seconds means "wrong song". Here a large gap is the *ordinary* shape of
/// an alternate version — Bloom (3:42) against Bloom (Extended Mix) (6:17)
/// — so it costs confidence rather than zeroing it out; duration alone
/// should never rule out a genuine version match the title and artist both
/// support.
double _durationScore(Duration? queryDuration, Duration? candidateDuration) {
  if (queryDuration == null ||
      candidateDuration == null ||
      queryDuration == Duration.zero) {
    return 0.5;
  }
  final delta = (queryDuration - candidateDuration).abs();
  if (delta <= const Duration(seconds: 3)) return 1.0;
  if (delta <= const Duration(seconds: 15)) {
    return _lerp(
      1.0,
      0.7,
      delta,
      const Duration(seconds: 3),
      const Duration(seconds: 15),
    );
  }
  if (delta <= const Duration(minutes: 1)) {
    return _lerp(
      0.7,
      0.3,
      delta,
      const Duration(seconds: 15),
      const Duration(minutes: 1),
    );
  }
  if (delta <= const Duration(minutes: 3)) {
    return _lerp(
      0.3,
      0.1,
      delta,
      const Duration(minutes: 1),
      const Duration(minutes: 3),
    );
  }
  return 0.05;
}

double _lerp(
  double from,
  double to,
  Duration at,
  Duration start,
  Duration end,
) {
  final span = (end - start).inMilliseconds;
  if (span <= 0) return to;
  final progress = (at - start).inMilliseconds / span;
  return from + (to - from) * progress.clamp(0.0, 1.0);
}

/// Whether the two titles' version descriptors agree.
///
/// Both absent scores as a match — neither title claimed to be a particular
/// version, so nothing here contradicts anything. One present and one absent
/// is genuinely ambiguous: the plain title could be the main version or
/// could just be untagged, so this stays neutral and lets title/duration
/// carry the decision. Two different named versions is real evidence they
/// are not the same recording.
double _versionScore(String? queryTitle, String candidateTitle) {
  final left = queryTitle == null ? null : extractVersion(queryTitle).version;
  final right = extractVersion(candidateTitle).version;
  if (left == null && right == null) return 1.0;
  if (left == null || right == null) return 0.5;
  return left == right ? 1.0 : 0.0;
}

double _albumScore(String? queryAlbum, String? candidateAlbum) {
  if (queryAlbum == null || queryAlbum.trim().isEmpty) return 0.5;
  if (candidateAlbum == null || candidateAlbum.trim().isEmpty) return 0.5;
  return stringSimilarity(
    normalizeForSearch(queryAlbum),
    normalizeForSearch(candidateAlbum),
  );
}

double _yearScore(int? queryYear, int? candidateYear) {
  if (queryYear == null || candidateYear == null) return 0.5;
  final delta = (queryYear - candidateYear).abs();
  if (delta == 0) return 1.0;
  if (delta == 1) return 0.7;
  if (delta <= 3) return 0.3;
  return 0.0;
}

double _otherIdsScore(MetadataQuery query, MetadataCandidate candidate) {
  // An exact match already short-circuited the whole score above; getting
  // here means either side is missing an id to compare, which is neutral
  // rather than a mismatch — most sources never carry an ISRC at all.
  if (query.isrc == null && query.providerId == null) return 0.5;
  return 0.0;
}
