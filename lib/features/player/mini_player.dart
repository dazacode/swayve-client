import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';

/// The persistent bar above the phone's tab bar.
///
/// It only exists while something is loaded, and tapping it opens the full Now
/// Playing screen.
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
              child: Container(
                height: AppSizes.miniPlayerHeight,
                margin: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                decoration: BoxDecoration(
                  color: AppColors.surfaceHigh,
                  borderRadius: AppRadius.allMd,
                  border: Border.all(color: AppColors.border),
                  boxShadow: AppShadows.card,
                ),
                child: Row(
                  children: [
                    Artwork(
                      size: 48,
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
                      onPressed: player.togglePlayPause,
                    ),
                    AppIconButton(
                      icon: Icons.skip_next_rounded,
                      iconSize: 24,
                      size: 44,
                      onPressed: player.hasNext ? player.next : null,
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
