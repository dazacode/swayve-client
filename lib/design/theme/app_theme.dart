import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../../core/utils/touch.dart';
import '../tokens/app_colors.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'accent_palette.dart';
import 'ground_palette.dart';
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
  /// The dark theme — the ground the product is designed in — wearing [accent].
  ///
  /// The signature is unchanged from when this was the only theme there was,
  /// and deliberately so: it is called from a dozen tests and from the startup
  /// error screen, and none of them have an opinion about grounds.
  static ThemeData dark({AccentPalette accent = AccentPalette.signal}) =>
      _build(ground: GroundPalette.dark, accent: accent);

  /// The light theme, wearing [accent].
  ///
  /// [accent] is nullable rather than defaulted because the light ground's own
  /// Signal Blue is derived at runtime (see [AccentPalette.signalFor]) and so
  /// cannot be a `const` default argument. The brand colour fails its own
  /// contrast rule on white, which is the reason it has to be derived at all.
  static ThemeData light({AccentPalette? accent}) => _build(
    ground: GroundPalette.light,
    accent: accent ?? AccentPalette.signalFor(GroundPalette.light),
  );

  /// Any ground wearing any accent, for the one caller that has a
  /// [GroundPalette] in hand rather than a preference about brightness.
  ///
  /// That caller is the high-contrast switch. [dark] and [light] name the two
  /// grounds the *product* chooses between, and the reinforced pair is not a
  /// third choice anybody makes — it is what the platform substitutes when
  /// somebody has asked their operating system for high contrast. Adding
  /// `darkHighContrast()` and `lightHighContrast()` beside the other two would
  /// put four constructors on this class to serve one call site, and would
  /// imply the product has four themes to choose from when it has two grounds
  /// and a system setting.
  ///
  /// The accent defaults to the brand normalised for [ground], which is the
  /// right answer for a startup screen and for a test; anything that knows
  /// which record is playing passes the real one.
  static ThemeData forGround(GroundPalette ground, {AccentPalette? accent}) =>
      _build(ground: ground, accent: accent ?? AccentPalette.signalFor(ground));

  /// One ground wearing one accent.
  ///
  /// Both halves of the palette arrive as arguments, and every slot below reads
  /// from one of them rather than from [AppColors]. That is the whole rule of
  /// this file, and it has two failure modes that look nothing alike: a
  /// component theme still pointing at `AppColors.accent` is a control that
  /// stays Signal Blue while the window turns red, and one still pointing at
  /// `AppColors.surface` is a control that stays near-black on a white page.
  /// The first is a decision that stopped following the music. The second is
  /// unreadable.
  ///
  /// The rejected alternative was a `dark()` and a `light()` that each stated
  /// their own thirty component themes. It reads well for about a week and then
  /// the two drift, because a change to the tooltip padding is not the sort of
  /// thing anybody remembers to make twice.
  static ThemeData _build({
    required GroundPalette ground,
    required AccentPalette accent,
  }) {
    // Started from Material's own scheme for this brightness rather than
    // assembled from nothing, so the slots this product never states — inverse
    // surfaces, the tertiary ramp, scrim — still hold values that are at least
    // the right side of the ground. Every slot the product does have an opinion
    // about is overwritten below.
    final base = ground.brightness == Brightness.dark
        ? const ColorScheme.dark()
        : const ColorScheme.light();

    final scheme = base.copyWith(
      primary: accent.base,
      onPrimary: accent.onAccent,
      primaryContainer: accent.wash,
      onPrimaryContainer: ground.textPrimary,
      secondary: accent.base,
      onSecondary: accent.onAccent,
      surface: ground.surface,
      onSurface: ground.textPrimary,
      surfaceContainerHighest: ground.surfaceRaised,
      onSurfaceVariant: ground.textSecondary,
      error: ground.negative,
      onError: AppColors.textOnAccent,
      outline: ground.divider,
      outlineVariant: ground.divider,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: ground.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: ground.canvas,
      canvasColor: ground.canvas,
      fontFamily: AppType.family,
      fontFamilyFallback: AppType.fallback,

      // Whether a press ripples is a platform judgement rather than a styling
      // one, so it is decided per platform instead of being switched off
      // everywhere. It used to be off everywhere, and two thirds of that was
      // right.
      //
      // Off is right on the desktop, for the reason originally given: a
      // spreading ripple under a dense track table reads as noise, and
      // Material's default splash is a recognisable tell on a window that is
      // otherwise drawn in WinUI's language. Rows carry their own hover and
      // press states and need no help.
      //
      // Off is right on Apple too, and for a different reason worth separating
      // out — iOS answers a press by darkening what was pressed and holding it
      // there, not by growing a circle out from the fingertip. An expanding
      // ripple on an iPhone is one of the clearest tells that an app was
      // written somewhere else.
      //
      // On Android it is simply the wrong answer. The ripple is that platform's
      // whole vocabulary for "your press registered", and a build without one
      // does not read as restrained — it reads as unresponsive, which is the
      // same complaint people make about a web page that does nothing when
      // tapped. So an Android phone gets a real splash, inked from the ground's
      // own press and hover washes rather than Material's translucent black, so
      // that it stays the product's colour on both grounds and reinforces
      // correctly under high contrast.
      //
      // InkSparkle rather than InkRipple because it is what `ThemeData` itself
      // reaches for on Android under Material 3; choosing the older ripple here
      // would leave the app's own controls splashing differently from the
      // platform's.
      splashFactory: AppTouch.usesInk
          ? InkSparkle.splashFactory
          : NoSplash.splashFactory,
      highlightColor: AppTouch.usesInk
          ? ground.hoverOverlay
          : Colors.transparent,
      splashColor: AppTouch.usesInk ? ground.pressOverlay : Colors.transparent,
      hoverColor: ground.hoverOverlay,
      focusColor: accent.wash,

      visualDensity: VisualDensity.standard,

      textTheme: _textThemeFor(ground),
      primaryTextTheme: _textThemeFor(ground),

      iconTheme: IconThemeData(color: ground.textPrimary, size: 20),
      primaryIconTheme: IconThemeData(color: ground.textPrimary, size: 20),

      dividerTheme: DividerThemeData(
        color: ground.divider,
        thickness: 1,
        space: 1,
      ),

      // The seek bar and the volume slider. Thin track, small thumb: the
      // control should read as a line of progress, not as a piece of hardware.
      sliderTheme: SliderThemeData(
        trackHeight: 3,
        activeTrackColor: accent.base,
        inactiveTrackColor: ground.surfaceRaised,
        thumbColor: ground.textPrimary,
        overlayColor: accent.base.withValues(alpha: 0.14),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 6,
          pressedElevation: 0,
          elevation: 0,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        trackShape: const RoundedRectSliderTrackShape(),
        showValueIndicator: ShowValueIndicator.never,
      ),

      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent.base,
        linearTrackColor: ground.surfaceRaised,
        circularTrackColor: Colors.transparent,
        linearMinHeight: 2,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: ground.surfaceRaised,
        hintStyle: AppType.body.copyWith(color: ground.textDisabled),
        labelStyle: AppType.metadata.copyWith(color: ground.textSecondary),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpace.md,
          vertical: AppSpace.sm,
        ),
        border: _inputBorder(ground.divider),
        enabledBorder: _inputBorder(ground.divider),
        focusedBorder: _inputBorder(accent.base, width: 1.5),
        errorBorder: _inputBorder(ground.negative),
        focusedErrorBorder: _inputBorder(ground.negative, width: 1.5),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return ground.surfaceRaised;
            }
            if (states.contains(WidgetState.pressed)) {
              return accent.pressed;
            }
            if (states.contains(WidgetState.hovered)) {
              return accent.hover;
            }
            // The field, not the mark: a filled button is an area with words
            // inside it, so its colour answers to its own text rather than to
            // the page. `pressed` and `hover` above already step from the same
            // place.
            return accent.field;
          }),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? ground.textDisabled
                : accent.onField,
          ),
          textStyle: WidgetStatePropertyAll(AppType.title),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(
              horizontal: AppSpace.lg,
              vertical: AppSpace.sm,
            ),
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
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? ground.textDisabled
                : ground.textPrimary,
          ),
          textStyle: WidgetStatePropertyAll(AppType.title),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
          ),
          overlayColor: WidgetStatePropertyAll(ground.hoverOverlay),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll(ground.textPrimary),
          textStyle: WidgetStatePropertyAll(AppType.title),
          side: WidgetStatePropertyAll(BorderSide(color: ground.divider)),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
          ),
          overlayColor: WidgetStatePropertyAll(ground.hoverOverlay),
        ),
      ),

      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? ground.textDisabled
                : ground.textPrimary,
          ),
          overlayColor: WidgetStatePropertyAll(ground.hoverOverlay),
        ),
      ),

      // Desktop right-click menus. Square-ish, flat, no elevation tint —
      // Material's default menu is a floating rounded card with a purple-ish
      // surface overlay, which is exactly the look this product is avoiding.
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(ground.surfaceRaised),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(0),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(vertical: AppSpace.xxs),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: AppRadii.allSmall,
              side: BorderSide(color: ground.divider),
            ),
          ),
        ),
      ),

      popupMenuTheme: PopupMenuThemeData(
        color: ground.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        textStyle: AppType.body.copyWith(color: ground.textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.allSmall,
          side: BorderSide(color: ground.divider),
        ),
      ),

      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: ground.surfaceRaised,
          borderRadius: AppRadii.allSmall,
          border: Border.fromBorderSide(BorderSide(color: ground.divider)),
        ),
        textStyle: AppType.caption.copyWith(color: ground.textPrimary),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs,
          vertical: AppSpace.xxs,
        ),
        waitDuration: const Duration(milliseconds: 500),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: ground.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: AppType.section.copyWith(color: ground.textPrimary),
        contentTextStyle: AppType.body.copyWith(color: ground.textSecondary),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.allMedium,
          side: BorderSide(color: ground.divider),
        ),
      ),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: ground.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        showDragHandle: false,
        shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
      ),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: ground.surfaceRaised,
        contentTextStyle: AppType.body.copyWith(color: ground.textPrimary),
        actionTextColor: accent.base,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.allSmall,
          side: BorderSide(color: ground.divider),
        ),
      ),

      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(8),
        radius: const Radius.circular(AppRadii.pill),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.hovered)
              ? ground.textDisabled
              : ground.divider,
        ),
        crossAxisMargin: 2,
      ),

      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
        minVerticalPadding: AppSpace.xs,
        iconColor: ground.textSecondary,
        textColor: ground.textPrimary,
        shape: const RoundedRectangleBorder(borderRadius: AppRadii.allSmall),
      ),

      cardTheme: CardThemeData(
        color: ground.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.allMedium,
          side: BorderSide(color: ground.divider),
        ),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? accent.onField
              : ground.textSecondary,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              // A switch track is a filled pill with a thumb riding on it,
              // so it takes the field for the same reason a filled button
              // does.
              ? accent.field
              : ground.surfaceRaised,
        ),
        trackOutlineColor: WidgetStatePropertyAll(ground.divider),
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

      // Both halves, or the extension quietly lies. `MusicTheme.of` defaults
      // its ground to dark — which is right for the four hundred call sites
      // that predate the light theme and wrong here, where the ground is a
      // parameter three lines up. Forgetting it produces a `ColorScheme` that
      // is correctly light and a `context.music` that is entirely dark: the
      // page paints white and every widget that reads a slot paints near-black
      // type on it.
      extensions: <ThemeExtension<dynamic>>[
        MusicTheme.of(accent, ground: ground),
      ],
    );
  }

  /// Material's slots, filled with our roles, inked for [ground].
  ///
  /// Mapping every slot matters more than it looks: anything that reaches for
  /// `Theme.of(context).textTheme` — a `ListTile`, a `Dialog`, a `SnackBar` —
  /// picks up the product's type from here rather than falling back to Roboto.
  ///
  /// The colour is applied here rather than baked into [AppType], and this is
  /// now the *only* place the type scale and the palette meet. It also does
  /// more work than it looks like it does: `bodyMedium` is what `Material`
  /// hands to `DefaultTextStyle`, which is what every plain `Text` in the app
  /// inherits, so this line is why a colourless [AppType] style still comes out
  /// the right colour on the right ground.
  ///
  /// Passing the styles through uncoloured and letting `ThemeData` fill them
  /// from `Typography.white` / `Typography.black` would have very nearly
  /// worked, and is the trap: those are pure `#FFFFFF` and `#000000`, and this
  /// product's primary text is `#F7F7F5` on the dark ground for a reason — pure
  /// white against near-black has a hard blue-ish glare at the sizes this
  /// design sets.
  static TextTheme _textThemeFor(GroundPalette ground) {
    final primary = ground.textPrimary;
    final secondary = ground.textSecondary;
    final disabled = ground.textDisabled;
    return TextTheme(
      displayLarge: AppType.hero.copyWith(color: primary),
      displayMedium: AppType.display.copyWith(color: primary),
      displaySmall: AppType.display.copyWith(color: primary),
      headlineLarge: AppType.heading.copyWith(color: primary),
      headlineMedium: AppType.heading.copyWith(color: primary),
      headlineSmall: AppType.section.copyWith(color: primary),
      titleLarge: AppType.section.copyWith(color: primary),
      titleMedium: AppType.title.copyWith(color: primary),
      titleSmall: AppType.title.copyWith(color: primary),
      bodyLarge: AppType.body.copyWith(color: primary),
      bodyMedium: AppType.body.copyWith(color: primary),
      bodySmall: AppType.metadata.copyWith(color: secondary),
      labelLarge: AppType.title.copyWith(color: primary),
      labelMedium: AppType.utility.copyWith(color: secondary),
      labelSmall: AppType.caption.copyWith(color: disabled),
    );
  }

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
      TargetPlatform.iOS || TargetPlatform.macOS => const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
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
