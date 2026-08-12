import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../models/track.dart';
import '../utils/formatting.dart';
import '../utils/haptics.dart';
import 'adaptive.dart';
import 'artwork.dart';

/// A single song row. Used by every list in the app so songs look and behave
/// identically wherever they appear.
class TrackTile extends StatefulWidget {
  const TrackTile({
    required this.track,
    this.onTap,
    this.onDownload,
    this.onMore,
    this.isActive = false,
    this.isPlaying = false,
    this.showArtwork = true,
    this.trackNumber,
    super.key,
  });

  final Track track;
  final VoidCallback? onTap;
  final VoidCallback? onDownload;
  final VoidCallback? onMore;
  final bool isActive;
  final bool isPlaying;
  final bool showArtwork;

  /// Shown instead of artwork inside album listings.
  final int? trackNumber;

  @override
  State<TrackTile> createState() => _TrackTileState();
}

class _TrackTileState extends State<TrackTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final titleColor =
        widget.isActive ? AppColors.accent : AppColors.textPrimary;

    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        // On a phone there is no hover to reveal the "more" button, so the row
        // itself is the affordance — press and hold, as everywhere else in iOS.
        onLongPress: widget.onMore == null
            ? null
            : () {
                Haptics.press();
                widget.onMore!();
              },
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          // A resting surface, not just a hover wash. A run of bare rows on a
          // near-black background reads as a wall of text; giving each one an
          // edge is what turns the list into a set of things you can point at.
          decoration: BoxDecoration(
            color: widget.isActive
                ? AppColors.accentWash
                : (_hovered ? AppColors.surfaceHigh : AppColors.surface),
            borderRadius: AppRadius.allMd,
          ),
          child: Row(
            children: [
              _leading(),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      track.title,
                      style: AppText.titleSm.copyWith(color: titleColor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      track.artist,
                      style: AppText.bodySm,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              _SyncIndicator(
                state: track.syncState,
                onDownload: widget.onDownload,
                hovered: _hovered,
              ),
              const SizedBox(width: AppSpacing.md),
              Text(
                formatDuration(track.duration),
                style: AppText.caption,
              ),
              if (widget.onMore != null) ...[
                const SizedBox(width: AppSpacing.xs),
                // Always drawn rather than revealed on hover: a control that
                // only exists once the pointer is over it can't be found by
                // anyone who hasn't already learnt it's there.
                _MoreButton(onPressed: widget.onMore!, visible: true),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _leading() {
    if (widget.trackNumber != null && !widget.showArtwork) {
      return SizedBox(
        width: 28,
        child: widget.isPlaying
            ? const _EqualizerBars()
            : Text(
                '${widget.trackNumber}',
                textAlign: TextAlign.center,
                style: AppText.bodySm.copyWith(
                  color: widget.isActive
                      ? AppColors.accent
                      : AppColors.textTertiary,
                ),
              ),
      );
    }

    return Stack(
      alignment: Alignment.center,
      children: [
        Artwork(
          size: AppSizes.listArtwork,
          path: widget.track.artworkPath,
          seed: widget.track.albumKey,
        ),
        if (_hovered && widget.onTap != null)
          Container(
            width: AppSizes.listArtwork,
            height: AppSizes.listArtwork,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: AppRadius.allSm,
            ),
            child: Icon(
              widget.isPlaying
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              color: Colors.white,
              size: 22,
            ),
          ),
      ],
    );
  }
}

class _SyncIndicator extends StatelessWidget {
  const _SyncIndicator({
    required this.state,
    required this.hovered,
    this.onDownload,
  });

  final SyncState state;
  final bool hovered;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case SyncState.downloaded:
        // Downloaded is the normal case; a quiet dot rather than a badge.
        return Icon(
          Icons.check_circle_rounded,
          size: 15,
          color: AppColors.textTertiary.withValues(alpha: 0.7),
        );
      case SyncState.downloading:
        return const AdaptiveSpinner(size: 15);
      case SyncState.failed:
        return GestureDetector(
          onTap: onDownload,
          child: const Tooltip(
            message: 'Transfer failed — tap to retry',
            child: Icon(Icons.error_outline_rounded,
                size: 16, color: AppColors.warning),
          ),
        );
      case SyncState.remote:
        if (onDownload == null) return const SizedBox(width: 15);
        return GestureDetector(
          onTap: onDownload,
          child: Tooltip(
            message: 'Download to this device',
            child: Icon(
              Icons.arrow_circle_down_rounded,
              size: 18,
              color: hovered ? AppColors.accent : AppColors.textTertiary,
            ),
          ),
        );
    }
  }
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.onPressed, required this.visible});

  final VoidCallback onPressed;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: visible ? 1 : 0.35,
      duration: AppMotion.fast,
      child: GestureDetector(
        onTap: onPressed,
        child: const Padding(
          padding: EdgeInsets.all(AppSpacing.xs),
          child: Icon(Icons.more_horiz_rounded,
              size: 18, color: AppColors.textTertiary),
        ),
      ),
    );
  }
}

/// Three animated bars marking the row that's currently sounding.
class _EqualizerBars extends StatefulWidget {
  const _EqualizerBars();

  @override
  State<_EqualizerBars> createState() => _EqualizerBarsState();
}

class _EqualizerBarsState extends State<_EqualizerBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 28,
      height: 16,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(3, (i) {
              final phase = (_controller.value + i * 0.33) % 1.0;
              final height = 5 + 9 * (0.5 - (phase - 0.5).abs()) * 2;
              return Container(
                width: 3,
                height: height,
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: const BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: AppRadius.allPill,
                ),
              );
            }),
          );
        },
      ),
    );
  }
}
