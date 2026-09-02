/// Attaching Genius's annotations to LRCLIB's lines.
///
/// The two sources never agree on where a line break falls — Genius's
/// `fragment` is whatever excerpt someone quoted when they wrote the note,
/// and LRCLIB's lines are wherever the person who synced the song pressed
/// enter. Neither is wrong; they are just two different segmentations of the
/// same words, which is why this match is similarity-based rather than an
/// exact lookup, and why a referent with no good match is dropped rather
/// than forced onto the nearest line — a wrong annotation under a lyric is
/// worse than no annotation there at all.
library;

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../localization/search_text.dart';
import '../utils/text_similarity.dart';
import 'genius_models.dart';

/// One annotation, and which line of the synced lyrics it belongs under.
class MappedAnnotation {
  const MappedAnnotation({required this.annotation, required this.lineIndex});

  final GeniusAnnotation annotation;

  /// Index into the `lines` list [mapAnnotations] was given.
  final int lineIndex;
}

/// Below this, a fragment's best match is not trusted enough to attach —
/// see the library doc comment for why silence beats a guess here.
const double _minimumSimilarity = 0.35;

/// Matches every referent's fragment against [lines], and flattens the
/// result to one [MappedAnnotation] per annotation that found a home.
///
/// Containment is tried first: if a normalized line contains the normalized
/// fragment (or the reverse — a fragment can span more text than one line
/// holds), that is treated as a strong, unambiguous signal and no scoring is
/// needed. Only when nothing contains the other does this fall back to
/// [stringSimilarity] ranking, because Genius's fragment boundaries and
/// LRCLIB's line boundaries disagree often enough that an exact substring
/// match is the exception rather than the rule.
List<MappedAnnotation> mapAnnotations(
  List<GeniusReferent> referents,
  List<SwayveLyricLine> lines,
) {
  final normalizedLines = [
    for (final line in lines) normalizeForSearch(line.text),
  ];

  final results = <MappedAnnotation>[];

  for (final referent in referents) {
    final fragment = normalizeForSearch(referent.fragment);
    if (fragment.isEmpty) continue;

    final lineIndex = _bestLineFor(fragment, normalizedLines);
    if (lineIndex == null) continue;

    for (final annotation in referent.annotations) {
      results.add(
        MappedAnnotation(annotation: annotation, lineIndex: lineIndex),
      );
    }
  }

  return results;
}

int? _bestLineFor(String fragment, List<String> normalizedLines) {
  for (var i = 0; i < normalizedLines.length; i++) {
    final line = normalizedLines[i];
    if (line.isEmpty) continue;
    if (line.contains(fragment) || fragment.contains(line)) return i;
  }

  var bestIndex = -1;
  var bestScore = 0.0;
  for (var i = 0; i < normalizedLines.length; i++) {
    final line = normalizedLines[i];
    if (line.isEmpty) continue;
    final score = stringSimilarity(fragment, line);
    if (score > bestScore) {
      bestScore = score;
      bestIndex = i;
    }
  }

  if (bestIndex < 0 || bestScore < _minimumSimilarity) return null;
  return bestIndex;
}
