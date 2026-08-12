import 'package:flutter/material.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';

/// Scrubber wired straight to the player's position stream.
///
/// While the user is dragging, the thumb follows the finger rather than the
/// stream, so the bar never fights the gesture.
class SeekBar extends StatefulWidget {
  const SeekBar({
    required this.player,
    this.showLabels = true,
    this.compact = false,
    super.key,
  });

  final PlayerController player;
  final bool showLabels;
  final bool compact;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final duration = widget.player.duration;

    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final totalMs = duration.inMilliseconds.toDouble();
        final positionMs = position.inMilliseconds
            .clamp(0, duration.inMilliseconds)
            .toDouble();
        final value = _dragValue ?? positionMs;

        final remaining = duration - position;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SliderTheme(
              data: SliderThemeData(
                // Apple's scrubber is a hairline with a small round handle;
                // Material's is a thicker track with a bigger thumb. Matching
                // the platform here matters because the seek bar is the
                // control people touch most in a player.
                trackHeight: AppPlatform.isCupertino
                    ? (widget.compact ? 2.5 : 3)
                    : (widget.compact ? 3 : 4),
                activeTrackColor: AppColors.accent,
                inactiveTrackColor: AppColors.surfaceHigh,
                thumbColor: Colors.white,
                overlayColor: AppColors.accent.withValues(alpha: 0.15),
                thumbShape: RoundSliderThumbShape(
                  enabledThumbRadius: AppPlatform.isCupertino
                      ? (widget.compact ? 4 : 5.5)
                      : (widget.compact ? 5 : 6.5),
                  elevation: AppPlatform.isCupertino ? 2 : 1,
                ),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: Slider(
                min: 0,
                max: totalMs <= 0 ? 1 : totalMs,
                value: totalMs <= 0 ? 0 : value.clamp(0, totalMs),
                onChanged: totalMs <= 0
                    ? null
                    : (next) => setState(() => _dragValue = next),
                onChangeEnd: (next) {
                  widget.player.seek(Duration(milliseconds: next.round()));
                  setState(() => _dragValue = null);
                },
              ),
            ),
            if (widget.showLabels)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(formatDuration(position), style: AppText.caption),
                    Text(
                      remaining.isNegative
                          ? formatDuration(duration)
                          : '-${formatDuration(remaining)}',
                      style: AppText.caption,
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
