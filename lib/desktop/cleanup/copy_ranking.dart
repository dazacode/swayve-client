/// Which copy of a song survives, and why.
///
/// Kept apart from the cleanup service because this is the half a person
/// actually argues with. The service moves files; this decides which files, and
/// its answer is shown on screen next to every row — "kept the FLAC" — so it
/// has to be legible on its own terms to be worth disagreeing with. A ranking
/// buried inside a file-moving service would have been shorter to write and
/// impossible to read back.
library;

import '../../core/audio/audio_quality.dart';
import '../../core/models/track.dart';

/// The rung of the ladder that settled it.
///
/// Carried alongside the sentence so a screen can group rows by *why* without
/// parsing English back into a decision.
enum KeepRule {
  /// One copy decodes to exactly what was encoded and the other does not.
  lossless,

  /// Both are lossy (or both lossless); one carries more bits per second.
  bitrate,

  /// Same bitrate, different sample rate or bit depth.
  resolution,

  /// One copy is longer. A truncated download is the usual cause.
  duration,

  /// Same audio; one file knows more about itself.
  tags,

  /// Nothing separates them. Broken on the path so the answer is the same
  /// every time the plan is recomputed.
  path,
}

/// A group of copies, sorted, with the winner and the reason it won.
class RankedCopies {
  const RankedCopies({
    required this.keep,
    required this.discard,
    required this.rule,
    required this.reason,
  });

  /// The copy to keep.
  final Track keep;

  /// Everything else, best runner-up first. Order matters to nobody yet, but a
  /// person who rejects the winner will want the next-best one at the top.
  final List<Track> discard;

  final KeepRule rule;

  /// A short sentence for the row. Written against the *runner-up* rather than
  /// against the whole group: "why did this one win rather than the next best"
  /// is the question somebody scanning the list is asking, and answering it
  /// against the worst copy in the group would explain a contest that was
  /// never close.
  final String reason;
}

/// What a file actually is, falling back to its container when the headers were
/// never read.
///
/// Rows indexed before the spec reader existed carry [AudioCodec.unknown], and
/// treating those as "not lossless" would quietly propose destroying a FLAC in
/// favour of an MP3. The extension is a weaker claim but not a worthless one —
/// and it is deliberately pessimistic about `.m4a`, which is the one case where
/// guessing wrong would go the other way.
AudioCodec codecOf(Track track) => track.spec.codec != AudioCodec.unknown
    ? track.spec.codec
    : AudioCodec.fromExtension(track.format);

/// Ranks [copies], which must all be the same recording.
///
/// Throws when handed nothing; a group of one is answered honestly, with the
/// only copy kept and nothing discarded.
RankedCopies rankCopies(List<Track> copies) {
  if (copies.isEmpty) {
    throw ArgumentError('There is nothing to rank.');
  }

  final ordered = [...copies]..sort((a, b) => _compare(a, b).sign);
  final keep = ordered.first;
  final discard = ordered.sublist(1);

  if (discard.isEmpty) {
    return RankedCopies(
      keep: keep,
      discard: const [],
      rule: KeepRule.path,
      reason: 'The only copy.',
    );
  }

  final verdict = _compare(keep, discard.first);
  return RankedCopies(
    keep: keep,
    discard: discard,
    rule: verdict.rule,
    reason: _reasonFor(keep, verdict.rule, discard.length),
  );
}

/// The ladder, best-first. Each rung answers with a number where **higher
/// wins**, so the whole chain is a lexicographic comparison of integers and is
/// therefore a genuine total order — which matters, because these results get
/// handed to `sort`, and a comparator that is not transitive produces a
/// different winner depending on what order the files happened to be listed in.
///
/// That constraint is why an unknown bitrate ranks *below* every known one
/// rather than abstaining. Abstention reads fairer and is not: it makes A beat
/// B, B beat C and C beat A as soon as one file in three was indexed before the
/// header reader existed. Ranking the unmeasured file last is defensible on its
/// own terms anyway — a file we cannot vouch for is not evidence of a good one,
/// and the next rescan fills the number in and changes the answer for the
/// better.
final _ladder = <(KeepRule, int Function(Track))>[
  // Lossless first, and it is not close: no bitrate on a lossy file buys back
  // what the encoder already threw away.
  (KeepRule.lossless, (t) => codecOf(t).isLossless ? 1 : 0),

  // Stated before sample rate because that is the order somebody comparing two
  // MP3s would use, and it is the field that is actually populated on a real
  // library. Between two lossless copies it is a weak signal — FLAC's bitrate
  // tracks the music, not the quality — but by then it agrees with the sample
  // rate in every case that isn't pathological.
  (KeepRule.bitrate, (t) => t.spec.bitrate ?? -1),

  (KeepRule.resolution, (t) => t.spec.sampleRate ?? -1),
  (KeepRule.resolution, (t) => t.spec.bitDepth ?? -1),

  // Rounded to the second on purpose. Encoders pad, so two honest copies of one
  // song routinely differ by a few tens of milliseconds, and letting that decide
  // would make the winner depend on which encoder someone used. A truncated
  // download — the case this rung exists for — is short by minutes.
  (KeepRule.duration, (t) => (t.duration.inMilliseconds / 1000).round()),

  (KeepRule.tags, _tagScore),
];

/// How much a file knows about itself, out of four.
///
/// Album artist is the weakest of the four and is counted anyway: the metadata
/// reader copies the artist into it when the tag is absent, so a point here
/// often means "has an artist" rather than "has an album artist". It only ever
/// breaks a tie between copies that are identical as audio, where being
/// slightly wrong costs nothing.
int _tagScore(Track track) {
  var score = 0;
  if (track.artworkPath != null) score++;
  if (track.year != null) score++;
  if (track.trackNumber != null) score++;
  final albumArtist = track.albumArtist.trim();
  if (albumArtist.isNotEmpty &&
      albumArtist.toLowerCase() != 'unknown artist') {
    score++;
  }
  return score;
}

/// Negative sign means [a] is the one to keep.
({int sign, KeepRule rule}) _compare(Track a, Track b) {
  for (final rung in _ladder) {
    // Descending: the larger key wins, so it sorts first.
    final difference = rung.$2(b).compareTo(rung.$2(a));
    if (difference != 0) return (sign: difference, rule: rung.$1);
  }

  // The stable final tiebreak. Shortest path first, because the copy filed at
  // `Artist/Album/Song.mp3` is the one somebody organised and the copy at
  // `Downloads/new folder (2)/Song.mp3` is the one they forgot about. Then
  // alphabetical, then the id — not because either means anything, but because
  // the plan has to say the same thing twice in a row or nobody can act on it.
  final pathA = _pathOf(a);
  final pathB = _pathOf(b);
  final byLength = pathA.length.compareTo(pathB.length);
  if (byLength != 0) return (sign: byLength, rule: KeepRule.path);
  final byPath = pathA.compareTo(pathB);
  if (byPath != 0) return (sign: byPath, rule: KeepRule.path);
  return (sign: a.id.compareTo(b.id), rule: KeepRule.path);
}

String _pathOf(Track track) => track.sourcePath ?? track.localPath ?? track.id;

String _reasonFor(Track keep, KeepRule rule, int rivals) {
  final others = rivals == 1 ? 'the other copy is' : 'the others are';
  switch (rule) {
    case KeepRule.lossless:
      return 'Kept the ${codecOf(keep).label} — $others lossy.';
    case KeepRule.bitrate:
      final bitrate = keep.spec.bitrate;
      if (bitrate == null) return 'Kept the higher-bitrate copy.';
      return 'Kept the ${(bitrate / 1000).round()} kbps copy.';
    case KeepRule.resolution:
      final parts = <String>[
        if (keep.spec.bitDepth != null) '${keep.spec.bitDepth}-bit',
        if (keep.spec.sampleRate != null) _kilohertz(keep.spec.sampleRate!),
      ];
      if (parts.isEmpty) return 'Kept the higher-resolution copy.';
      return 'Kept the ${parts.join(' / ')} copy.';
    case KeepRule.duration:
      return 'Kept the longest copy — $others cut short.';
    case KeepRule.tags:
      return 'Same audio; kept the copy with the fuller tags.';
    case KeepRule.path:
      return 'Nothing separates these copies; kept the one filed closest to '
          'the top.';
  }
}

String _kilohertz(int hertz) {
  final value = hertz / 1000;
  final text = value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(1);
  return '$text kHz';
}
