import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import 'seek_bar.dart';

/// Full-screen player. Artwork dominates; controls sit under it.
class NowPlayingScreen extends StatelessWidget {
  const NowPlayingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final track = player.current;

    if (track == null) {
      return const Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyState(
          icon: Icons.music_note_rounded,
          title: 'Nothing playing',
          message: 'Pick a song from your library to start listening.',
        ),
      );
    }

    final seed = artworkSeedColor(track.albumKey);
    final size = Responsive.of(context);
    final media = MediaQuery.sizeOf(context);
    final artSize = math.min(
      media.width - AppSpacing.xxl * 2,
      math.min(media.height * 0.44, 420.0),
    );

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(seed.withValues(alpha: 0.55), AppColors.canvas),
              AppColors.canvas,
            ],
            stops: const [0, 0.62],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _TopBar(
                queueTitle: player.queueTitle,
                onClose: () => Navigator.of(context).maybePop(),
                onQueue: () => _showQueue(context, player),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: Responsive.pagePadding(size),
                  ),
                  child: Column(
                    children: [
                      const SizedBox(height: AppSpacing.xl),
                      Artwork(
                        size: artSize,
                        path: track.artworkPath,
                        seed: track.albumKey,
                        radius: AppRadius.allXl,
                        heroTag: 'now-playing-artwork',
                      ),
                      const SizedBox(height: AppSpacing.xxl),
                      Text(
                        track.title,
                        style: AppText.headline,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        track.artist,
                        style: AppText.titleMd.copyWith(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        track.album,
                        style: AppText.bodySm,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.xl),
                      SeekBar(player: player),
                      const SizedBox(height: AppSpacing.md),
                      _Transport(player: player),
                      const SizedBox(height: AppSpacing.xl),
                      if (player.lastError != null)
                        _PlaybackError(message: player.lastError!),
                      const SizedBox(height: AppSpacing.xl),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showQueue(BuildContext context, PlayerController player) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      builder: (context) => _QueueSheet(player: player),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.onClose,
    required this.onQueue,
    this.queueTitle,
  });

  final VoidCallback onClose;
  final VoidCallback onQueue;
  final String? queueTitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: Icons.keyboard_arrow_down_rounded,
            iconSize: 28,
            onPressed: onClose,
            tooltip: 'Close',
          ),
          Expanded(
            child: Column(
              children: [
                Text('Playing from', style: AppText.caption),
                const SizedBox(height: 2),
                Text(
                  queueTitle ?? 'Your library',
                  style: AppText.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          AppIconButton(
            icon: Icons.queue_music_rounded,
            onPressed: onQueue,
            tooltip: 'Up next',
          ),
        ],
      ),
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AppIconButton(
          icon: Icons.skip_previous_rounded,
          size: 56,
          iconSize: 34,
          onPressed: player.previous,
        ),
        const SizedBox(width: AppSpacing.xl),
        _PlayButton(player: player),
        const SizedBox(width: AppSpacing.xl),
        AppIconButton(
          icon: Icons.skip_next_rounded,
          size: 56,
          iconSize: 34,
          onPressed: player.hasNext ? player.next : null,
        ),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: player.togglePlayPause,
      child: Container(
        width: 72,
        height: 72,
        decoration: const BoxDecoration(
          color: AppColors.accent,
          shape: BoxShape.circle,
          boxShadow: AppShadows.accentGlow,
        ),
        child: player.isBuffering
            ? const Padding(
                padding: EdgeInsets.all(22),
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  valueColor: AlwaysStoppedAnimation(Colors.white),
                ),
              )
            : Icon(
                player.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 38,
              ),
      ),
    );
  }
}

class _PlaybackError extends StatelessWidget {
  const _PlaybackError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.12),
        borderRadius: AppRadius.allMd,
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded,
              size: 18, color: AppColors.danger),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(message, style: AppText.bodySm)),
        ],
      ),
    );
  }
}

class _QueueSheet extends StatelessWidget {
  const _QueueSheet({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final upcoming = player.queue;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: AppSpacing.md),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.borderStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: SectionHeader(
                title: 'Up next',
                subtitle: pluralize(upcoming.length, 'song'),
              ),
            ),
            Flexible(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                itemCount: upcoming.length,
                itemBuilder: (context, index) {
                  final track = upcoming[index];
                  final isCurrent = index == player.index;
                  return ListTile(
                    dense: true,
                    leading: Artwork(
                      size: 40,
                      path: track.artworkPath,
                      seed: track.albumKey,
                    ),
                    title: Text(
                      track.title,
                      style: AppText.titleSm.copyWith(
                        color:
                            isCurrent ? AppColors.accent : AppColors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      track.artist,
                      style: AppText.caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      formatDuration(track.duration),
                      style: AppText.caption,
                    ),
                    onTap: () {
                      player.playAll(
                        upcoming,
                        startIndex: index,
                        queueTitle: player.queueTitle,
                      );
                      Navigator.of(context).pop();
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
