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

import 'tokens.dart';

/// The accent, expressed as the seven-stop swatch WinUI expects.
///
/// Fluent asks for a range so it can tint hovers, pressed states and disabled
/// text from one colour. Supplying only the base would leave those states to
/// the default blue, which is exactly the mismatch this file exists to avoid.
final fluent.AccentColor appAccentColor = fluent.AccentColor.swatch({
  'darkest': const Color(0xFF7A2418),
  'darker': const Color(0xFF9E2E1F),
  'dark': AppColors.accentPressed,
  'normal': AppColors.accent,
  'light': const Color(0xFFF47059),
  'lighter': const Color(0xFFF89079),
  'lightest': const Color(0xFFFBB09E),
});

/// The dark WinUI theme this app uses on Windows.
fluent.FluentThemeData buildFluentTheme() {
  final base = fluent.FluentThemeData.dark();

  return base.copyWith(
    accentColor: appAccentColor,
    scaffoldBackgroundColor: AppColors.canvas,
    micaBackgroundColor: AppColors.canvas,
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
        backgroundColor: AppColors.chrome,
        highlightColor: AppColors.accent,
        selectedIconColor: fluent.WidgetStatePropertyAll(AppColors.accent),
        unselectedIconColor:
            fluent.WidgetStatePropertyAll(AppColors.textTertiary),
        selectedTextStyle: fluent.WidgetStatePropertyAll(
          AppText.label.copyWith(color: AppColors.textPrimary),
        ),
        unselectedTextStyle: fluent.WidgetStatePropertyAll(
          AppText.label.copyWith(color: AppColors.textSecondary),
        ),
      ),
    ),
  );
}
