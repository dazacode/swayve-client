/// What we already know about a song, handed to every metadata source at
/// once.
///
/// Deliberately independent of [Track]: a query is also built from a pasted
/// URL (no track behind it yet) and, in principle, from a bare hand-typed
/// title. [fromTrack] is the common case, not the only one.
library;

import '../../models/track.dart';

class MetadataQuery {
  const MetadataQuery({
    this.title,
    this.artists = const [],
    this.album,
    this.year,
    this.duration,
    this.trackNumber,
    this.discNumber,
    this.isrc,
    this.sourceUrl,
    this.providerId,
  });

  factory MetadataQuery.fromTrack(Track track) => MetadataQuery(
        title: track.title,
        artists: [track.artist],
        album: track.album,
        year: track.year,
        duration: track.duration,
        trackNumber: track.trackNumber,
        discNumber: track.discNumber,
        sourceUrl: track.sourceUrl == null ? null : Uri.tryParse(track.sourceUrl!),
      );

  final String? title;
  final List<String> artists;
  final String? album;
  final int? year;
  final Duration? duration;
  final int? trackNumber;
  final int? discNumber;
  final String? isrc;
  final Uri? sourceUrl;

  /// An id a source already recognises this song by — e.g. a MusicBrainz
  /// recording id carried over from a previous lookup.
  final String? providerId;

  /// Title and at least one artist, the floor the spec calls "the minimum
  /// useful query" (§5). A query without this is not worth sending anywhere.
  bool get isUsable =>
      (title != null && title!.trim().isNotEmpty) &&
      artists.any((a) => a.trim().isNotEmpty);

  String get primaryArtist =>
      artists.firstWhere((a) => a.trim().isNotEmpty, orElse: () => '');
}
