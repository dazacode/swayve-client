/// Turning raw LRC text into the SDK's own [SwayveLyricLine]s.
///
/// A pure function, deliberately: no I/O, nothing async, nothing that can
/// need a mock. LRCLIB hands back a blob of text shaped `[mm:ss.xx]lyric`,
/// one line at a time, sometimes with metadata tags (`[ar:...]`, `[ti:...]`,
/// `[offset:...]`) mixed in — this is what turns that blob into the ordered
/// list of timed lines the rest of the app actually wants.
library;

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

/// `[mm:ss.xx]`, `[mm:ss.xxx]` and `[h:mm:ss.xx]` timestamps, each capturing
/// its own field so the fractional part's width (hundredths vs milliseconds)
/// never has to be guessed from string length.
final RegExp _timestamp = RegExp(
  r'\[(?:(\d+):)?(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]',
);

/// Parses [raw] LRC text into ascending-`at`-order lines.
///
/// Malformed input is never a reason to throw — a line this cannot make
/// sense of is skipped and parsing continues, because one bad line in an
/// otherwise good LRC file should cost that line, not the whole song. A tag
/// line with no timestamp (`[ar:Artist]`, `[offset:-40]`) is recognised and
/// silently dropped rather than misread as a lyric with no time. Empty text
/// after a real timestamp is kept — that is an instrumental gap, not
/// nothing, and `SwayveLyrics.plain`'s own doc comment already expects it.
List<SwayveLyricLine> parseLrc(String raw) {
  final lines = <SwayveLyricLine>[];

  for (final rawLine in raw.split('\n')) {
    final line = rawLine.trimRight();
    if (line.isEmpty) continue;

    final matches = _timestamp.allMatches(line).toList();
    if (matches.isEmpty) continue; // A tag line, or junk. Either way, skip it.

    // One line of text can carry several timestamps — "double-tracked" LRC,
    // where the same lyric is meant to display at more than one moment. Each
    // becomes its own entry, all sharing the text that follows the last tag.
    final text = line.substring(matches.last.end).trim();
    for (final match in matches) {
      final at = _durationFrom(match);
      if (at == null) continue;
      lines.add(SwayveLyricLine(at: at, text: text));
    }
  }

  lines.sort((a, b) => a.at.compareTo(b.at));
  return lines;
}

Duration? _durationFrom(RegExpMatch match) {
  final hours = int.tryParse(match.group(1) ?? '') ?? 0;
  final minutes = int.tryParse(match.group(2) ?? '');
  final seconds = int.tryParse(match.group(3) ?? '');
  if (minutes == null || seconds == null) return null;

  final fraction = match.group(4);
  var milliseconds = 0;
  if (fraction != null && fraction.isNotEmpty) {
    // Right-pad to three digits so "5" (hundredths, meaning .500) and "50"
    // (also hundredths, meaning .500) and "500" (milliseconds) all land on
    // the same millisecond value instead of "5" being misread as 5ms.
    final padded = fraction.padRight(3, '0').substring(0, 3);
    milliseconds = int.tryParse(padded) ?? 0;
  }

  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: milliseconds,
  );
}
