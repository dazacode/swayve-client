import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';

/// The persistent bar above the phone's tab bar.
///
/// It only exists while something is loaded. Tapping or swiping up opens the
/// full Now Playing screen; swiping sideways changes track without opening
/// anything, which is the gesture people actually use one-handed.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final track = player.current;

    return AnimatedSize(
      duration: AppMotion.normal,
      curve: AppMotion.curve,
      alignment: Alignment.bottomCenter,
      child: track == null
          ? const SizedBox(width: double.infinity)
          : GestureDetector(
              onTap: () => AppNavigator.openNowPlaying(context),
              onVerticalDragEnd: (details) {
                if ((details.primaryVelocity ?? 0) < -120) {
                  AppNavigator.openNowPlaying(context);
                }
              },
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity.abs() < 200) return;
                if (velocity < 0) {
                  if (!player.hasNext) return;
                  Haptics.tap();
                  player.next();
                } else {
                  if (!player.hasPrevious) return;
                  Haptics.tap();
                  player.previous();
                }
              },
              child: Container(
                height: AppSizes.miniPlayerHeight,
                margin: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                decoration: const BoxDecoration(
                  borderRadius: AppRadius.allMd,
                  boxShadow: AppShadows.card,
                ),
                child: AdaptiveChrome(
                  opaqueColor: AppColors.surfaceHigh,
                  borderRadius: AppRadius.allMd,
                  floating: true,
                  // On Liquid Glass the lit rim is the edge; a grey hairline
                  // on top of it would only muddy the highlight.
                  border: AppPlatform.usesLiquidGlass
                      ? null
                      : Border.all(color: AppColors.border),
                  child: Column(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                          child: Row(
                            children: [
                              Artwork(
                                size: 44,
                                path: track.artworkPath,
                                seed: track.albumKey,
                                heroTag: 'now-playing-artwork',
                              ),
                              const SizedBox(width: AppSpacing.md),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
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
                                      track.artist,
                                      style: AppText.caption,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              AppIconButton(
                                icon: player.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                iconSize: 26,
                                size: 44,
                                color: AppColors.textPrimary,
                                tooltip: player.isPlaying ? 'Pause' : 'Play',
                                onPressed: () {
                                  Haptics.tap();
                                  player.togglePlayPause();
                                },
                              ),
                              AppIconButton(
                                icon: Icons.skip_next_rounded,
                                iconSize: 24,
                                size: 44,
                                tooltip: 'Next',
                                onPressed: player.hasNext
                                    ? () {
                                        Haptics.tap();
                                        player.next();
                                      }
                                    : null,
                              ),
                            ],
                          ),
                        ),
                      ),
                      _MiniProgress(player: player),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// A hairline of progress along the bottom of the bar.
///
/// It answers "how far into this song am I?" without opening anything, and
/// costs one thin rectangle — the reason every music app has one.
class _MiniProgress extends StatelessWidget {
  const _MiniProgress({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final total = player.duration.inMilliseconds;
        final position = snapshot.data?.inMilliseconds ?? 0;
        final fraction = total <= 0
            ? 0.0
            : (position / total).clamp(0.0, 1.0).toDouble();

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            0,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: ClipRRect(
            borderRadius: AppRadius.allPill,
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 2,
              backgroundColor: AppColors.border,
              valueColor: const AlwaysStoppedAnimation(AppColors.accent),
            ),
          ),
        );
      },
    );
  }
}
