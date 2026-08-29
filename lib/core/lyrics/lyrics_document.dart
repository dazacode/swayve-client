/// The finished picture: LRCLIB's words, Genius's annotations laid over
/// them, and how sure this app is that the two actually belong to the same
/// song.
library;

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../metadata/resolver/confidence_scorer.dart';
import 'annotation_mapper.dart';

class LyricsDocument {
  const LyricsDocument({
    required this.lyrics,
    this.annotations = const [],
    this.geniusUrl,
    this.matchTier,
  });

  /// The lyric text itself — always from LRCLIB, always present when this
  /// document exists at all.
  final SwayveLyrics lyrics;

  /// Genius's annotations, already placed against [lyrics].synced's lines.
  /// Empty when annotations were never fetched — no consent, no token, or a
  /// Genius match too weak to trust — which is a normal, complete state, not
  /// a partial one: the lyrics still stand on their own.
  final List<MappedAnnotation> annotations;

  /// Where to read more, when a verified Genius match backs [annotations].
  final String? geniusUrl;

  /// How confident the Genius match behind [annotations] was. Null when no
  /// Genius match was verified at all — LRCLIB lyrics with nothing from
  /// Genius attached, which is its own valid outcome.
  final MatchTier? matchTier;
}
