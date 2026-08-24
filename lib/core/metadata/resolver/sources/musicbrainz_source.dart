/// MusicBrainz as one [MetadataResolverSource] among several, rather than
/// the resolver's only opinion — the whole point of this feature (§1, §3).
library;

import '../../musicbrainz.dart';
import '../metadata_candidate.dart';
import '../metadata_query.dart';
import '../metadata_resolver_source.dart';

class MusicBrainzSource implements MetadataResolverSource {
  const MusicBrainzSource(this._client);

  final MusicBrainzClient _client;

  @override
  String get sourceId => 'musicbrainz';

  @override
  String get displayName => 'MusicBrainz';

  @override
  Future<List<MetadataCandidate>> search(MetadataQuery query) async {
    if (query.title == null || query.title!.trim().isEmpty) return const [];

    // MusicBrainzException already carries a sentence worth showing someone;
    // MetadataResolver.resolve catches it and files it under this source's
    // SourceOutcome.failed, so it is left to propagate rather than swallowed
    // here.
    final matches = await _client.searchRecordings(
      title: query.title!,
      artist: query.primaryArtist.isEmpty ? null : query.primaryArtist,
      album: query.album,
    );

    return [for (final match in matches) _candidateFrom(match)];
  }

  MetadataCandidate _candidateFrom(RecordingMatch match) => MetadataCandidate(
        sourceId: sourceId,
        providerItemId: match.id,
        title: match.title,
        artists: match.artist.isEmpty ? const [] : [match.artist],
        album: match.album,
        year: match.year,
        duration: match.length,
      );
}
