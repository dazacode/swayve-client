import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';

import '../tokens/app_colors.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'music_theme.dart';

/// The application theme.
///
/// Material is used as a foundation — it supplies ink, focus, scroll physics,
/// text editing and the accessibility plumbing, all of which would be a mistake
/// to reimplement. What it is *not* allowed to supply is the product's
/// appearance, so every component theme below is stated explicitly rather than
/// inherited. A screen that looks recognisably like stock Material 3 is a
/// screen where one of these was forgotten.
abstract final class AppTheme {
  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: AppColors.accent,
      onPrimary: AppColors.textOnAccent,
      primaryContainer: AppColors.accentWash,
      onPrimaryContainer: AppColors.textPrimary,
      secondary: AppColors.accent,
      onSecondary: AppColors.textOnAccent,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      surfaceContainerHighest: AppColors.surfaceRaised,
      onSurfaceVariant: AppColors.textSecondary,
      error: AppColors.negative,
      onError: AppColors.textOnAccent,
      outline: AppColors.divider,
      outlineVariant: AppColors.divider,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.canvas,
      canvasColor: AppColors.canvas,
      fontFamily: AppType.family,
      fontFamilyFallback: AppType.fallback,

      // Material's default ink splash is a recognisable tell, and a spreading
      // ripple under a dense track table reads as noise. Rows carry their own
      // hover and press states; the platform ripple is left to Android's own
      // controls, which is where people expect it.
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      splashColor: Colors.transparent,
      hoverColor: AppColors.hoverOverlay,
      focusColor: AppColors.accentWash,

      visualDensity: VisualDensity.standard,

      textTheme: _textTheme,
      primaryTextTheme: _textTheme,

      iconTheme: const IconThemeData(color: AppColors.textPrimary, size: 20),
      primaryIconTheme:
          const IconThemeData(color: AppColors.textPrimary, size: 20),

      dividerTheme: const DividerThemeData(
        color: AppColors.divider,
        thickness: 1,
        space: 1,
      ),

      // The seek bar and the volume slider. Thin track, small thumb: the
      // control should read as a line of progress, not as a piece of hardware.
      sliderTheme: SliderThemeData(
        trackHeight: 3,
        activeTrackColor: AppColors.accent,
        inactiveTrackColor: AppColors.surfaceRaised,
        thumbColor: AppColors.textPrimary,
        overlayColor: AppColors.accent.withValues(alpha: 0.14),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 6,
          pressedElevation: 0,
          elevation: 0,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        trackShape: const RoundedRectSliderTrackShape(),
        showValueIndicator: ShowValueIndicator.never,
      ),

      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.accent,
        linearTrackColor: AppColors.surfaceRaised,
        circularTrackColor: Colors.transparent,
        linearMinHeight: 2,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surfaceRaised,
        hintStyle: AppType.body.copyWith(color: AppColors.textDisabled),
        labelStyle: AppType.metadata,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpace.md,
          vertical: AppSpace.sm,
        ),
        border: _inputBorder(AppColors.divider),
        enabledBorder: _inputBorder(AppColors.divider),
        focusedBorder: _inputBorder(AppColors.accent, width: 1.5),
        errorBorder: _inputBorder(AppColors.negative),
        focusedErrorBorder: _inputBorder(AppColors.negative, width: 1.5),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return AppColors.surfaceRaised;
            }
            if (states.contains(WidgetState.pressed)) {
              return AppColors.accentPressed;
            }
            if (states.contains(WidgetState.hovered)) {
              return AppColors.accentHover;
            }
            return AppColors.accent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.disabled)
                  ? AppColors.textDisabled
                  : AppColors.textOnAccent),
          textStyle: WidgetStatePropertyAll(AppType.title),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
          ),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
          ),
          elevation: const WidgetStatePropertyAll(0),
          shadowColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.disabled)
                  ? AppColors.textDisabled
                  : AppColors.textPrimary),
          textStyle: WidgetStatePropertyAll(AppType.title),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
          ),
          overlayColor: const WidgetStatePropertyAll(AppColors.hoverOverlay),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: const WidgetStatePropertyAll(AppColors.textPrimary),
          textStyle: WidgetStatePropertyAll(AppType.title),
          side: const WidgetStatePropertyAll(
            BorderSide(color: AppColors.divider),
          ),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
          ),
          overlayColor: const WidgetStatePropertyAll(AppColors.hoverOverlay),
        ),
      ),

      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.disabled)
                  ? AppColors.textDisabled
                  : AppColors.textPrimary),
          overlayColor: const WidgetStatePropertyAll(AppColors.hoverOverlay),
        ),
      ),

      // Desktop right-click menus. Square-ish, flat, no elevation tint —
      // Material's default menu is a floating rounded card with a purple-ish
      // surface overlay, which is exactly the look this product is avoiding.
      menuTheme: const MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(AppColors.surfaceRaised),
          surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
          elevation: WidgetStatePropertyAll(0),
          padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: AppSpace.xxs)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: AppRadii.allSmall,
              side: BorderSide(color: AppColors.divider),
            ),
          ),
        ),
      ),

      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        textStyle: AppType.body,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadii.allSmall,
          side: BorderSide(color: AppColors.divider),
        ),
      ),

      tooltipTheme: TooltipThemeData(
        decoration: const BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: AppRadii.allSmall,
          border: Border.fromBorderSide(BorderSide(color: AppColors.divider)),
        ),
        textStyle: AppType.caption.copyWith(color: AppColors.textPrimary),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs,
          vertical: AppSpace.xxs,
        ),
        waitDuration: const Duration(milliseconds: 500),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: AppType.section,
        contentTextStyle: AppType.body.copyWith(color: AppColors.textSecondary),
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadii.allMedium,
          side: BorderSide(color: AppColors.divider),
        ),
      ),

      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        showDragHandle: false,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
      ),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.surfaceRaised,
        contentTextStyle: AppType.body,
        actionTextColor: AppColors.accent,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadii.allSmall,
          side: BorderSide(color: AppColors.divider),
        ),
      ),

      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(8),
        radius: const Radius.circular(AppRadii.pill),
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.hovered)
                ? AppColors.textDisabled
                : AppColors.divider),
        crossAxisMargin: 2,
      ),

      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.symmetric(horizontal: AppSpace.md),
        minVerticalPadding: AppSpace.xs,
        iconColor: AppColors.textSecondary,
        textColor: AppColors.textPrimary,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
      ),

      cardTheme: const CardThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.allMedium,
          side: BorderSide(color: AppColors.divider),
        ),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? AppColors.textOnAccent
                : AppColors.textSecondary),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? AppColors.accent
                : AppColors.surfaceRaised),
        trackOutlineColor:
            const WidgetStatePropertyAll(AppColors.divider),
      ),

      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          // Apple keeps its own parallax push, because the interactive
          // back-swipe rides on it and losing that is losing how people
          // navigate an iPhone.
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          // Android gets the predictive-back transition, which is what makes
          // the system back gesture show the page underneath as you drag.
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        },
      ),

      extensions: const <ThemeExtension<dynamic>>[MusicTheme.dark],
    );
  }

  /// Material's slots, filled with our roles.
  ///
  /// Mapping every slot matters more than it looks: anything that reaches for
  /// `Theme.of(context).textTheme` — a `ListTile`, a `Dialog`, a `SnackBar` —
  /// picks up the product's type from here rather than falling back to Roboto.
  static final TextTheme _textTheme = TextTheme(
    displayLarge: AppType.hero,
    displayMedium: AppType.display,
    displaySmall: AppType.display,
    headlineLarge: AppType.heading,
    headlineMedium: AppType.heading,
    headlineSmall: AppType.section,
    titleLarge: AppType.section,
    titleMedium: AppType.title,
    titleSmall: AppType.title,
    bodyLarge: AppType.body,
    bodyMedium: AppType.body,
    bodySmall: AppType.metadata,
    labelLarge: AppType.title,
    labelMedium: AppType.utility,
    labelSmall: AppType.caption,
  );

  static OutlineInputBorder _inputBorder(Color color, {double width = 1}) {
    return OutlineInputBorder(
      borderRadius: AppRadii.allSmall,
      borderSide: BorderSide(color: color, width: width),
    );
  }

  const AppTheme._();
}

/// Scroll physics per platform.
///
/// Apple rubber-bands, everything else clamps. Getting this wrong is one of the
/// loudest possible "this app was ported" signals — an iPhone list that stops
/// dead at the top feels broken in the hand.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => child,
      _ => super.buildOverscrollIndicator(context, child, details),
    };
  }

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return switch (Theme.of(context).platform) {
      TargetPlatform.iOS ||
      TargetPlatform.macOS =>
        const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      _ => const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
    };
  }

  /// Lets a desktop window be dragged by mouse as well as scrolled, which
  /// matters for the horizontal artwork shelves.
  @override
  Set<PointerDeviceKind> get dragDevices => <PointerDeviceKind>{
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

/// Re-exported so screens can reach motion without a second import.
typedef Motion = AppMotion;
