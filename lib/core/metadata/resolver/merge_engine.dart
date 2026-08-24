/// Building one composite record out of several ranked candidates, each
/// field remembering which candidate it came from — §12 and §13 of the
/// spec: "do not assume one provider must supply the entire record."
///
/// This is in-memory only, for the confirm screen for one resolution. It is
/// not what gets persisted: applying a choice still writes a single
/// `TrackEdit` with one `source` string, same as today — see the plan's
/// note on provenance being transient for v1. What this buys is the confirm
/// screen being able to say "Title → YouTube Music, Artist → MusicBrainz"
/// instead of forcing a single winning candidate to speak for every field.
library;

import 'resolved_metadata.dart';

/// One field's value, and which candidate it was read from.
class MetadataField<T> {
  const MetadataField({
    required this.value,
    required this.sourceId,
    required this.confidence,
  });

  final T value;
  final String sourceId;

  /// The confidence (0-100) of the candidate this field came from — not a
  /// per-field confidence, since nothing here scores a field on its own.
  final int confidence;
}

/// A composite record assembled from the best available candidate for each
/// field. Duration is deliberately absent: §13 keeps the original audio file
/// authoritative for anything measurable from it, and the resolver never
/// second-guesses that.
class MergedMetadata {
  const MergedMetadata({
    this.title,
    this.artists,
    this.album,
    this.year,
    this.artwork,
  });

  final MetadataField<String>? title;
  final MetadataField<List<String>>? artists;
  final MetadataField<String>? album;
  final MetadataField<int>? year;
  final MetadataField<Uri>? artwork;
}

/// Walks [ranked] highest-confidence first and, for each field, takes the
/// first candidate that actually has a value for it.
///
/// A candidate ranked lower overall can still win a field a higher-ranked
/// candidate left blank — the point of doing this per field rather than
/// picking one "winning" candidate wholesale.
MergedMetadata mergeBestFields(List<ScoredCandidate> ranked) {
  MetadataField<String>? title;
  MetadataField<List<String>>? artists;
  MetadataField<String>? album;
  MetadataField<int>? year;
  MetadataField<Uri>? artwork;

  for (final scored in ranked) {
    final candidate = scored.candidate;
    if (title == null && candidate.title.trim().isNotEmpty) {
      title = MetadataField(
        value: candidate.title,
        sourceId: candidate.sourceId,
        confidence: scored.confidence,
      );
    }
    if (artists == null && candidate.artists.isNotEmpty) {
      artists = MetadataField(
        value: candidate.artists,
        sourceId: candidate.sourceId,
        confidence: scored.confidence,
      );
    }
    if (album == null && (candidate.album?.trim().isNotEmpty ?? false)) {
      album = MetadataField(
        value: candidate.album!,
        sourceId: candidate.sourceId,
        confidence: scored.confidence,
      );
    }
    if (year == null && candidate.year != null) {
      year = MetadataField(
        value: candidate.year!,
        sourceId: candidate.sourceId,
        confidence: scored.confidence,
      );
    }
    if (artwork == null && candidate.artwork != null) {
      artwork = MetadataField(
        value: candidate.artwork!,
        sourceId: candidate.sourceId,
        confidence: scored.confidence,
      );
    }
  }

  return MergedMetadata(
    title: title,
    artists: artists,
    album: album,
    year: year,
    artwork: artwork,
  );
}
