import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../../app/theme/platform.dart';
import '../theme/music_theme.dart';

/// How strong a [GlassSurface]'s material reads.
///
/// Named for where each is used rather than for a blur radius, because the
/// tier is a design decision (how much this surface should recede) and the
/// sigma/fill numbers behind it are an implementation detail that can move
/// without call sites caring.
enum GlassTier {
  /// A small capsule or pill sitting over an already-opaque field — a
  /// secondary control on Now Playing, a floating chip. Lightest touch:
  /// there is no live artwork behind it to blur, so this tier is really
  /// asking for a lit, translucent *look* more than for optical blur.
  chip,

  /// A menu, sheet or overlay panel — enough material to separate it from
  /// whatever is scrolling underneath without going as heavy as the nav bar,
  /// which has to hold that separation for the life of the app.
  sheet,

  /// The bottom tab bar. The strongest material, because it sits over
  /// scrolling content permanently. Unchanged from before this was pulled
  /// out of `_TabBar` — same sigmas, same fill.
  nav,
}

/// A translucent, blurred material in the Apple sense.
///
/// [AppPlatform.usesLiquidGlass] picks iOS 26's tinted "Liquid Glass" pass;
/// [AppPlatform.isCupertino] alone picks the flatter pre-26 frosted blur;
/// anything else gets an opaque fill with no blur, because blurred chrome is
/// an Apple idiom and a Material surface separates by surface value instead
/// (see `_TabBar`'s own note, which this preserves rather than overrides).
///
/// Pulled out of the tab bar so a second surface — Now Playing's secondary
/// controls, a sheet — can ask for the same material without copying the
/// filter math. [GlassTier.nav]'s behaviour is unchanged from before the
/// extraction: same sigmas, same fill alphas, verified by screenshot rather
/// than re-derived.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    required this.tier,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.tint,
    this.border = false,
    super.key,
  });

  final GlassTier tier;
  final Widget child;
  final BorderRadius borderRadius;

  /// Replaces [MusicTheme.playerSurface] as the material's own colour — an
  /// artwork-derived tint on Now Playing, say, so the material reads as
  /// tinted glass over that record's colour rather than the player's own
  /// neutral surface.
  final Color? tint;

  /// Whether to draw the hairline/lit-edge treatment [_TabBar] uses along the
  /// surface's top. Only worth it on a surface with one clear "outer" edge —
  /// a bar or a sheet — not on a chip that is bordered on every side.
  final bool border;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final fill = tint ?? music.playerSurface;

    if (!AppPlatform.isCupertino) {
      return ClipRRect(
        borderRadius: borderRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: borderRadius,
            border: border
                ? Border(top: BorderSide(color: music.playerBorder))
                : null,
          ),
          child: child,
        ),
      );
    }

    final glass = AppPlatform.usesLiquidGlass;
    final filter = glass ? _liquidGlassFilters[tier]! : _frostedFilters[tier]!;
    final alpha = glass ? _glassFill[tier]! : _frostedFill[tier]!;

    // Clipped, because a `BackdropFilter` with nothing bounding it filters
    // the entire layer behind it rather than its own rectangle.
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: filter,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill.withValues(alpha: alpha),
            borderRadius: borderRadius,
            border: border
                ? Border(
                    top: BorderSide(
                      // Glass is lit along its edge rather than outlined: a
                      // hairline of near-white reads as light catching the
                      // lip of the material. Frosted blur keeps an ordinary
                      // divider, because flat translucency is a surface and
                      // surfaces have borders.
                      color: glass
                          ? music.textPrimary.withValues(alpha: _glassEdgeInk)
                          : music.playerBorder,
                    ),
                  )
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Sigmas are logical pixels of blur radius. 18/28 (the nav tier) are
/// unchanged from `_TabBar`'s original constants: 18 is enough that a 44pt
/// album cover passing behind the bar has no recognisable edge left, 28 is
/// the heavier pass iOS 26 uses. The lighter tiers scale down from there —
/// a chip has less to hide behind it than a full-width bar does.
const Map<GlassTier, double> _frostedSigma = {
  GlassTier.chip: 12,
  GlassTier.sheet: 16,
  GlassTier.nav: 18,
};
const Map<GlassTier, double> _glassSigma = {
  GlassTier.chip: 20,
  GlassTier.sheet: 24,
  GlassTier.nav: 28,
};

/// How much of the surface survives. Thinner glass is the point of Liquid
/// Glass; the saturation boost below is what stops the thinner fill washing
/// the colour out. `nav`'s values (0.78 / 0.58) are unchanged from `_TabBar`.
const Map<GlassTier, double> _frostedFill = {
  GlassTier.chip: 0.55,
  GlassTier.sheet: 0.70,
  GlassTier.nav: 0.78,
};
const Map<GlassTier, double> _glassFill = {
  GlassTier.chip: 0.42,
  GlassTier.sheet: 0.52,
  GlassTier.nav: 0.58,
};

/// The lit lip on Liquid Glass, as an alpha over [MusicTheme.textPrimary].
const double _glassEdgeInk = 0.12;

/// 1.4 is a stretch you can see on a sleeve and cannot see on a grey list —
/// past about 1.6 a saturated cover starts bleeding colour up into the
/// labels. Unchanged from `_TabBar`'s original constant.
const double _glassSaturation = 1.4;

final Map<GlassTier, ui.ImageFilter> _frostedFilters = {
  for (final tier in GlassTier.values)
    tier: ui.ImageFilter.blur(
      sigmaX: _frostedSigma[tier]!,
      sigmaY: _frostedSigma[tier]!,
    ),
};

/// Blur, then saturate — in that order, because blurring averages
/// neighbouring pixels (which desaturates), so pushing saturation back up
/// *after* the average is what gives Liquid Glass its tinted look instead of
/// turning whatever is behind it to fog.
final Map<GlassTier, ui.ImageFilter> _liquidGlassFilters = {
  for (final tier in GlassTier.values)
    tier: ui.ImageFilter.compose(
      outer: ui.ColorFilter.matrix(_saturationMatrix(_glassSaturation)),
      inner: ui.ImageFilter.blur(
        sigmaX: _glassSigma[tier]!,
        sigmaY: _glassSigma[tier]!,
      ),
    ),
};

/// The standard luminance-preserving saturation matrix, written out rather
/// than pasted as twenty magic numbers.
///
/// Rec. 709 weights. Every row is `lum * (1 - s)` with `s` added on the
/// diagonal, which is what makes it luminance-preserving: a grey input comes
/// out unchanged and only chroma is stretched, so glass over a black-and-
/// white sleeve looks exactly as it did before.
List<double> _saturationMatrix(double s) {
  const lumR = 0.2126;
  const lumG = 0.7152;
  const lumB = 0.0722;
  final r = lumR * (1 - s);
  final g = lumG * (1 - s);
  final b = lumB * (1 - s);
  return <double>[
    r + s, g, b, 0, 0, //
    r, g + s, b, 0, 0, //
    r, g, b + s, 0, 0, //
    0, 0, 0, 1, 0, //
  ];
}
