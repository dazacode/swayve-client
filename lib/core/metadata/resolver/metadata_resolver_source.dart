/// A place a [MetadataQuery] can be sent.
///
/// One implementation per origin — the local library, MusicBrainz, and (in
/// a later phase) running plugins — so [MetadataResolver] never has to know
/// what it is actually talking to. See §3: "MetadataResolver must never
/// assume MusicBrainz is authoritative for every track."
library;

import 'metadata_candidate.dart';
import 'metadata_query.dart';

abstract interface class MetadataResolverSource {
  /// Stable id this source's candidates carry as
  /// [MetadataCandidate.sourceId] — `local`, `musicbrainz`, or a plugin id.
  String get sourceId;

  /// What a person would call this, for the §18 progress UI.
  String get displayName;

  /// Searches for [query].
  ///
  /// An empty list means "nothing here" — a real answer, not a failure.
  /// Throwing means the source could not answer at all (network down, rate
  /// limited, malformed response); [MetadataResolver.resolve] catches
  /// whatever this throws and turns it into that source's
  /// [SourceOutcome.failed], without letting it affect any other source's
  /// result (§4, §21).
  Future<List<MetadataCandidate>> search(MetadataQuery query);
}
