import 'package:flutter/material.dart';

import '../../app/theme/platform.dart';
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
              // Tighter gaps than the rest of the row, because the indicator
              // now carries its own padding out to a thumb-sized target — the
              // spacing you see is unchanged, it just belongs to the control
              // instead of sitting beside it.
              const SizedBox(width: AppSpacing.xs),
              _SyncIndicator(
                state: track.syncState,
                onDownload: widget.onDownload,
                hovered: _hovered,
              ),
              const SizedBox(width: AppSpacing.xs),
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

/// The right-hand end of a row: whether this song is on the device, and — when
/// it isn't — the control that brings it here.
///
/// Two things about the download control were wrong for a phone, and neither
/// mattered while pairing ended by fetching the whole library. Both matter the
/// moment someone is choosing songs one at a time.
///
/// It was drawn in the same tertiary grey as the duration printed beside it, so
/// the one thing in the row you can act on looked like the label you can't. It
/// now carries the accent, which everywhere else in this app means "this does
/// something". And only the glyph itself listened for taps — eighteen points,
/// under half what Apple asks of a control, and small enough that a near miss
/// reads as the app ignoring you. It is now a 34-point square: not the full 44,
/// because a row this dense cannot spare that much width for something which is
/// not the row's main action, but close to double what it was. Every state
/// occupies the same square, so rows line up whether or not there is anything
/// to press.
class _SyncIndicator extends StatelessWidget {
  const _SyncIndicator({
    required this.state,
    required this.hovered,
    this.onDownload,
  });

  static const double _target = 34;

  final SyncState state;
  final bool hovered;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case SyncState.downloaded:
        // Downloaded is the normal case; a quiet dot rather than a badge.
        return _box(
          Icon(
            Icons.check_circle_rounded,
            size: 15,
            color: AppColors.textTertiary.withValues(alpha: 0.7),
          ),
        );
      case SyncState.downloading:
        return _box(const AdaptiveSpinner(size: 15));
      case SyncState.failed:
        return _button(
          tooltip: 'Transfer failed — tap to retry',
          semanticLabel: 'Retry download',
          child: const Icon(Icons.error_outline_rounded,
              size: 18, color: AppColors.warning),
        );
      case SyncState.remote:
        if (onDownload == null) {
          return const SizedBox(width: _target, height: _target);
        }
        return _button(
          tooltip: 'Download to this device',
          semanticLabel: 'Download to this device',
          child: const Icon(
            Icons.arrow_circle_down_rounded,
            size: 20,
            color: AppColors.accent,
          ),
        );
    }
  }

  Widget _box(Widget child) => SizedBox(
        width: _target,
        height: _target,
        child: Center(child: child),
      );

  Widget _button({
    required String tooltip,
    required String semanticLabel,
    required Widget child,
  }) {
    final gesture = GestureDetector(
      onTap: onDownload == null
          ? null
          : () {
              // Nothing visible happens for a moment — the request goes to
              // the computer before the row can change — so the phone
              // answers in the hand straight away.
              Haptics.tap();
              onDownload!();
            },
      // The whole square, not just the glyph inside it.
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: _target,
        height: _target,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hovered ? AppColors.surfaceHover : Colors.transparent,
          shape: BoxShape.circle,
        ),
        child: child,
      ),
    );

    // Real Windows skips the hover popup: this button lives in a scrolling
    // list of many, exactly the Tooltip-in-a-ListView combination that
    // corrupts the accessibility tree until the process crashes — see
    // AppPlatform.isWindowsDevice. Narrator still gets the words, carried on
    // the semantics node's own tooltip property instead.
    final onWindows = AppPlatform.isWindowsDevice;
    return Semantics(
      button: true,
      label: semanticLabel,
      tooltip: onWindows ? tooltip : null,
      child: onWindows ? gesture : Tooltip(message: tooltip, child: gesture),
    );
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
