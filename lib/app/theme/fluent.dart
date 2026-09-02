/// The WinUI theme, built out of this app's own tokens.
///
/// `fluent_ui` brings Windows' real controls — the navigation view, toggle
/// switches, content dialogs, info bars — and this file is what stops them
/// arriving in Microsoft's default blue-on-grey. The palette, the accent and the
/// type scale all still come from [AppColors] and [AppText], because the app
/// should look like itself on Windows, not like every other WinUI app.
///
/// Every fluent import in this project is prefixed, because `fluent_ui` and
/// `material` both export `Colors`, `Card`, `Divider`, `IconButton`, `Slider`,
/// `Tooltip` and `showDialog`. Importing both unprefixed produces a wall of
/// ambiguity errors, and hiding names one at a time rots the moment the package
/// adds another.
library;

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/widgets.dart';

import '../../design/tokens/app_colors.dart';
import '../../design/tokens/app_type.dart';
import '../../design/theme/ground_palette.dart';

/// The accent, expressed as the seven-stop swatch WinUI expects.
///
/// Fluent asks for a range so it can tint hovers, pressed states and disabled
/// text from one colour. Supplying only the base would leave those states to
/// the default blue, which is exactly the mismatch this file exists to avoid.
///
/// The stops are one hue walked through lightness rather than seven unrelated
/// colours, and the hue is whatever the app is currently wearing — so a WinUI
/// hover on Windows agrees with the play button beside it even after the accent
/// has followed the music somewhere else.
fluent.AccentColor accentSwatch(Color accent) {
  final hsl = HSLColor.fromColor(accent);
  Color at(double lightness) =>
      hsl.withLightness(lightness.clamp(0.0, 1.0)).toColor();

  return fluent.AccentColor.swatch({
    'darkest': at(hsl.lightness - 0.30),
    'darker': at(hsl.lightness - 0.20),
    'dark': at(hsl.lightness - 0.10),
    'normal': accent,
    'light': at(hsl.lightness + 0.09),
    'lighter': at(hsl.lightness + 0.18),
    'lightest': at(hsl.lightness + 0.27),
  });
}

/// The WinUI theme this app uses on Windows, wearing [accent] on [ground].
///
/// [ground] is threaded in rather than read from a constant because Windows has
/// had a system-wide light mode for years and this is the half of the product
/// Microsoft draws. A `FluentThemeData.dark()` sitting under a light Material
/// theme is not a subtle mismatch — it is a near-black navigation pane down the
/// side of a white page, on the one platform where the user is most likely to
/// have every other window agreeing with each other.
///
/// The rejected alternative was to keep this dark always, on the argument that
/// the navigation pane is chrome and chrome can be its own thing. That argument
/// works for a title bar and stops working at the width of a navigation pane.
fluent.FluentThemeData buildFluentTheme({
  // Signal Blue. Was `AppColors.brandAccent` from the legacy token file, which
  // held byte-for-byte the same `0xFF4D6BFF` — this is the same colour reached
  // through the one palette that is still alive.
  Color accent = AppColors.accent,
  GroundPalette ground = GroundPalette.dark,
}) {
  final base = ground.brightness == Brightness.dark
      ? fluent.FluentThemeData.dark()
      : fluent.FluentThemeData.light();

  return base.copyWith(
    accentColor: accentSwatch(accent),
    scaffoldBackgroundColor: ground.canvas,
    micaBackgroundColor: ground.canvas,
    // WinUI's own font ramp, re-pointed at this app's sizes and colours so a
    // Fluent control sitting next to one of the app's cards agrees with it.
    //
    // Every style states its colour, because `AppType`'s carry none — see
    // `docs/DESIGN_SYSTEM.md` on why a type token is size, weight, tracking
    // and leading and nothing else. Stating it here is also a fix rather than
    // a formality: the legacy ramp this replaced baked in the *dark* ground's
    // ink as a constant, so every Fluent control on Windows in light mode was
    // being handed near-white type to draw on a white page. `ground` has been
    // threaded into this function for a while; the typography was the half
    // that never read it.
    typography: base.typography.merge(
      fluent.Typography.raw(
        display: AppType.display.copyWith(color: ground.textPrimary),
        title: AppType.heading.copyWith(color: ground.textPrimary),
        subtitle: AppType.section.copyWith(color: ground.textPrimary),
        bodyLarge: AppType.title.copyWith(color: ground.textPrimary),
        // WinUI asks for a heavier body rather than a larger one here, and
        // `AppType` has no separate weight of `title`, so the weight is stated
        // rather than reached for.
        bodyStrong: AppType.title.copyWith(
          color: ground.textPrimary,
          fontWeight: FontWeight.w600,
        ),
        body: AppType.body.copyWith(color: ground.textPrimary),
        caption: AppType.caption.copyWith(color: ground.textSecondary),
      ),
    ),
    navigationPaneTheme: base.navigationPaneTheme.merge(
      fluent.NavigationPaneThemeData(
        backgroundColor: ground.surface,
        highlightColor: accent,
        selectedIconColor: fluent.WidgetStatePropertyAll(accent),
        unselectedIconColor: fluent.WidgetStatePropertyAll(ground.textDisabled),
        selectedTextStyle: fluent.WidgetStatePropertyAll(
          AppType.control.copyWith(color: ground.textPrimary),
        ),
        unselectedTextStyle: fluent.WidgetStatePropertyAll(
          AppType.control.copyWith(color: ground.textSecondary),
        ),
      ),
    ),
  );
}
