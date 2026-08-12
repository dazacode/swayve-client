import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../services/artwork_palette.dart';

/// A vertical wash of the artwork's own colour, fading into the app canvas.
///
/// Used behind Now Playing and the album / artist headers. The colour arrives
/// asynchronously the first time a cover is seen, so it cross-fades in rather
/// than popping; on every later visit [ArtworkPalette.cached] has the answer
/// already and the first frame is correct.
class AmbientBackdrop extends StatefulWidget {
  const AmbientBackdrop({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.intensity = 0.55,
    this.stop = 0.62,
    super.key,
  });

  final Widget child;
  final String? artworkPath;

  /// Album or artist key, used for the generated colour when there is no image.
  final String seed;

  /// How much of the tint is blended over the canvas at the top edge.
  final double intensity;

  /// Where the gradient has fully returned to the canvas colour, 0..1.
  final double stop;

  @override
  State<AmbientBackdrop> createState() => _AmbientBackdropState();
}

class _AmbientBackdropState extends State<AmbientBackdrop> {
  /// What the very first frame paints. When the cover has been seen before
  /// this is already the right colour, so returning to a screen doesn't replay
  /// the fade-in.
  late final Color _initial = ArtworkPalette.cached(widget.artworkPath) ??
      ArtworkPalette.seedColor(widget.seed);

  late Color _tint = _initial;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(AmbientBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkPath != widget.artworkPath ||
        oldWidget.seed != widget.seed) {
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final path = widget.artworkPath;
    final color = await ArtworkPalette.resolve(path, seed: widget.seed);
    // The user may have skipped to another song while this was decoding.
    if (!mounted || path != widget.artworkPath) return;
    if (color == _tint) return;
    setState(() => _tint = color);
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(begin: _initial, end: _tint),
      duration: AppMotion.slow,
      curve: AppMotion.curve,
      builder: (context, color, child) {
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.alphaBlend(
                  (color ?? _tint).withValues(alpha: widget.intensity),
                  AppColors.canvas,
                ),
                AppColors.canvas,
              ],
              stops: [0, widget.stop],
            ),
          ),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
