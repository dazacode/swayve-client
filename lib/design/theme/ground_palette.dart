import 'package:flutter/widgets.dart';

import '../tokens/app_colors.dart';

/// The ground the interface stands on, in one object, twice over.
///
/// For most of this product's life there was exactly one ground and it lived in
/// [AppColors] as a set of constants. That was honest while the answer was
/// "black, and only black". It stopped being honest the moment the product
/// grew a light theme, because a constant cannot be two things and roughly four
/// hundred call sites were reading it as though it could.
///
/// So the ground moves here, into a value that comes in two instances — [dark]
/// and [light] — and reaches widgets through [MusicTheme] exactly the way the
/// accent already did. The mechanism is not new; it is the accent's mechanism
/// pointed at the other half of the palette. That matters more than it sounds:
/// `MaterialApp` lerps a theme change, and because these slots ride on a
/// `ThemeExtension` the switch from light to dark is a cross-fade rather than a
/// cut, with no extra machinery and no per-widget animation.
///
/// The rejected alternative was two `AppColors`-shaped classes and a global
/// pointer swapped at startup — `AppColorsDark` / `AppColorsLight` behind a
/// mutable `AppColors.current`. It is a smaller diff and it is wrong in two
/// ways at once: a colour read from a global is a colour Flutter cannot
/// animate, and it cannot be overridden for a subtree, which is exactly what
/// the poster register and the component gallery need to do.
///
/// [dark] is byte-for-byte the palette the product shipped with. That is a hard
/// requirement rather than a nicety: a light theme that also quietly restyled
/// the dark one would make every visual regression in this change impossible to
/// attribute.
@immutable
class GroundPalette {
  const GroundPalette({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.divider,
    required this.dividerStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textDisabled,
    required this.hoverOverlay,
    required this.pressOverlay,
    required this.artworkPlaceholder,
    required this.artworkPlaceholderMark,
    required this.scrim,
    required this.positive,
    required this.caution,
    required this.negative,
  });

  /// Which of the two this is.
  ///
  /// Carried as data rather than inferred from the luminance of [canvas],
  /// because everything that has to branch on it — which way [AccentPalette]
  /// walks, which `ColorScheme` constructor `AppTheme` reaches for — is
  /// branching on a *decision*, and a decision should be readable rather than
  /// re-derived.
  final Brightness brightness;

  /// Behind everything.
  final Color canvas;

  /// The default raised value — rows, sidebar, player strip, dialogs.
  final Color surface;

  /// One step further from the canvas than [surface], for something sitting on
  /// a surface: an input inside a panel, an inactive slider track, a menu.
  ///
  /// On the dark ground "further from the canvas" means lighter, and the ramp
  /// runs `#090909 -> #121212 -> #1B1B1B` in one direction. On a light ground
  /// that direction runs out: [surface] is already `#FFFFFF` and there is
  /// nowhere above white to go.
  ///
  /// So the third step turns around and goes down, to `#E9E9EB`. The name
  /// survives the turn because *raised* never meant "lighter" — it meant
  /// "separated from the surface it sits on", and separation is what the slot
  /// is for. On paper the way you distinguish an inset control from the sheet
  /// it is cut into is to sink it, which is why every light interface on the
  /// machine draws a text field as a grey well in a white card and not as a
  /// whiter white.
  ///
  /// The rejected alternative was to make it `#FFFFFF` as well and let the two
  /// slots collapse. That does not fail loudly; it fails as an input field with
  /// no edge inside a dialog, a disabled button indistinguishable from an
  /// enabled one, and a slider whose empty track has vanished — three separate
  /// bug reports for one missing token.
  ///
  /// It costs something, and the cost should be stated: on the light ground a
  /// floating menu is *darker* than the page it floats over, which is the
  /// opposite of the intuition elevation usually trades on. It reads correctly
  /// because the hairline round it still shows (see [divider]) and because
  /// nothing else in this product uses shadow to say the same thing.
  final Color surfaceRaised;

  /// Hairlines. Used far more than borders — the design separates with a single
  /// rule and a gap, not with a card outline.
  final Color divider;

  /// A rule for the one separator that has to be seen, such as the top edge of
  /// the desktop player strip.
  final Color dividerStrong;

  /// Headlines, titles, anything a reader is meant to actually read.
  final Color textPrimary;

  /// Artist names, metadata, secondary rows.
  final Color textSecondary;

  /// Disabled and de-emphasised only — deliberately not used for anything a
  /// reader must be able to make out.
  final Color textDisabled;

  /// Hover and press washes, as overlays rather than fixed colours, so they
  /// work on top of an artwork-derived region as well as on the canvas.
  final Color hoverOverlay;
  final Color pressOverlay;

  /// The flat fill behind artwork that is missing or still decoding, and the
  /// initials or glyph drawn inside it.
  final Color artworkPlaceholder;
  final Color artworkPlaceholderMark;

  /// A flat overlay — never a blur — over a region where the ground's own text
  /// colour has to stay legible on top of something it does not control.
  final Color scrim;

  /// Status. Never communicated by colour alone: every one of these travels
  /// with a word or a glyph, and the colour is reinforcement.
  final Color positive;
  final Color caution;
  final Color negative;

  /// The ground the product has always had.
  ///
  /// Every value here is lifted unchanged out of [AppColors], which remains the
  /// dark defaults and is what a widget without a theme above it still falls
  /// back to.
  static const dark = GroundPalette(
    brightness: Brightness.dark,
    canvas: AppColors.canvas,
    surface: AppColors.surface,
    surfaceRaised: AppColors.surfaceRaised,
    divider: AppColors.divider,
    dividerStrong: AppColors.dividerStrong,
    textPrimary: AppColors.textPrimary,
    textSecondary: AppColors.textSecondary,
    textDisabled: AppColors.textDisabled,
    hoverOverlay: AppColors.hoverOverlay,
    pressOverlay: AppColors.pressOverlay,
    artworkPlaceholder: AppColors.artworkPlaceholder,
    artworkPlaceholderMark: AppColors.artworkPlaceholderMark,
    scrim: AppColors.scrim,
    positive: AppColors.positive,
    caution: AppColors.caution,
    negative: AppColors.negative,
  );

  /// The light ground.
  ///
  /// Built by measuring against [dark] rather than by picking greys that looked
  /// right, because "looked right" is how a light theme ends up two points of
  /// contrast weaker than its dark twin everywhere and nobody can say which
  /// value did it. Every figure below was taken with `contrastRatio`, and the
  /// target for each was the number the dark ground already holds:
  ///
  /// | slot                   | light     | measured        | dark holds |
  /// |------------------------|-----------|-----------------|------------|
  /// | textPrimary            | `#0A0A0A` | 18.01:1 canvas  | 18.56:1    |
  /// | textSecondary          | `#57575F` | 6.51:1 canvas   | 6.40:1     |
  /// | textDisabled           | `#8A8A93` | 3.11:1 canvas   | 3.12:1     |
  /// | surface                | `#FFFFFF` | 1.10:1 canvas   | 1.06:1     |
  /// | surfaceRaised          | `#E9E9EB` | 1.21:1 surface  | 1.09:1     |
  /// | divider                | `#E0E0E4` | 1.32:1 surface  | 1.21:1     |
  /// | dividerStrong          | `#D4D4D8` | 1.48:1 surface  | 1.46:1     |
  /// | artworkPlaceholderMark | `#B8B8BE` | 1.56:1 on fill  | 1.51:1     |
  ///
  /// Two of those were handed to this file as suggestions and did not survive
  /// being measured. `divider` was to be `#E4E4E7`; it holds 1.27:1 on white,
  /// which is right, and 1.05:1 on [surfaceRaised], which is not — the hairline
  /// round a menu simply disappeared, and menus are the one place this product
  /// puts a rule and a fill together. `#E0E0E4` holds 1.09:1 there, within a
  /// hundredth of the 1.11:1 the dark ground manages in the same position.
  /// `textSecondary` was left open above 4.5:1 and is set to 6.51:1, matching
  /// dark's 6.40:1: AA is the floor for a colour that must be readable, not the
  /// target, and the step between primary and secondary text is a *composition*
  /// decision that should not change when the lights come on.
  ///
  /// The washes keep their alpha and only swap their ink, and that is measured
  /// rather than assumed symmetrical: 5% white on `#090909` is a 1.110:1 step,
  /// and 5% black on `#F4F4F5` is a 1.114:1 step. 10% gives 1.252 and 1.247.
  /// Four thousandths apart, so there is nothing to tune.
  ///
  /// The status trio is the one place parity is impossible and the light ground
  /// simply loses. `#3ECF7E` measures 9.89:1 on black and 1.83:1 on `#F4F4F5`;
  /// there is no green that is both recognisably green and readable as 11px
  /// type on white, so these are darkened to a shade under 5:1 and the product
  /// gives up the brightness. Leaving them alone was not an option — a
  /// "SYNCING" label at 1.76:1 is not a quiet label, it is an invisible one —
  /// and lightening the ground under them instead would have meant a third
  /// surface value existing only to hold three words.
  static const light = GroundPalette(
    brightness: Brightness.light,
    canvas: Color(0xFFF4F4F5),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFE9E9EB),
    divider: Color(0xFFE0E0E4),
    dividerStrong: Color(0xFFD4D4D8),
    textPrimary: Color(0xFF0A0A0A),
    textSecondary: Color(0xFF57575F),
    textDisabled: Color(0xFF8A8A93),
    hoverOverlay: Color(0x0D000000),
    pressOverlay: Color(0x1A000000),
    artworkPlaceholder: Color(0xFFE4E4E7),
    artworkPlaceholderMark: Color(0xFFB8B8BE),
    // The mirror of the dark scrim, and mirrored for the same reason it exists:
    // a scrim is there so the ground's *own* text colour survives being put on
    // top of something the ground does not control. Dark type needs the thing
    // underneath pushed towards white, not towards black.
    scrim: Color(0x99FFFFFF),
    positive: Color(0xFF11793F),
    caution: Color(0xFF8A6206),
    negative: Color(0xFFBE2429),
  );

  /// The ground for a [Brightness], which is the form the question usually
  /// arrives in — from `MediaQuery.platformBrightnessOf`, or from a
  /// `ThemeData` being built.
  static GroundPalette of(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;

  @override
  bool operator ==(Object other) =>
      other is GroundPalette &&
      other.brightness == brightness &&
      other.canvas == canvas &&
      other.surface == surface &&
      other.surfaceRaised == surfaceRaised &&
      other.divider == divider &&
      other.dividerStrong == dividerStrong &&
      other.textPrimary == textPrimary &&
      other.textSecondary == textSecondary &&
      other.textDisabled == textDisabled &&
      other.hoverOverlay == hoverOverlay &&
      other.pressOverlay == pressOverlay &&
      other.artworkPlaceholder == artworkPlaceholder &&
      other.artworkPlaceholderMark == artworkPlaceholderMark &&
      other.scrim == scrim &&
      other.positive == positive &&
      other.caution == caution &&
      other.negative == negative;

  @override
  int get hashCode => Object.hash(
        brightness,
        canvas,
        surface,
        surfaceRaised,
        divider,
        dividerStrong,
        textPrimary,
        textSecondary,
        textDisabled,
        hoverOverlay,
        pressOverlay,
        artworkPlaceholder,
        artworkPlaceholderMark,
        scrim,
        positive,
        caution,
        negative,
      );
}
