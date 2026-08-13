import 'package:flutter/widgets.dart';

import '../../core/audio/audio_quality.dart';
import '../theme/music_theme.dart';
import '../tokens/app_colors.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';

/// How much of the quality story to tell.
enum QualityDetail {
  /// One word: `LOSSLESS`. For a Now Playing surface or an album header, where
  /// the tier is worth knowing and the numbers are not.
  tier,

  /// The technical line: `FLAC / 24-BIT / 96 KHZ`. For a track detail sheet or
  /// the sound settings, where someone has asked.
  full,
}

/// The quality mark.
///
/// Set in the mono voice, because that is what the secondary face is for — a
/// sample rate is data, and data reads as data. Outlined rather than filled:
/// this sits near a title and must not out-shout it.
///
/// Deliberately *not* part of [MusicTrackRow] by default. §44 is explicit that
/// a track row prioritises song, artist and album, and that technical detail is
/// something the user asks for rather than something every row carries.
class QualityBadge extends StatelessWidget {
  const QualityBadge(
    this.spec, {
    this.detail = QualityDetail.tier,
    super.key,
  });

  final AudioSpec spec;
  final QualityDetail detail;

  @override
  Widget build(BuildContext context) {
    final text = switch (detail) {
      QualityDetail.tier => spec.tier.shortLabel,
      QualityDetail.full => _fullLine,
    };

    // An unknown tier has nothing worth saying, and an empty outline is worse
    // than no outline. Collapse rather than draw a blank.
    if (text.isEmpty) return const SizedBox.shrink();

    // Lossless is the only tier that earns colour. Everything else is
    // information, not an achievement.
    final highlight = spec.tier.isLossless;
    final color = highlight ? context.music.lossless : AppColors.textSecondary;

    return Semantics(
      label: 'Quality: ${spec.tier.label}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs,
          vertical: 2,
        ),
        decoration: BoxDecoration(
          border: Border.all(color: color.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          text,
          style: AppType.monoSmall.copyWith(color: color),
          maxLines: 1,
        ),
      ),
    );
  }

  /// `FLAC / 24-BIT / 96 KHZ`, skipping whatever the file didn't tell us.
  ///
  /// Built here rather than reusing [AudioSpec.detailLine] because that reads
  /// as a sentence — "FLAC · 24-bit / 96 kHz" — and this voice is uppercase and
  /// slash-separated to match the rest of the product's technical labels.
  String get _fullLine {
    final parts = <String>[spec.codec.label];
    if (spec.bitDepth != null) parts.add('${spec.bitDepth}-BIT');
    if (spec.sampleRate != null) {
      final khz = spec.sampleRate! / 1000;
      final text = khz == khz.roundToDouble()
          ? khz.round().toString()
          : khz.toStringAsFixed(1);
      parts.add('$text KHZ');
    }
    if (spec.bitDepth == null && spec.bitrate != null) {
      parts.add('${(spec.bitrate! / 1000).round()} KBPS');
    }
    return parts.join(' / ');
  }
}
