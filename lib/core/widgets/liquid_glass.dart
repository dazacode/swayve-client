import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../../app/theme/tokens.dart';

/// Apple's Liquid Glass, approximated with the primitives Flutter has.
///
/// Flutter 3.44 ships no Liquid Glass widget — the framework has continuous
/// corners (`RSuperellipse`) and composable backdrop filters, but nothing that
/// draws the material itself. So this builds it from four observable
/// properties of the real thing:
///
/// 1. **Blur.** What's behind is diffused, as in the older frosted material.
/// 2. **Vibrancy.** Glass *amplifies* the colour behind it rather than washing
///    it out, so the backdrop is saturated before it is blurred. This is the
///    single biggest difference from the flat iOS 18 material, and the reason
///    album art glows through a Liquid Glass tab bar.
/// 3. **A specular edge.** Light catches the rim, brightest where it faces the
///    light and fading around the curve. Without it the shape reads as a flat
///    translucent panel instead of something with thickness.
/// 4. **Continuous corners.** Apple's squircle, not a circular arc.
///
/// What it does **not** do is refract — real Liquid Glass bends what is behind
/// its edges, which needs a fragment shader sampling the backdrop. That is the
/// one visible gap, and the place to start if this is ever taken further.
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(AppRadius.lg)),
    this.tint = AppColors.chrome,
    this.tintOpacity = 0.42,
    this.blurSigma = 28,
    this.saturation = 1.7,
    this.border,
    this.edgeHighlight = true,
    super.key,
  });

  final Widget child;
  final BorderRadius borderRadius;

  /// Colour mixed over the blurred backdrop. Kept faint — glass is mostly what
  /// is behind it.
  final Color tint;
  final double tintOpacity;
  final double blurSigma;

  /// How much the backdrop's colour is amplified. 1.0 leaves it untouched.
  final double saturation;

  /// Drawn *outside* the specular rim, e.g. a hairline separating a tab bar
  /// from the content above it.
  final Border? border;

  /// Whether to light the rim.
  ///
  /// Only true for glass that *floats* — a capsule, a card, a bar with air
  /// around it. A surface welded to the edge of the screen has no free edge to
  /// catch light, and drawing one puts a bright line across the bottom of the
  /// display that reads as a rendering fault rather than a material.
  final bool edgeHighlight;

  /// Saturating colour matrix, in the 4x5 form `ColorFilter.matrix` expects.
  static List<double> _saturate(double s) {
    // Luminance weights, so grey stays grey while colour is pushed outwards.
    const lr = 0.213, lg = 0.715, lb = 0.072;
    final ir = (1 - s) * lr, ig = (1 - s) * lg, ib = (1 - s) * lb;
    return <double>[
      ir + s, ig,     ib,     0, 0,
      ir,     ig + s, ib,     0, 0,
      ir,     ig,     ib + s, 0, 0,
      0,      0,      0,      1, 0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ClipRSuperellipse(
      borderRadius: borderRadius,
      child: BackdropFilter(
        // Saturate first, then blur: blurring an already-vivid backdrop keeps
        // the colour, whereas saturating an averaged grey has nothing to lift.
        filter: ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          inner: ColorFilter.matrix(_saturate(saturation)),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(color: tint.withValues(alpha: tintOpacity)),
          child: CustomPaint(
            foregroundPainter:
                edgeHighlight ? _SpecularEdgePainter(borderRadius) : null,
            child: border == null
                ? child
                : DecoratedBox(
                    decoration: BoxDecoration(
                      border: border,
                      borderRadius: borderRadius,
                    ),
                    child: child,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Strokes the rim so the shape reads as a lit edge rather than a cut-out.
///
/// The gradient runs top-left to bottom-right: bright where the light would
/// strike, almost gone on the shadowed side, with a faint bounce along the
/// bottom edge — the same trick a glass button in the real world plays.
class _SpecularEdgePainter extends CustomPainter {
  const _SpecularEdgePainter(this.borderRadius);

  final BorderRadius borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (rect.isEmpty) return;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0x8CFFFFFF), // Lit rim.
          Color(0x1FFFFFFF),
          Color(0x0AFFFFFF), // Shadowed side.
          Color(0x3DFFFFFF), // Bounce off whatever is below.
        ],
        stops: [0, 0.35, 0.65, 1],
      ).createShader(rect);

    // Inset by half the stroke so the line sits inside the clip rather than
    // being shaved in half by it.
    canvas.drawRSuperellipse(
      borderRadius.toRSuperellipse(rect.deflate(0.5)),
      paint,
    );
  }

  @override
  bool shouldRepaint(_SpecularEdgePainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius;
}
