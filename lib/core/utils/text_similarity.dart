/// How alike two strings are, as a plain edit-distance ratio.
///
/// Pulled out of `track_alignment.dart` so the metadata resolver can score
/// title/artist closeness with the same arithmetic album alignment already
/// uses, rather than two implementations quietly drifting apart.
library;

import 'dart:math' as math;

/// From 0 (nothing alike) to 1 (identical), by normalized Levenshtein
/// distance over the two strings exactly as given — callers normalize
/// (case, punctuation, diacritics) before calling this, since what counts as
/// noise differs by caller.
double stringSimilarity(String a, String b) {
  if (a.isEmpty || b.isEmpty) return 0;
  if (a == b) return 1;
  final distance = levenshteinDistance(a, b);
  final longest = math.max(a.length, b.length);
  return math.max(0, 1 - distance / longest);
}

/// Plain Levenshtein over two rows, which is all the memory it needs.
int levenshteinDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  var previous = List<int>.generate(b.length + 1, (i) => i);
  var current = List<int>.filled(b.length + 1, 0);

  for (var i = 0; i < a.length; i++) {
    current[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      current[j + 1] = math.min(
        math.min(current[j] + 1, previous[j + 1] + 1),
        previous[j] + cost,
      );
    }
    final swap = previous;
    previous = current;
    current = swap;
  }
  return previous[b.length];
}
