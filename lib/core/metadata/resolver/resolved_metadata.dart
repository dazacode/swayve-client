/// What one source did with a query, and what the resolver produced overall.
library;

import 'confidence_scorer.dart';
import 'metadata_candidate.dart';
import 'metadata_query.dart';

/// How one source's part of a resolution turned out. Never an exception —
/// see `MetadataResolverSource`: a source that fails reports [failed] here
/// instead of throwing, so one dead source cannot take the others down with
/// it (§4, §21).
///
/// Public subtypes, deliberately: the §18 progress UI switches over this
/// from outside this library ("✓ MusicBrainz", "✗ SoundCloud — timed out"),
/// and Dart's exhaustiveness checking on a `switch` only works across
/// library boundaries when the sealed type's own subtypes are visible to
/// the caller.
sealed class SourceOutcome {
  const SourceOutcome();

  const factory SourceOutcome.answered(int matchCount) = SourceAnswered;
  const factory SourceOutcome.noMatch() = SourceNoMatch;
  const factory SourceOutcome.failed(String reason) = SourceFailed;
}

class SourceAnswered extends SourceOutcome {
  const SourceAnswered(this.matchCount);
  final int matchCount;
}

class SourceNoMatch extends SourceOutcome {
  const SourceNoMatch();
}

class SourceFailed extends SourceOutcome {
  const SourceFailed(this.reason);
  final String reason;
}

/// One candidate, scored and — when more than one source agreed — merged.
class ScoredCandidate {
  const ScoredCandidate({
    required this.candidate,
    required this.contributingSourceIds,
    required this.score,
  });

  final MetadataCandidate candidate;
  final List<String> contributingSourceIds;
  final ConfidenceScore score;

  int get confidence => score.value;
  MatchTier get tier => score.tier;
}

/// The whole answer to one query: every candidate found, ranked, plus what
/// each source did — the two things the §18 progress UI and the §14 confirm
/// screen both need.
class ResolvedMetadata {
  const ResolvedMetadata({
    required this.query,
    required this.candidates,
    required this.sourceOutcomes,
  });

  final MetadataQuery query;

  /// Ranked highest confidence first.
  final List<ScoredCandidate> candidates;

  /// Keyed by source id.
  final Map<String, SourceOutcome> sourceOutcomes;

  bool get isEmpty => candidates.isEmpty;

  /// The best candidate, or null when nothing was found at all.
  ScoredCandidate? get best => candidates.isEmpty ? null : candidates.first;
}
