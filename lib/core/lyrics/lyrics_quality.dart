/// How good a lyric is, as one comparable fact.
///
/// There is more than one place that can answer "what are the words to this
/// song" — LRCLIB, a plugin declaring the SDK's `lyrics` capability, and
/// whatever arrives next — and the moment there is more than one, something
/// has to decide between two answers that both exist. Ranking them at each
/// call site is how two surfaces end up disagreeing about which source won;
/// this is the one contract they share.
///
/// ## Why richness rather than trust
///
/// The obvious ordering is by source: prefer the plugin because it published
/// the song, or prefer LRCLIB because it is the incumbent. Both are wrong for
/// the same reason. What a person is looking at is a lyric view, and the
/// difference between a plain block of text and a lyric that scrolls itself
/// in time — or lights one word at a time — is the difference between reading
/// and following. A synced lyric from a source you would otherwise rank
/// second is still a better answer than a plain one from the source you would
/// rank first, because it does something the other cannot do at all.
///
/// So the ordering is by what the document can *do*, and the ranking is a
/// total order over exactly that: word-level timing beats synced lines, synced
/// lines beat plain text, plain text beats nothing. The SDK is explicit that
/// the three are independent facts rather than three rungs of a ladder — a
/// provider may publish any combination — which is why this reads all three
/// rather than assuming the presence of one implies the others.
///
/// Ties are not broken here, deliberately. Two documents of equal richness are
/// equally good as far as this file can tell, and which one to keep is a
/// question about the callers — whether an incumbent stays put, whether the
/// first answer wins — that each of them is better placed to answer than a
/// comparison function is.
library;

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

/// What a lyric document is able to do, worst first.
///
/// Declared in ascending order so `index` compares directly: a larger index is
/// a richer document. That is the opposite convention from `MatchTier`, which
/// runs best-first and whose comparisons all read "a higher index is a worse
/// tier" — the two are different enough kinds of fact that matching one to the
/// other would be a coincidence rather than a consistency, and this one is
/// ordered the way it is because "richer" genuinely is "more".
enum LyricsRichness {
  /// Nothing to show: no document at all, or one with no text in any form.
  ///
  /// Reachable from a real document rather than only from a null one. The SDK
  /// asks a provider with nothing to return `null` rather than an empty
  /// object, but a host that believed that without checking would draw an
  /// empty lyric view for the one provider that got it wrong.
  none,

  /// Words, with no timing — a block of text to read.
  plain,

  /// Timed lines, which a view can scroll in time with the music.
  synced,

  /// Timed words, which a view can light one at a time.
  wordTimed,
}

/// What [lyrics] is able to do.
///
/// Null and empty both answer [LyricsRichness.none] — "nobody found anything"
/// and "somebody found a blank" are different facts about the lookup and the
/// same fact about what there is to draw.
LyricsRichness lyricsRichness(SwayveLyrics? lyrics) {
  if (lyrics == null) return LyricsRichness.none;
  if (lyrics.hasWordTiming) return LyricsRichness.wordTimed;
  if (lyrics.isSynced) return LyricsRichness.synced;
  if ((lyrics.plain ?? '').trim().isNotEmpty) return LyricsRichness.plain;
  return LyricsRichness.none;
}

/// Whether [candidate] is worth showing in place of [incumbent].
///
/// Strictly richer, never merely as rich, and that asymmetry is the whole
/// point: it is what makes "whoever answered first keeps the slot unless
/// somebody can genuinely do better" fall out of the comparison rather than
/// having to be remembered at every call site. A second plain lyric does not
/// displace the first, and a run of providers all answering plain leaves the
/// earliest one standing rather than the last.
bool lyricsBeat(SwayveLyrics? candidate, SwayveLyrics? incumbent) =>
    lyricsRichness(candidate).index > lyricsRichness(incumbent).index;
