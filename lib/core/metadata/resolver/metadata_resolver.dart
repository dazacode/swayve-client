/// Fans a [MetadataQuery] out to every source, merges and scores what comes
/// back, and hands over a ranked, provenance-tagged [ResolvedMetadata] —
/// the top of the pipeline described in the spec's §4.
///
/// Sources run concurrently and a failure in one is isolated to that
/// source's [SourceOutcome], following the same "one future per source,
/// never lets a failure cancel the others" shape already used for
/// federated search — see `lib/core/search/plugin_search_gateway.dart`.
library;

import 'candidate_merge.dart';
import 'confidence_scorer.dart';
import 'metadata_candidate.dart';
import 'metadata_query.dart';
import 'metadata_resolver_source.dart';
import 'resolved_metadata.dart';
import '../../diagnostics/log.dart';
import '../../diagnostics/log_event.dart';

class MetadataResolver {
  const MetadataResolver(this.sources);

  final List<MetadataResolverSource> sources;

  /// Resolves [query] against every source in [sources].
  ///
  /// Returns an empty [ResolvedMetadata] immediately, without touching a
  /// single source, when [query] carries neither a usable title nor an
  /// artist — sending "" to MusicBrainz or a plugin would only cost a rate
  /// limit slot for a query nobody could have answered (§5).
  Future<ResolvedMetadata> resolve(MetadataQuery query) async {
    if (!query.isUsable) {
      return ResolvedMetadata(
        query: query,
        candidates: const [],
        sourceOutcomes: const {},
      );
    }

    final outcomes = <String, SourceOutcome>{};
    final allCandidates = <MetadataCandidate>[];

    await Future.wait(
      sources.map((source) async {
        try {
          final found = await source.search(query);
          outcomes[source.sourceId] = found.isEmpty
              ? const SourceOutcome.noMatch()
              : SourceOutcome.answered(found.length);
          allCandidates.addAll(found);
        } catch (error) {
          outcomes[source.sourceId] = SourceOutcome.failed(error.toString());
        }
      }),
    );

    final merged = mergeCandidates(allCandidates);

    final scored = [
      for (final group in merged)
        ScoredCandidate(
          candidate: group.candidate,
          contributingSourceIds: group.sourceIds,
          score: scoreCandidate(query, group.candidate),
        ),
    ]..sort((a, b) => b.confidence.compareTo(a.confidence));

    final result = ResolvedMetadata(
      query: query,
      candidates: scored,
      sourceOutcomes: outcomes,
    );
    Log.debug(
      LogSubsystem.metadata,
      'Metadata artwork resolution completed',
      data: {
        'sources': sources.map((source) => source.sourceId).toList(),
        'rawCandidates': allCandidates.length,
        'mergedCandidates': result.candidates.length,
        'topSource': result.best?.candidate.sourceId ?? '',
        'topConfidence': result.best?.confidence ?? 0,
      },
    );
    return result;
  }
}
