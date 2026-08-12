import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import 'queue_sheet.dart';

/// The transport strip pinned to the bottom of the desktop window.
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final track = player.current;

    // Deliberately opaque on both Windows generations. Acrylic is for surfaces
    // that sit *over* content; nothing scrolls beneath this bar, so blurring
    // here would cost a backdrop pass to reveal a flat colour.
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.chrome,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Container(
        height: AppSizes.desktopPlayerBarHeight,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: track == null
                  ? Text('Nothing playing', style: AppText.bodySm)
                  : Row(
                      children: [
                        Artwork(
                          size: 52,
                          path: track.artworkPath,
                          seed: track.albumKey,
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.title,
                                style: AppText.titleSm,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${track.artist} · ${track.album}',
                                style: AppText.caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            Expanded(flex: 5, child: _CenterControls(player: player)),
            Expanded(flex: 3, child: _VolumeControl(player: player)),
          ],
        ),
      ),
    );
  }
}

class _CenterControls extends StatelessWidget {
  const _CenterControls({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final enabled = player.hasTrack;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIconButton(
              icon: Icons.shuffle_rounded,
              size: 32,
              iconSize: 18,
              color: player.shuffle ? AppColors.accent : AppColors.textTertiary,
              onPressed: player.toggleShuffle,
              tooltip: player.shuffle ? 'Shuffle on' : 'Shuffle off',
              toggled: player.shuffle,
            ),
            const SizedBox(width: AppSpacing.sm),
            AppIconButton(
              icon: Icons.skip_previous_rounded,
              size: 34,
              iconSize: 22,
              onPressed: enabled ? player.previous : null,
              tooltip: 'Previous',
            ),
            const SizedBox(width: AppSpacing.md),
            AppIconButton(
              icon: player.isPlaying
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              size: 40,
              iconSize: 24,
              filled: true,
              onPressed: enabled ? player.togglePlayPause : null,
              tooltip: player.isPlaying ? 'Pause' : 'Play',
            ),
            const SizedBox(width: AppSpacing.md),
            AppIconButton(
              icon: Icons.skip_next_rounded,
              size: 34,
              iconSize: 22,
              onPressed: enabled && player.hasNext ? player.next : null,
              tooltip: 'Next',
            ),
            const SizedBox(width: AppSpacing.sm),
            AppIconButton(
              icon: player.repeat == PlayerRepeat.one
                  ? Icons.repeat_one_rounded
                  : Icons.repeat_rounded,
              size: 32,
              iconSize: 18,
              color: player.repeat != PlayerRepeat.off
                  ? AppColors.accent
                  : AppColors.textTertiary,
              onPressed: player.cycleRepeat,
              toggled: player.repeat != PlayerRepeat.off,
              tooltip: switch (player.repeat) {
                PlayerRepeat.off => 'Repeat off',
                PlayerRepeat.all => 'Repeating queue',
                PlayerRepeat.one => 'Repeating song',
              },
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        _CompactSeekBar(player: player),
      ],
    );
  }
}

/// A slim seek row with inline timestamps, sized for a desktop toolbar.
class _CompactSeekBar extends StatefulWidget {
  const _CompactSeekBar({required this.player});

  final PlayerController player;

  @override
  State<_CompactSeekBar> createState() => _CompactSeekBarState();
}

class _CompactSeekBarState extends State<_CompactSeekBar> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final duration = widget.player.duration;

    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final totalMs = duration.inMilliseconds.toDouble();
        final value =
            _dragValue ??
            position.inMilliseconds
                .clamp(0, duration.inMilliseconds)
                .toDouble();

        return Row(
          children: [
            SizedBox(
              width: 42,
              child: Text(
                formatDuration(position),
                style: AppText.caption,
                textAlign: TextAlign.right,
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderThemeData(
                  trackHeight: 3,
                  activeTrackColor: AppColors.accent,
                  inactiveTrackColor: AppColors.surfaceHigh,
                  thumbColor: Colors.white,
                  overlayColor: AppColors.accent.withValues(alpha: 0.14),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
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
            ),
            SizedBox(
              width: 42,
              child: Text(formatDuration(duration), style: AppText.caption),
            ),
          ],
        );
      },
    );
  }
}

class _VolumeControl extends StatefulWidget {
  const _VolumeControl({required this.player});

  final PlayerController player;

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  double _volume = 1;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        AppIconButton(
          icon: Icons.queue_music_rounded,
          size: 32,
          iconSize: 19,
          onPressed: widget.player.hasTrack
              ? () => showQueueSheet(context, widget.player)
              : null,
          tooltip: 'Queue',
        ),
        const SizedBox(width: AppSpacing.xs),
        AppIconButton(
          icon: _volume == 0
              ? Icons.volume_off_rounded
              : (_volume < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded),
          size: 32,
          iconSize: 19,
          onPressed: () {
            setState(() => _volume = _volume == 0 ? 1 : 0);
            widget.player.raw.setVolume(_volume);
          },
          tooltip: 'Mute',
        ),
        SizedBox(
          width: 110,
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: AppColors.textSecondary,
              inactiveTrackColor: AppColors.surfaceHigh,
              thumbColor: AppColors.textPrimary,
              overlayColor: Colors.white.withValues(alpha: 0.08),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: _volume,
              onChanged: (next) {
                setState(() => _volume = next);
                widget.player.raw.setVolume(next);
              },
            ),
          ),
        ),
      ],
    );
  }
}
