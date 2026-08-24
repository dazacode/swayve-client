/// The rest of this device's own library as a metadata source.
///
/// Two files with the same song under different tags — a bootleg somebody
/// already fixed once, sitting a few rows away from the one they're fixing
/// now — is a real and cheap source of a match, and needs no network call.
library;

import '../../../models/track.dart';
import '../../../search/search_matching.dart';
import '../../../services/library_store.dart';
import '../metadata_candidate.dart';
import '../metadata_query.dart';
import '../metadata_resolver_source.dart';

class LocalLibrarySource implements MetadataResolverSource {
  const LocalLibrarySource(this._library, {this.excludeTrackId});

  final LibraryStore _library;

  /// The track being looked up itself, so it never turns up as a "match"
  /// for its own query.
  final String? excludeTrackId;

  @override
  String get sourceId => 'local';

  @override
  String get displayName => 'Local library';

  static const _relevanceFloor = 0.5;
  static const _limit = 5;

  @override
  Future<List<MetadataCandidate>> search(MetadataQuery query) async {
    final text = [query.primaryArtist, query.title ?? '']
        .where((s) => s.trim().isNotEmpty)
        .join(' ');
    if (text.trim().isEmpty) return const [];

    final searchQuery = SearchQuery(text);
    final scored = <(Track, double)>[];
    for (final track in _library.tracks) {
      if (track.id == excludeTrackId) continue;
      final relevance = relevanceOf(track, searchQuery);
      if (relevance >= _relevanceFloor) scored.add((track, relevance));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));

    return [
      for (final (track, _) in scored.take(_limit)) _candidateFrom(track),
    ];
  }

  MetadataCandidate _candidateFrom(Track track) => MetadataCandidate(
        sourceId: sourceId,
        providerItemId: track.id,
        title: track.title,
        artists: [track.artist],
        album: track.album.trim().isEmpty ? null : track.album,
        year: track.year,
        duration: track.duration,
        artwork: track.artworkPath == null ? null : Uri.file(track.artworkPath!),
      );
}
