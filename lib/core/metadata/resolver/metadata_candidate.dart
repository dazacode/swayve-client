/// One answer to a [MetadataQuery], from one source.
///
/// The shape every source adapter — local library, MusicBrainz, a plugin —
/// normalizes its own response into, so the rest of the resolver never has
/// to know which one produced a given result. See §8 of the spec.
library;

class MetadataCandidate {
  const MetadataCandidate({
    required this.sourceId,
    required this.title,
    this.providerItemId,
    this.artists = const [],
    this.album,
    this.year,
    this.duration,
    this.artwork,
    this.isrc,
    this.sourceUrl,
    this.providerData = const {},
  });

  /// Which [MetadataResolverSource] this came from — `local`, `musicbrainz`,
  /// or a plugin id.
  final String sourceId;

  /// The source's own id for this item, when it has one (a MusicBrainz
  /// recording id, a YouTube video id). Opaque outside the source that
  /// issued it.
  final String? providerItemId;

  final String title;
  final List<String> artists;
  final String? album;
  final int? year;
  final Duration? duration;
  final Uri? artwork;
  final String? isrc;
  final Uri? sourceUrl;

  /// Whatever the source needs to remember about its own response, kept
  /// opaque here. Never inspected by scoring or by core — see §22.
  final Map<String, Object?> providerData;

  String get primaryArtist =>
      artists.firstWhere((a) => a.trim().isNotEmpty, orElse: () => '');
}
