import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../tokens/app_colors.dart';
import 'contrast.dart';
import 'ground_palette.dart';
import 'poster_palette.dart';

/// The five colours that make up "the live thing" at any moment.
///
/// The product has one accent and spends it on one idea — play, progress, the
/// current row, the selected destination, active sync. What changed is where
/// that colour *comes from*: it is taken from the record currently playing, so
/// the accent is the music's own colour rather than a house colour applied on
/// top of it. Put a red sleeve on and the play button is that red; put a green
/// one on and it follows.
///
/// This is deliberately not [PosterPalette]. A poster field is a *background* —
/// mid-light, saturated, sized to take black type. An accent is a small
/// saturated mark on the page that has to survive being set as 11px text, so it
/// is normalised against the ground it will be read on instead of against its
/// own ink.
///
/// Whatever hue arrives, three things are guaranteed on the way out:
///
/// * it clears [_minContrast] against [GroundPalette.canvas], so it is legible
///   as type;
/// * it is saturated enough to read as a decision rather than a tint;
/// * [onAccent] is genuinely readable on [base] — which is why it is computed
///   rather than fixed at white. White on a yellow record is the one thing the
///   old fixed [AppColors.textOnAccent] could not survive.
///
/// ## Why the ground is an argument
///
/// It used to be a constant. Every accent was walked *up* in lightness until it
/// cleared the near-black canvas, which is correct on exactly one ground and
/// exactly backwards on the other: on white, a yellow record lightened until it
/// "clears" is a colour that has been made progressively harder to see. The
/// walk is not a rule about lightness, it is a rule about moving *away from the
/// ground*, and the ground is now something the product can change.
///
/// So [from] takes a [GroundPalette]. It defaults to [GroundPalette.dark] —
/// the ground this product had for its whole life, and the one a widget pumped
/// in a test without a theme still falls back to — but every call site that
/// knows which theme it is building passes the real one.
@immutable
class AccentPalette {
  const AccentPalette({
    required this.base,
    required this.hover,
    required this.pressed,
    required this.wash,
    required this.onAccent,
    required this.field,
    required this.onField,
  });

  /// The accent itself.
  final Color base;

  /// One step *away* from the ground: a hovered accent control lifts off the
  /// page. On the dark ground that is lighter, on the light ground darker.
  final Color hover;

  /// One step *towards* the ground: a pressed control sinks into the page.
  /// The mirror of [hover], and mirrored on both grounds for the same reason.
  final Color pressed;

  /// A 14% wash, for the background of a selected row.
  final Color wash;

  /// Text and icons sitting on top of [base]. Black or white, whichever reads.
  final Color onAccent;

  /// The same record's colour, at the lightness a *filled area* wants.
  ///
  /// This is [PosterPalette]'s field for the same tint — literally the colour
  /// the shelf card for this record is painted in — and that identity is the
  /// point rather than a coincidence. `test/accent_palette_test.dart` asserts
  /// it, so the two cannot drift.
  ///
  /// ## Why the accent needs two colours at all
  ///
  /// [base] is a *mark*: 11px type on the current row, a two-pixel progress
  /// line, a glyph. It is drawn **on the canvas**, so it has to clear contrast
  /// against the canvas, and on a white page that forces it dark — a teal
  /// record's mark lands around 26% lightness.
  ///
  /// [field] is a *filled area* big enough to hold something inside it: the
  /// phone's mini player, the desktop sidebar's selected block, the one filled
  /// play button. Its contrast requirement is against its **own** ink, not
  /// against the page, which is exactly the requirement a poster field already
  /// satisfies — so it sits around 55% lightness and stays the colour the
  /// sleeve actually is.
  ///
  /// On the dark ground the two land within about one percent of each other and
  /// this distinction is invisible, which is why the product went its whole life
  /// without it. It stopped being invisible the moment there was a white page:
  /// the mini player was a deep pine sitting directly beneath a shelf of mint
  /// cards taken from the same record, and the two read as a mistake rather than
  /// as a pair.
  final Color field;

  /// Text and glyphs on [field] — the poster's own ink, for the same reason
  /// [onAccent] is computed rather than assumed white.
  final Color onField;

  /// Signal Blue — the product's own colour, on the dark ground.
  ///
  /// Still the identity, and still what the interface wears when nothing is
  /// playing, when the record is genuinely monochrome, or when someone has
  /// turned the artwork accent off. The dynamic accent borrows the slot; it
  /// does not replace the brand.
  ///
  /// Kept as a `const` with the dark ground's values baked in, rather than
  /// derived like [signalFor] does for light, for two reasons: it is the
  /// default argument of [AppTheme.dark] and so has to be a compile-time
  /// constant, and it is the palette the product shipped — deriving it would
  /// mean the existing interface's colour depended on a walk that could shift
  /// by a rounding step.
  static const signal = AccentPalette(
    base: AppColors.accent,
    hover: AppColors.accentHover,
    pressed: AppColors.accentPressed,
    wash: AppColors.accentWash,
    onAccent: AppColors.textOnAccent,
    // The brand is the one accent whose field *is* its base, and that is not a
    // shortcut. Signal Blue was authored as a fill — it is what the play button
    // has been filled with for the product's whole life — so there is nothing to
    // adapt. Nor is there anything to match it against: the brand stands in when
    // the sleeve is monochrome, and a monochrome sleeve's poster is graphite
    // rather than blue, so no card on screen is waiting to agree with it.
    field: AppColors.accent,
    onField: AppColors.textOnAccent,
  );

  /// The brand colour, normalised for [ground].
  ///
  /// Signal Blue is a fact about the product and not about the ground, but
  /// `#4D6BFF` measures 4.61:1 on the dark canvas and only 3.96:1 on the light
  /// one — the brand colour fails its own contrast rule the moment the lights
  /// come on. Rather than pick a second brand blue by eye, the light one is the
  /// *same hue at the same saturation*, put through the same walk every other
  /// accent goes through. It lands on `#2E52FF` at 5.07:1.
  ///
  /// That is the honest version of "the brand survives the theme": what is
  /// preserved is the hue, which is the part anyone recognises, and what gives
  /// way is the lightness, which is the part the ground gets a vote on.
  ///
  /// The high-contrast grounds get their own pair for the same reason the light
  /// ground needed one at all: `#4D6BFF` measures 4.61:1 on the shipped dark
  /// canvas, which is the floor it was chosen against, and the reinforced
  /// grounds move the floor to 7:1. The brand does not clear that on either of
  /// them, so on both it gives up lightness and keeps its hue — which is the
  /// same bargain [_signalLight] already struck, just struck harder.
  static AccentPalette signalFor(GroundPalette ground) {
    if (ground.highContrast) {
      return ground.brightness == Brightness.dark
          ? _signalDarkHighContrast
          : _signalLightHighContrast;
    }
    return ground.brightness == Brightness.dark ? signal : _signalLight;
  }

  /// Signal Blue walked onto each reinforced ground.
  ///
  /// Both start from the brand's own lightness and both keep the brand's field,
  /// exactly as [_signalLight] does — a filled block does not change colour
  /// because somebody turned on high contrast; only the mark drawn on the page
  /// has to, because only the mark has to be read against the page.
  static final AccentPalette _signalDarkHighContrast = _forGround(
    HSLColor.fromColor(AppColors.accent),
    GroundPalette.darkHighContrast,
    field: AppColors.accent,
    onField: AppColors.textOnAccent,
    startAt: HSLColor.fromColor(AppColors.accent).lightness,
  );

  static final AccentPalette _signalLightHighContrast = _forGround(
    HSLColor.fromColor(AppColors.accent),
    GroundPalette.lightHighContrast,
    field: AppColors.accent,
    onField: AppColors.textOnAccent,
    startAt: HSLColor.fromColor(AppColors.accent).lightness,
  );

  /// Signal Blue's own hue and saturation, walked onto the light ground.
  ///
  /// `late final` rather than `const`: the walk is arithmetic, and writing the
  /// answer down as a literal is how a palette and its stated contrast figure
  /// drift apart the first time the walk changes.
  static final AccentPalette _signalLight = _forGround(
    HSLColor.fromColor(AppColors.accent),
    GroundPalette.light,
    // The brand's field is a fact about the brand and not about the page, so
    // the light palette carries the same one the dark palette does. A filled
    // block does not change colour because the lights came on; only the mark
    // drawn on the page has to.
    field: AppColors.accent,
    onField: AppColors.textOnAccent,
    // The brand starts the walk at its *own* lightness rather than at the
    // neutral 0.56 an artwork tint starts from, and stops the moment it clears.
    // A record's colour arrives with a lightness that means nothing — the
    // extractor clamps every tint to about 0.30 for use as a wash — so there is
    // nothing there worth starting from. Signal Blue's 0.65 is a decision
    // somebody made about the brand, and the walk should take as little of it
    // away as the contrast rule allows.
    startAt: HSLColor.fromColor(AppColors.accent).lightness,
  );

  /// The contrast [base] must carry against the ground's canvas.
  ///
  /// 4.6 rather than 4.5, so rounding never lands a shipped colour a hundredth
  /// under the line — the same margin [PosterPalette] holds, and the same
  /// figure Signal Blue itself measures on the dark ground.
  static const _minContrast = 4.6;

  /// The floor on a reinforced ground: WCAG AAA for body text, rather than AA.
  ///
  /// The accent is not decoration in this product — it is the current row's
  /// type, the progress line, the equaliser glyph beside the playing track — so
  /// when the system asks for high contrast, the accent has to answer with the
  /// rest of the type rather than sitting at the old floor while `textSecondary`
  /// climbs from 6.40:1 to 14.23:1 around it.
  ///
  /// It costs vividness, and the cost is real on both grounds: the worst hue on
  /// the reinforced dark ground needs 0.71 lightness to clear this, and on the
  /// reinforced light ground 0.20. A record whose sleeve is a deep navy comes
  /// out noticeably paler than the sleeve; one whose sleeve is yellow comes out
  /// as an olive. That is the trade this setting exists to make.
  static const _minContrastHighContrast = 7.0;

  /// Below this an image has no colour worth enlarging, and inventing one would
  /// make the interface say something about the record that the record does
  /// not.
  static const _minSaturation = 0.12;

  /// Where the walk starts for a colour taken off a record.
  ///
  /// A neutral mid-lightness rather than the seed's own, because a seed's
  /// lightness carries no information: `ArtworkPalette` clamps every tint it
  /// produces to roughly 0.30 for use as a wash behind white text, so honouring
  /// it would mean every accent in the product started from the same arbitrary
  /// place with the wash's reasoning attached.
  static const _startLightness = 0.56;

  /// An accent built from any colour — a tint extracted from a cover, or one
  /// somebody picked out of the settings screen — legible on [ground].
  factory AccentPalette.from(
    Color seed, {
    GroundPalette ground = GroundPalette.dark,
  }) {
    final hsl = HSLColor.fromColor(seed);

    // A black-and-white sleeve. Graphite is the honest field colour for a
    // poster, and a useless accent: nothing is signalled by a grey play button.
    // The brand colour stands in — the ground's version of it, since Signal
    // Blue itself is not legible on white.
    if (hsl.saturation < _minSaturation) return signalFor(ground);

    // Saturation is pushed up and floored. A tint arrives clamped for use as a
    // wash behind white text — correct there, and far too quiet for a mark this
    // small.
    final poster = PosterPalette.fromTint(seed);
    return _forGround(
      hsl.withSaturation((hsl.saturation * 1.4).clamp(0.62, 0.95)),
      ground,
      // Built from the unbumped seed, deliberately: this has to be the *same*
      // call the shelf card makes, or the two colours are merely similar
      // instead of identical, and "merely similar" is the thing that reads as a
      // mistake.
      field: poster.field,
      onField: poster.ink,
    );
  }

  /// The accent for a tint produced by `ArtworkPalette`, falling back to the
  /// brand colour when there is no artwork to read.
  static AccentPalette fromTint(
    Color? tint, {
    GroundPalette ground = GroundPalette.dark,
  }) => tint == null
      ? signalFor(ground)
      : AccentPalette.from(tint, ground: ground);

  /// The whole palette for one hue at one saturation, on one ground.
  static AccentPalette _forGround(
    HSLColor seed,
    GroundPalette ground, {
    required Color field,
    required Color onField,
    double startAt = _startLightness,
  }) {
    final hue = seed.hue;
    final saturation = seed.saturation;
    final base = _legible(hue, saturation, ground, startAt);

    // Which way is "away from the page". On the dark ground away is lighter,
    // which is what the product has always done; on the light ground it is
    // darker, and a hover that lightened an already-dark accent would make the
    // control recede at the exact moment it is being pointed at.
    final away = ground.brightness == Brightness.dark ? 0.08 : -0.08;

    // [hover] and [pressed] step from the *field*, not from [base], because
    // every control that reads them is a filled one — the play button and the
    // filled button theme, and nothing else. Stepping them from the mark would
    // have a hovered play button jump to a colour a third of the page away from
    // its own resting fill.
    final fill = HSLColor.fromColor(field);

    return AccentPalette(
      base: base,
      hover: _shift(fill.hue, fill.saturation, fill.lightness + away),
      pressed: _shift(fill.hue, fill.saturation, fill.lightness - away),
      // 0x24 of alpha, matching the fixed wash this replaced — but taken from
      // the field rather than from the mark. A selected row is a filled area,
      // and on the light ground 14% of a near-black pine is a grey smudge where
      // 14% of the record's own mint is a tint. On the dark ground the two are
      // the same colour to within a percent, so nothing moves.
      wash: field.withValues(alpha: 0.141),
      onAccent: contrastRatio(_inkDark, base) >= contrastRatio(_inkLight, base)
          ? _inkDark
          : _inkLight,
      field: field,
      onField: onField,
    );
  }

  /// This hue, at a lightness the ground's canvas can actually be read against.
  ///
  /// Walked rather than computed, for the same reason [PosterPalette] walks its
  /// own field: a curve tuned until every hue happens to clear is a curve that
  /// stops being true the first time the maths changes. The direction is
  /// decided by the ground rather than assumed, so each step strictly improves
  /// and the loop cannot oscillate on either one.
  ///
  /// Each ground has a limit, and the limits are not symmetrical because the
  /// failures they prevent are not the same failure.
  ///
  /// * **Dark stops at 0.86.** Past that a deep blue has been lightened into a
  ///   pastel, and a pastel accent on a black canvas reads as a disabled
  ///   control rather than a live one.
  /// * **Light stops at 0.20.** Past that a record's colour has been darkened
  ///   into something indistinguishable from the text around it, and the accent
  ///   stops being a colour at all.
  ///
  /// Neither limit is ever actually reached in the sweep — the worst hue on the
  /// dark ground clears well before the ceiling, and the worst on the light one
  /// is yellow at 55°, which needs 0.23. They are there so a future change to
  /// the ground cannot silently produce black or white.
  ///
  /// A light ground costs the accent something real here and it is worth saying
  /// plainly: a yellow record on white produces a dark olive, because a legible
  /// yellow on white does not exist. `test/accent_palette_test.dart` sweeps the
  /// whole wheel on both grounds; what it can guarantee is legibility and hue,
  /// not that every record's colour stays as vivid as its sleeve.
  static Color _legible(
    double hue,
    double saturation,
    GroundPalette ground,
    double startAt,
  ) {
    final lighten = ground.brightness == Brightness.dark;
    // The reinforced grounds move the floor to 7:1, so the walk needs somewhere
    // further to walk to. The worst hue on each — 230° on dark, 125° on light —
    // lands at 0.71 and 0.20 respectively, so neither limit is reached; they
    // are widened rather than removed for the same reason they exist at all, so
    // that a future change to a ground cannot silently produce white or black.
    final floor = ground.highContrast ? _minContrastHighContrast : _minContrast;
    final limit = ground.highContrast
        ? (lighten ? 0.92 : 0.14)
        : (lighten ? 0.86 : 0.20);
    final step = lighten ? 0.03 : -0.03;

    var lightness = startAt;
    var color = _shift(hue, saturation, lightness);

    while (contrastRatio(color, ground.canvas) < floor &&
        (lighten ? lightness < limit : lightness > limit)) {
      lightness += step;
      color = _shift(hue, saturation, lightness);
    }
    return color;
  }

  static Color _shift(double hue, double saturation, double lightness) =>
      HSLColor.fromAHSL(
        1,
        hue,
        saturation,
        lightness.clamp(0.08, 0.95),
      ).toColor();

  /// Near-black rather than pure black, matching the app's own type colour.
  /// `#0A0A0A` has a relative luminance of about 0.003 rather than zero, which
  /// is worth roughly 6% of every contrast ratio it takes part in.
  static const _inkDark = Color(0xFF0A0A0A);
  static const _inkLight = Color(0xFFFFFFFF);

  @override
  bool operator ==(Object other) =>
      other is AccentPalette &&
      other.base == base &&
      other.hover == hover &&
      other.pressed == pressed &&
      other.wash == wash &&
      other.onAccent == onAccent;

  @override
  int get hashCode => Object.hash(base, hover, pressed, wash, onAccent);
}
