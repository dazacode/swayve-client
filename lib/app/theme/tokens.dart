/// The single source of truth for every visual constant in the app.
///
/// This is the "Tailwind" of the project: nothing outside this file should
/// invent a colour, a radius, a font size or a gap. If a screen needs a value
/// that isn't here, the value belongs here first.
library;

import 'package:flutter/widgets.dart';

/// Dark-first palette. One accent, used sparingly, so album artwork carries
/// the colour of the interface.
abstract final class AppColors {
  /// App background, behind everything.
  ///
  /// The neutrals carry a slight blue-violet cast rather than being pure grey.
  /// Next to the accent that reads as one considered palette; a neutral grey
  /// beside a violet accent reads as two unrelated decisions.
  static const canvas = Color(0xFF08080D);

  /// Slightly lifted background used by the desktop sidebar / mobile nav bars.
  static const chrome = Color(0xFF0C0C13);

  /// Default card / surface colour.
  static const surface = Color(0xFF14141C);

  /// Surface for elements sitting on top of another surface (inputs, chips).
  static const surfaceHigh = Color(0xFF1C1C26);

  /// Hover / pressed wash for interactive rows.
  static const surfaceHover = Color(0x12FFFFFF);

  /// Hairline separators and card outlines.
  static const border = Color(0xFF22222D);
  static const borderStrong = Color(0xFF31313E);

  static const textPrimary = Color(0xFFF4F4F8);
  static const textSecondary = Color(0xFFA3A3B2);
  static const textTertiary = Color(0xFF6E6E80);

  /// Brand accent — violet. Play buttons, active nav, progress fills.
  ///
  /// The one part of the palette that is not a compile-time constant, because
  /// Android 12 and later hand out an accent derived from the wallpaper and
  /// this app takes it. See [adoptSystemPalette].
  ///
  /// Everything around it stays fixed. Material You is a hue, not a licence to
  /// repaint the surfaces: the near-black canvas is what lets album artwork
  /// carry the colour of the interface, and a wallpaper-tinted background would
  /// be competing with the very thing it exists to show.
  static Color accent = brandAccent;
  static Color accentPressed = const Color(0xFF5A4BD6);

  /// The lighter end of the accent, for gradients on the brand mark and on the
  /// filled controls that carry it.
  static Color accentLight = const Color(0xFF8B7BF0);

  /// 12% accent wash for selected backgrounds.
  static Color accentWash = const Color(0x1F6C5CE7);

  /// The violet this app is, when nothing else is offered.
  ///
  /// Kept separately from [accent] so the brand identity is still a constant
  /// that can be named — the iOS Live Activity and the Android notification
  /// both hard-code it, because neither is drawn by Flutter and neither can
  /// read a palette chosen at startup.
  static const brandAccent = Color(0xFF6C5CE7);

  /// Takes the system's accent, on the platforms that have one.
  ///
  /// Called once, before the first frame, rather than through a builder
  /// widget: the palette does not change while the app is open, and 366 uses
  /// of these tokens read them as plain statics. Threading an inherited theme
  /// through all of them to express something decided once at launch would be
  /// a great deal of ceremony for no behaviour.
  ///
  /// [seed] is the system's primary colour, or null to go back to the brand.
  static void adoptSystemPalette(Color? seed) {
    if (seed == null) {
      accent = brandAccent;
      accentPressed = const Color(0xFF5A4BD6);
      accentLight = const Color(0xFF8B7BF0);
      accentWash = const Color(0x1F6C5CE7);
      return;
    }

    // The wallpaper's colour arrives at whatever lightness it happens to have,
    // and this palette is read on a near-black background by white text. A
    // pastel would vanish into the canvas and a dark one would swallow the
    // label on top of it, so the hue is kept and the rest is made to behave.
    final hsl = HSLColor.fromColor(seed);
    final usable = hsl
        .withSaturation(hsl.saturation.clamp(0.45, 0.85))
        .withLightness(hsl.lightness.clamp(0.55, 0.72));

    accent = usable.toColor();
    accentPressed = usable.withLightness(usable.lightness - 0.08).toColor();
    accentLight = usable.withLightness(usable.lightness + 0.10).toColor();
    accentWash = accent.withValues(alpha: 0.12);
  }

  static const success = Color(0xFF3ECF7E);
  static const warning = Color(0xFFE7B23C);
  static const danger = Color(0xFFE5484D);

  /// Neutral placeholder gradient stops for artwork that has no image.
  static const placeholderStops = <Color>[
    Color(0xFF2A2A38),
    Color(0xFF17171F),
  ];

  /// Scrim under the mini player / over artwork headers.
  static const scrim = Color(0xCC000000);

  const AppColors._();
}

/// 4pt spacing scale. Use these for padding, margins and gaps.
abstract final class AppSpacing {
  static const none = 0.0;
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const xxxl = 48.0;
  static const huge = 64.0;

  const AppSpacing._();
}

/// Corner radii. Music surfaces are generously rounded.
abstract final class AppRadius {
  static const xs = 6.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const pill = 999.0;

  static const BorderRadius allXs = BorderRadius.all(Radius.circular(xs));
  static const BorderRadius allSm = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius allMd = BorderRadius.all(Radius.circular(md));
  static const BorderRadius allLg = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius allXl = BorderRadius.all(Radius.circular(xl));
  static const BorderRadius allPill = BorderRadius.all(Radius.circular(pill));

  /// Rounded at the top only — the shape of a sheet rising from the bottom.
  static const BorderRadius topXl = BorderRadius.vertical(
    top: Radius.circular(xl),
  );

  const AppRadius._();
}

/// Elevation presets. Kept soft and low-contrast so the UI stays flat and calm.
abstract final class AppShadows {
  static const List<BoxShadow> none = <BoxShadow>[];

  static const List<BoxShadow> card = [
    BoxShadow(color: Color(0x40000000), blurRadius: 16, offset: Offset(0, 6)),
  ];

  static const List<BoxShadow> raised = [
    BoxShadow(color: Color(0x59000000), blurRadius: 28, offset: Offset(0, 12)),
  ];

  static const List<BoxShadow> accentGlow = [
    BoxShadow(color: Color(0x4DF0503A), blurRadius: 24, offset: Offset(0, 8)),
  ];

  const AppShadows._();
}

/// Type scale. Every text style in the app comes from here.
abstract final class AppText {
  static const _family = null; // Platform default (Segoe UI / SF Pro).

  static const display = TextStyle(
    fontFamily: _family,
    fontSize: 34,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.8,
    color: AppColors.textPrimary,
  );

  static const headline = TextStyle(
    fontFamily: _family,
    fontSize: 26,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.5,
    color: AppColors.textPrimary,
  );

  static const titleLg = TextStyle(
    fontFamily: _family,
    fontSize: 20,
    height: 1.25,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: AppColors.textPrimary,
  );

  static const titleMd = TextStyle(
    fontFamily: _family,
    fontSize: 17,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
    color: AppColors.textPrimary,
  );

  static const titleSm = TextStyle(
    fontFamily: _family,
    fontSize: 15,
    height: 1.3,
    fontWeight: FontWeight.w600,
    color: AppColors.textPrimary,
  );

  static const body = TextStyle(
    fontFamily: _family,
    fontSize: 15,
    height: 1.4,
    fontWeight: FontWeight.w400,
    color: AppColors.textPrimary,
  );

  static const bodySm = TextStyle(
    fontFamily: _family,
    fontSize: 13,
    height: 1.4,
    fontWeight: FontWeight.w400,
    color: AppColors.textSecondary,
  );

  static const label = TextStyle(
    fontFamily: _family,
    fontSize: 13,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: AppColors.textPrimary,
  );

  static const caption = TextStyle(
    fontFamily: _family,
    fontSize: 11.5,
    height: 1.2,
    fontWeight: FontWeight.w500,
    color: AppColors.textTertiary,
  );

  /// Small all-caps section eyebrow.
  static const eyebrow = TextStyle(
    fontFamily: _family,
    fontSize: 11,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: 1.1,
    color: AppColors.textTertiary,
  );

  const AppText._();
}

/// Responsive breakpoints, mobile-first like Tailwind's sm/md/lg/xl.
abstract final class AppBreakpoints {
  static const sm = 600.0;
  static const md = 900.0;
  static const lg = 1200.0;
  static const xl = 1500.0;

  const AppBreakpoints._();
}

/// Motion presets. Subtle and quick — never showy.
abstract final class AppMotion {
  static const fast = Duration(milliseconds: 140);
  static const normal = Duration(milliseconds: 240);
  static const slow = Duration(milliseconds: 420);

  static const curve = Curves.easeOutCubic;
  static const emphasized = Curves.easeOutQuint;

  const AppMotion._();
}

/// Fixed sizes for recurring chrome, so layouts agree with each other.
abstract final class AppSizes {
  static const desktopRailWidth = 244.0;
  static const desktopRailCompact = 76.0;
  static const miniPlayerHeight = 68.0;
  static const desktopPlayerBarHeight = 84.0;
  static const bottomNavHeight = 60.0;
  static const listArtwork = 48.0;
  static const gridMinTileWidth = 172.0;

  const AppSizes._();
}
