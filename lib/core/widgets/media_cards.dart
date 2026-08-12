import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../models/collections.dart';
import '../utils/formatting.dart';
import 'app_surface.dart';
import 'artwork.dart';

/// Album tile for grids and horizontal shelves.
class AlbumCard extends StatelessWidget {
  const AlbumCard({
    required this.album,
    required this.onTap,
    this.onPlay,
    this.width,
    super.key,
  });

  final Album album;
  final VoidCallback onTap;
  final VoidCallback? onPlay;
  final double? width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: HoverLift(
        builder: (context, hovered) {
          return GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: 1,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final size = constraints.maxWidth;
                        return Stack(
                          children: [
                            Artwork(
                              size: size,
                              path: album.artworkPath,
                              seed: album.key,
                              radius: AppRadius.allMd,
                            ),
                            if (hovered)
                              Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.allMd,
                                    color: Colors.black.withValues(alpha: 0.28),
                                  ),
                                ),
                              ),
                            if (onPlay != null)
                              Positioned(
                                right: AppSpacing.sm,
                                bottom: AppSpacing.sm,
                                child: AnimatedOpacity(
                                  opacity: hovered ? 1 : 0,
                                  duration: AppMotion.fast,
                                  child: _PlayFab(onPressed: onPlay!),
                                ),
                              ),
                            if (!album.isFullyDownloaded)
                              Positioned(
                                left: AppSpacing.sm,
                                top: AppSpacing.sm,
                                child: _PendingBadge(
                                  pending:
                                      album.tracks.length - album.downloadedCount,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    album.name,
                    style: AppText.titleSm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    album.artist,
                    style: AppText.bodySm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Circular artist tile.
class ArtistCard extends StatelessWidget {
  const ArtistCard({
    required this.artist,
    required this.onTap,
    this.width,
    super.key,
  });

  final Artist artist;
  final VoidCallback onTap;
  final double? width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: HoverLift(
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AspectRatio(
                  aspectRatio: 1,
                  child: LayoutBuilder(
                    builder: (context, constraints) => Artwork(
                      size: constraints.maxWidth,
                      path: artist.artworkPath,
                      seed: artist.key,
                      radius: BorderRadius.circular(constraints.maxWidth),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  artist.name,
                  style: AppText.titleSm,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 2),
                Text(
                  pluralize(artist.tracks.length, 'song'),
                  style: AppText.caption,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayFab extends StatelessWidget {
  const _PlayFab({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        width: 44,
        height: 44,
        decoration: const BoxDecoration(
          color: AppColors.accent,
          shape: BoxShape.circle,
          boxShadow: AppShadows.raised,
        ),
        child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 26),
      ),
    );
  }
}

class _PendingBadge extends StatelessWidget {
  const _PendingBadge({required this.pending});

  final int pending;

  @override
  Widget build(BuildContext context) {
    if (pending <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: AppColors.scrim,
        borderRadius: AppRadius.allPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_download_outlined,
              size: 11, color: AppColors.textSecondary),
          const SizedBox(width: 4),
          Text('$pending', style: AppText.caption),
        ],
      ),
    );
  }
}

/// A horizontally scrolling shelf of cards, used on the home screen.
///
/// Both dimensions are worked out rather than fixed, for two reasons a phone
/// makes obvious and a desktop window never does:
///
/// * **Width.** A card sized for a desktop shelf eats nearly half a phone
///   screen, leaving one and a bit visible and no sense that the row scrolls.
///   The card is a fraction of the viewport, capped so it can't get silly on a
///   wide window.
/// * **Height.** A hard-coded height is a bet that the labels underneath are a
///   known size. iOS Dynamic Type breaks that bet — text set larger than
///   default overflows a fixed shelf, and the row is clipped. Deriving it from
///   the artwork plus the actual scaled line heights means the shelf grows with
///   the text instead of cutting it off.
class MediaShelf extends StatelessWidget {
  const MediaShelf({
    required this.itemCount,
    required this.itemBuilder,
    this.maxItemWidth = 168,
    this.padding = const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    super.key,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;

  /// Upper bound on card width; narrow viewports get less.
  final double maxItemWidth;

  final EdgeInsets padding;

  /// How much of the next card peeks in, which is what tells someone the row
  /// scrolls sideways at all.
  static const _visibleCards = 2.2;

  @override
  Widget build(BuildContext context) {
    // Clamped: respecting Dynamic Type matters, but a shelf that tracks the
    // largest accessibility sizes literally would leave no room for artwork.
    final textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4);

    return LayoutBuilder(
      builder: (context, constraints) {
        final available =
            constraints.maxWidth - padding.horizontal + AppSpacing.lg;
        final itemWidth = available.isFinite
            ? (available / _visibleCards - AppSpacing.lg)
                .clamp(120.0, maxItemWidth)
            : maxItemWidth;

        // Artwork is square, then the two label lines beneath it.
        const labelBlock = 40.0;
        final height =
            itemWidth + AppSpacing.md + (labelBlock * textScale) + 4;

        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            itemCount: itemCount,
            clipBehavior: Clip.none,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.lg),
            itemBuilder: (context, index) => SizedBox(
              width: itemWidth,
              child: itemBuilder(context, index),
            ),
          ),
        );
      },
    );
  }
}
