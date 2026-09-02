/// How much of a file actually travels to the phone.
///
/// A phone is not a computer. The library on the desk can be as large as the
/// drive allows; the copy in a pocket competes with photos, apps and messages
/// for a fixed amount of space that cannot be upgraded. Every streaming
/// service resolves that by storing one lossy variant per song, encoded once,
/// at a bitrate the listener chose — Apple Music at 256 kbps AAC, Spotify at
/// 96/160/320 kbps Vorbis, with the *default* download sitting below the
/// maximum in both cases.
///
/// This file is that same idea, with one rule they don't need: their catalogue
/// is encoded from masters, so they never re-compress something already
/// compressed. A personal library is full of MP3s that were lossy before this
/// app ever saw them, and converting those would spend a second generation of
/// loss to save very little. Which profiles are willing to do that, and which
/// refuse, is the difference between the two halves of [ConversionRule].
library;

import 'audio_quality.dart';

/// What a profile is prepared to re-encode.
enum ConversionRule {
  /// Nothing. The phone receives the same bytes the computer holds.
  none,

  /// Lossless sources only — FLAC, ALAC and WAV become AAC, while files that
  /// were already lossy travel untouched.
  ///
  /// This is where almost all of the saving lives anyway: a lossless album is
  /// five or six times the size of the same music as AAC, and an MP3 is
  /// already close to the target.
  losslessOnly,

  /// Anything meaningfully larger than the target, including files that have
  /// already been through a lossy encoder once.
  anythingLarger,
}

/// A named quality setting for what gets sent to a phone.
class SyncProfile {
  const SyncProfile._({
    required this.id,
    required this.label,
    required this.summary,
    required this.rule,
    this.bitrate,
  });

  /// Stored in settings and sent on the wire. Never shown to anyone.
  final String id;

  /// Shown in the picker.
  final String label;

  /// One sentence under the label, describing what it does to the music.
  final String summary;

  final ConversionRule rule;

  /// Target bits per second for converted files. Null when nothing converts.
  final int? bitrate;

  /// Exactly what is on the computer, byte for byte. What the app did before
  /// this setting existed, and still the right answer for anyone whose phone
  /// has room for it.
  static const original = SyncProfile._(
    id: 'original',
    label: 'Original files',
    summary:
        'Every song exactly as the library holds it. Largest, and the '
        'only setting where a lossless album stays lossless on your phone.',
    rule: ConversionRule.none,
  );

  /// The default. Apple Music's lossy tier, matched, and the largest saving
  /// available without ever putting audio through a second encoder.
  ///
  /// On a real library this is worth about a third, because the handful of
  /// lossless files in a collection are almost always a disproportionate share
  /// of its bytes — 80 files out of 724 holding 41% of the space is a typical
  /// shape, not an unusual one.
  static const high = SyncProfile._(
    id: 'high',
    label: 'High',
    summary:
        'Lossless albums become 256 kbps AAC — the rate Apple Music '
        'downloads at. MP3s and AACs are sent exactly as they are, so nothing '
        'is ever compressed twice.',
    rule: ConversionRule.losslessOnly,
    bitrate: 256000,
  );

  /// The middle of the ladder, and the first step that touches lossy files.
  ///
  /// It has to. A 256 kbps target leaves ordinary MP3s alone — almost nobody's
  /// are above 320 — so a "lossless only" profile at any rate saves roughly
  /// what [high] does and the tier earns nothing. Converting at 192 is what
  /// makes this a real step rather than a rounding error, and the cost of that
  /// is a second generation of loss on files that were already lossy, which
  /// the interface says plainly.
  static const balanced = SyncProfile._(
    id: 'balanced',
    label: 'Balanced',
    summary:
        'Everything becomes 192 kbps AAC. Roughly half the space, at a '
        'rate listening tests put past the point where the difference is '
        'findable on headphones.',
    rule: ConversionRule.anythingLarger,
    bitrate: 192000,
  );

  /// For fitting a large library onto a small phone.
  static const saver = SyncProfile._(
    id: 'saver',
    label: 'Space saver',
    summary:
        'Everything becomes 128 kbps AAC. Fits the most songs, and the '
        'setting where a critical ear on good headphones has the best chance '
        'of noticing.',
    rule: ConversionRule.anythingLarger,
    bitrate: 128000,
  );

  /// Ordered as they are shown, largest first.
  static const values = <SyncProfile>[original, high, balanced, saver];

  /// The profile a phone uses until someone chooses otherwise.
  ///
  /// [high], not [balanced], and the reason is worth recording. Spotify and
  /// Apple both default below their own maximum, and copying that instinct
  /// here would mean shipping a default that re-encodes music which was
  /// already lossy. [high] avoids that entirely and still returns about a
  /// third of the space, because the lossless files in a collection are a far
  /// larger share of its bytes than of its songs. Anyone who needs more can
  /// take it; nobody has a second generation of loss applied to their library
  /// without choosing it.
  static const fallback = high;

  static SyncProfile fromId(String? id) {
    for (final profile in values) {
      if (profile.id == id) return profile;
    }
    return fallback;
  }

  /// Container and codec for anything this profile converts.
  ///
  /// AAC in an MP4 container, and not for want of better options. Opus is the
  /// stronger codec at these rates and Vorbis is what Spotify ships, but iOS
  /// plays neither through AVFoundation — Opus only from iOS 17 and only in
  /// MP4, Vorbis not at all. Spotify gets away with it by carrying its own
  /// decoder. AAC is understood by AVPlayer, ExoPlayer and the Windows audio
  /// graph without anyone shipping anything.
  static const containerFormat = 'm4a';
  static const containerCodec = AudioCodec.aac;

  bool get convertsAnything => rule != ConversionRule.none;

  /// True when this profile will re-encode audio that is already lossy.
  bool get mayCompressTwice => rule == ConversionRule.anythingLarger;

  /// A source has to be this much larger than the target before re-encoding it
  /// is worth a generation of loss.
  ///
  /// Converting a 192 kbps MP3 to 192 kbps AAC saves nothing and costs
  /// something, so the margin exists to stop it.
  static const _worthwhileMargin = 1.25;

  /// Whether a file described by [source] should be converted before it is
  /// sent, rather than transferred as it stands.
  bool shouldConvert(AudioSpec source) {
    final target = bitrate;
    if (target == null) return false;

    // Nothing is known about this file — an old row indexed before the header
    // reader existed. Sending it untouched is the answer that cannot be wrong;
    // the next rescan will fill the spec in and this decision gets revisited.
    if (source.codec == AudioCodec.unknown) return false;

    if (source.codec.isLossless) return true;
    if (rule != ConversionRule.anythingLarger) return false;

    final rate = source.bitrate;
    if (rate == null) return false;
    return rate > target * _worthwhileMargin;
  }

  /// What the phone ends up holding for a track whose source is [source].
  ///
  /// The point of returning a real [AudioSpec] rather than a label is that the
  /// phone can then describe its own copy truthfully — a converted FLAC shows
  /// as "AAC 192", because that is what is on the phone, whatever the computer
  /// still has.
  AudioSpec deliveredSpec(AudioSpec source) {
    if (!shouldConvert(source)) return source;
    return AudioSpec(
      codec: containerCodec,
      bitrate: bitrate,
      // AAC-LC keeps the source rate; only sources above 48 kHz are brought
      // down, because the encoder has no reason to carry them and a phone has
      // no way to benefit.
      sampleRate: _targetSampleRate(source.sampleRate),
      channels: source.channels == 1 ? 1 : 2,
    );
  }

  /// The rate a converted file is encoded at.
  ///
  /// Everything at or below 48 kHz is left where it is. Hi-res material is
  /// resampled to 48 kHz: the extra bandwidth is inaudible, and paying for it
  /// inside a lossy encode spends bits on air.
  static int? _targetSampleRate(int? sourceRate) {
    if (sourceRate == null) return null;
    return sourceRate > 48000 ? 48000 : sourceRate;
  }

  /// The rate to hand the encoder for a given source, with a sane default for
  /// a file whose header never said.
  int resolvedSampleRate(AudioSpec source) =>
      _targetSampleRate(source.sampleRate) ?? 44100;

  /// Roughly how many bytes a track will occupy on the phone.
  ///
  /// Used to show what a setting costs before anyone commits an evening of
  /// transfers to it. An estimate, and labelled as one wherever it is shown.
  int estimateBytes({
    required AudioSpec source,
    required Duration duration,
    required int sourceBytes,
  }) {
    if (!shouldConvert(source)) return sourceBytes;

    final seconds = duration.inMilliseconds / 1000;
    if (seconds <= 0) return sourceBytes;

    // Container overhead for an MP4: a header, a sample table that grows with
    // length, and the tags. Small, but not nothing across a thousand songs.
    const overheadBytes = 24 * 1024;
    final audio = (seconds * bitrate! / 8).round();
    final estimated = audio + overheadBytes;

    // Converting must never make a file bigger. If it would, the transcoder
    // sends the original instead, and the estimate has to agree with it.
    return estimated < sourceBytes ? estimated : sourceBytes;
  }

  @override
  String toString() => 'SyncProfile($id)';
}
