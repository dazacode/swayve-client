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

import '../../design/theme/ground_palette.dart';
import 'tokens.dart';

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
  Color accent = AppColors.brandAccent,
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
    typography: base.typography.merge(
      fluent.Typography.raw(
        display: AppText.display,
        title: AppText.headline,
        subtitle: AppText.titleLg,
        bodyLarge: AppText.titleMd,
        bodyStrong: AppText.titleSm,
        body: AppText.body,
        caption: AppText.caption,
      ),
    ),
    navigationPaneTheme: base.navigationPaneTheme.merge(
      fluent.NavigationPaneThemeData(
        backgroundColor: ground.surface,
        highlightColor: accent,
        selectedIconColor: fluent.WidgetStatePropertyAll(accent),
        unselectedIconColor:
            fluent.WidgetStatePropertyAll(ground.textDisabled),
        selectedTextStyle: fluent.WidgetStatePropertyAll(
          AppText.label.copyWith(color: ground.textPrimary),
        ),
        unselectedTextStyle: fluent.WidgetStatePropertyAll(
          AppText.label.copyWith(color: ground.textSecondary),
        ),
      ),
    ),
  );
}
