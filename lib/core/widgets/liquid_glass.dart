import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../app/theme/tokens.dart';

/// Apple's Liquid Glass.
///
/// The material is now drawn by `liquid_glass_widgets`, which renders it in a
/// fragment shader: real refraction that bends what is behind the edges,
/// chromatic aberration along the rim, and a specular highlight that tracks the
/// light angle. Those are the parts that cannot be built out of a
/// `BackdropFilter`, and their absence was the one honest gap in the version
/// this replaces.
///
/// The API is unchanged on purpose. Everything that already asked for glass —
/// the tab bar, the mini player — keeps working without knowing the renderer
/// swapped underneath it.
///
/// **Still gated to iOS 26 and later.** `AdaptiveChrome` decides from
/// `AppPlatform.material`; older releases keep the flat translucency that was
/// correct for that decade. Shipping glass to iOS 18 looks gaudy in exactly the
/// way shipping flat blur to iOS 26 looks unmaintained.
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

  /// Colour mixed over the refracted backdrop. Kept faint — glass is mostly
  /// what is behind it.
  final Color tint;
  final double tintOpacity;

  /// Diffusion of the backdrop, in the same units the old implementation used.
  /// The shader takes a much smaller number for the same visual weight, so it
  /// is scaled rather than passed through.
  final double blurSigma;

  /// How much the backdrop's colour is amplified. 1.0 leaves it untouched.
  final double saturation;

  /// Drawn *outside* the glass, e.g. a hairline separating a tab bar from the
  /// content above it.
  final Border? border;

  /// Whether the rim is lit.
  ///
  /// Only true for glass that *floats* — a capsule, a card, a bar with air
  /// around it. A surface welded to the edge of the screen has no free edge to
  /// catch light, and lighting one puts a bright line across the bottom of the
  /// display that reads as a rendering fault rather than a material.
  final bool edgeHighlight;

  @override
  Widget build(BuildContext context) {
    final glass = GlassContainer(
      shape: LiquidRoundedSuperellipse(borderRadius: borderRadius.topLeft.x),
      settings: LiquidGlassSettings(
        glassColor: tint.withValues(alpha: tintOpacity),
        // The shader's blur is not the same quantity as a Gaussian sigma; a
        // fifth of it lands on the same apparent diffusion.
        blur: blurSigma / 5,
        saturation: saturation,
        // A free-floating edge catches light and splits it. An edge welded to
        // the screen has neither, so both are turned off together rather than
        // leaving a lit rim with no aberration, which looks like a bug.
        lightIntensity: edgeHighlight ? 0.5 : 0,
        fresnelStrength: edgeHighlight ? 1 : 0,
        chromaticAberration: edgeHighlight ? 0.01 : 0,
        glowIntensity: edgeHighlight ? 0.75 : 0,
      ),
      child: child,
    );

    if (border == null) return glass;
    return DecoratedBox(
      decoration: BoxDecoration(border: border, borderRadius: borderRadius),
      child: glass,
    );
  }
}

