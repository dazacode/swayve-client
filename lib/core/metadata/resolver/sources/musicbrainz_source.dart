/// MusicBrainz as one [MetadataResolverSource] among several, rather than
/// the resolver's only opinion — the whole point of this feature (§1, §3).
library;

import '../../musicbrainz.dart';
import '../../../diagnostics/log.dart';
import '../../../diagnostics/log_event.dart';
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

    Log.debug(
      LogSubsystem.metadata,
      'MusicBrainz artwork lookup started',
      data: {
        'hasTitle': query.title!.trim().isNotEmpty,
        'hasArtist': query.primaryArtist.isNotEmpty,
        'hasAlbum': query.album?.trim().isNotEmpty ?? false,
        'durationSeconds': query.duration?.inSeconds ?? 0,
      },
    );

    // MusicBrainzException already carries a sentence worth showing someone;
    // MetadataResolver.resolve catches it and files it under this source's
    // SourceOutcome.failed, so it is left to propagate rather than swallowed
    // here.
    final matches = await _client.searchRecordings(
      title: query.title!,
      artist: query.primaryArtist.isEmpty ? null : query.primaryArtist,
      album: query.album,
    );

    Log.debug(
      LogSubsystem.metadata,
      'MusicBrainz artwork lookup returned',
      data: {
        'matches': matches.length,
        'withReleaseId': matches
            .where((match) => match.releaseId != null)
            .length,
      },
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
    // Cover Art Archive is the artwork endpoint for the recording's
    // release. It is only offered alongside a high-confidence recording
    // match; the artwork resolver never uses this URL from a title-only
    // result.
    artwork: match.releaseId == null || match.releaseId!.trim().isEmpty
        ? null
        : Uri.parse(
            'https://coverartarchive.org/release/${match.releaseId}/front-1200',
          ),
  );
}
