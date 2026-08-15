import 'package:material_ui/material_ui.dart';

import '../tokens/app_colors.dart';
import 'accent_palette.dart';
import 'ground_palette.dart';

/// Product tokens that Material's theme has no concept of.
///
/// `ThemeData` can describe a button and a divider; it has nothing to say about
/// what colour "on device" is, or which surface the transport strip sits on.
/// Those live here so that no widget ever reaches for a raw `Color(0xFF…)` to
/// express a product idea.
///
/// It is also where the *accent* lives, and that is the reason this extension
/// earned its keep to begin with. The accent is not a constant: it is taken
/// from the record currently playing (see [AccentPalette]), so a widget that
/// reads `AppColors.accent` directly is a widget frozen on Signal Blue while
/// the rest of the interface has turned red.
///
/// It now earns its keep a second time, for the same reason twice over. The
/// *ground* is not a constant either — the product has a light theme and a
/// setting to choose it (see [GroundPalette]) — so a widget that reads
/// `AppColors.textPrimary` directly is a widget painting near-white type on a
/// near-white page. [AppColors] is the dark ground's defaults, which is what a
/// widget with no theme above it still falls back to; the live values are here.
///
/// Putting the ground on the same `ThemeExtension` as the accent rather than in
/// an inherited widget of its own is the whole trick: `MaterialApp` lerps a
/// theme change, and [lerp] carries every slot across, so switching to light
/// mode cross-fades the entire interface in one animation instead of cutting.
///
/// Reached through [MusicThemeX.music] on `BuildContext`.
@immutable
class MusicTheme extends ThemeExtension<MusicTheme> {
  const MusicTheme({
    required this.accent,
    required this.accentHover,
    required this.accentPressed,
    required this.accentWash,
    required this.onAccent,
    required this.accentField,
    required this.onAccentField,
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
    required this.scrim,
    required this.positive,
    required this.caution,
    required this.negative,
    required this.playerSurface,
    required this.playerBorder,
    required this.nowPlaying,
    required this.onDevice,
    required this.syncing,
    required this.offline,
    required this.lossless,
    required this.rowHover,
    required this.rowSelected,
    required this.artworkPlaceholder,
    required this.artworkPlaceholderMark,
  });

  /// The product's one colour, as it stands right now.
  ///
  /// Spent on exactly one idea: *this is the live thing*. Play, progress, the
  /// current row, the selected destination, active sync. Spending it anywhere
  /// else is what would make it stop meaning anything — and that rule matters
  /// more, not less, now that the colour changes with the music.
  final Color accent;

  /// One step away from the ground, for a hovered accent control on the desktop.
  final Color accentHover;

  /// One step towards the ground, for a pressed accent control.
  final Color accentPressed;

  /// A 14% wash, for the background of a selected row.
  final Color accentWash;

  /// Text and icons on top of [accent]. Computed per accent rather than fixed
  /// at white: a yellow record produces a yellow play button, and a white glyph
  /// on it is invisible.
  final Color onAccent;

  /// The accent as a *filled area* rather than as a mark, and the ink that goes
  /// on it.
  ///
  /// The same record's colour at the lightness a poster field uses — in fact
  /// the very same colour the shelf card for that record is painted in. Use it
  /// wherever the accent fills a region big enough to hold something inside it:
  /// the phone's mini player, the selected block in the desktop sidebar, the
  /// one filled play button, a badge with a number in it.
  ///
  /// Use [accent] instead wherever the accent *is* the thing being drawn — type
  /// on the current row, a progress line, a glyph. That one has to be legible
  /// against the page and on a white page is therefore much darker. See
  /// [AccentPalette.field] for why the split exists and why it did not need to
  /// before there was a light ground.
  final Color accentField;
  final Color onAccentField;

  // ------------------------------------------------------------------- ground
  //
  // The same slots [GroundPalette] declares, carried through to the widget
  // tree. They are copied rather than exposed as a nested `ground` object so
  // that a call site reads `context.music.textSecondary` and not
  // `context.music.ground.textSecondary` — this is the most-read part of the
  // design system and one extra hop, four hundred times, is a real cost in a
  // file somebody is trying to scan.

  /// Behind everything.
  final Color canvas;

  /// The default raised value — rows, sidebar, player strip, dialogs.
  final Color surface;

  /// One step further from the canvas than [surface]. On the dark ground that
  /// is lighter; on the light ground it is darker, because there is nowhere
  /// above white to go. See [GroundPalette.surfaceRaised].
  final Color surfaceRaised;

  /// Hairlines, and the one rule that has to be seen.
  final Color divider;
  final Color dividerStrong;

  /// Type.
  final Color textPrimary;
  final Color textSecondary;
  final Color textDisabled;

  /// Hover and press washes, as overlays so they work over artwork too.
  final Color hoverOverlay;
  final Color pressOverlay;

  /// A flat overlay over a region the ground does not control, so its own text
  /// colour survives being put on top of one.
  final Color scrim;

  /// Status, always alongside a word rather than instead of one.
  final Color positive;
  final Color caution;
  final Color negative;

  // ------------------------------------------------------------------ product

  /// The desktop transport strip and the phone's tab bar. Deliberately its own
  /// slot rather than reusing [surface]: this is chrome that never goes away,
  /// and it should be able to separate itself from the content without a
  /// shadow.
  ///
  /// It stopped covering the phone's mini player when that became a floating
  /// card filled with the accent — the playing record's own colour. The tab bar
  /// underneath it deliberately did *not* follow: colouring both would leave the
  /// bottom of the phone with no chrome on it at all, only one large coloured
  /// region, and the quiet half is what the loud half is read against.
  final Color playerSurface;

  /// The single hairline above the player.
  final Color playerBorder;

  /// The currently playing row, and the equaliser glyph beside it.
  final Color nowPlaying;

  /// Downloaded and available without the computer.
  final Color onDevice;

  /// A transfer in flight.
  final Color syncing;

  /// On the computer, not on this device.
  final Color offline;

  /// Lossless and hi-res quality marks.
  ///
  /// The accent, not the positive green. Lossless is a *tier*, not a success
  /// state — nothing succeeded when a file turned out to be FLAC — and painting
  /// it green was the stock semantic reflex: the one place a second hue
  /// appeared beside the accent for no reason a reader could name. The badge
  /// already says the word "LOSSLESS", which is what carries the meaning; the
  /// colour only has to say "this is worth noticing", and that is the accent's
  /// entire job.
  final Color lossless;

  /// Pointer hover on a row. An overlay, so it works over artwork too.
  final Color rowHover;

  /// A selected row or destination.
  final Color rowSelected;

  /// The flat fill behind missing artwork, and the glyph inside it.
  final Color artworkPlaceholder;
  final Color artworkPlaceholderMark;

  /// One [ground] wearing one [accent].
  ///
  /// The product shipped dark-only for its whole life, and the design system
  /// document used to argue that this was a decision rather than an omission:
  /// album artwork is photographic and reads against black the way a record
  /// sleeve reads against a shelf. That argument was true and it has been
  /// overruled, because the reason people ask for a light theme is not that
  /// they think it flatters album art — it is that they are using the app in
  /// daylight, or beside every other window on a white desktop, or because a
  /// black screen at 300 nits is genuinely painful to some readers.
  ///
  /// What the light ground costs is real and is not paid back: covers lose the
  /// shelf effect and sit on the page as bright rectangles rather than as
  /// objects, the poster register goes from being an intensification of the
  /// page to being a departure from it, and the status colours give up about
  /// half their contrast (see [GroundPalette.light]). The dark ground remains
  /// the one the product is *designed* in and the one [ThemeMode.system] gives
  /// anybody whose platform has not said otherwise.
  factory MusicTheme.of(
    AccentPalette accent, {
    GroundPalette ground = GroundPalette.dark,
  }) =>
      MusicTheme(
        accent: accent.base,
        accentHover: accent.hover,
        accentPressed: accent.pressed,
        accentWash: accent.wash,
        onAccent: accent.onAccent,
        accentField: accent.field,
        onAccentField: accent.onField,
        canvas: ground.canvas,
        surface: ground.surface,
        surfaceRaised: ground.surfaceRaised,
        divider: ground.divider,
        dividerStrong: ground.dividerStrong,
        textPrimary: ground.textPrimary,
        textSecondary: ground.textSecondary,
        textDisabled: ground.textDisabled,
        hoverOverlay: ground.hoverOverlay,
        pressOverlay: ground.pressOverlay,
        scrim: ground.scrim,
        positive: ground.positive,
        caution: ground.caution,
        negative: ground.negative,
        playerSurface: ground.surface,
        playerBorder: ground.divider,
        nowPlaying: accent.base,
        onDevice: ground.positive,
        syncing: accent.base,
        offline: ground.textDisabled,
        lossless: accent.base,
        rowHover: ground.hoverOverlay,
        rowSelected: accent.wash,
        artworkPlaceholder: ground.artworkPlaceholder,
        artworkPlaceholderMark: ground.artworkPlaceholderMark,
      );

  /// The dark ground with nothing playing: Signal Blue, the brand colour.
  ///
  /// Also what [MusicThemeX.music] falls back to, so a widget pumped in a test
  /// without a full `MaterialApp` around it still gets a coherent palette — and
  /// it falls back to *dark* deliberately. A fallback is a guess, and the right
  /// guess is the ground the product is designed in rather than whichever one
  /// the machine running the test happens to prefer.
  static final dark = MusicTheme.of(AccentPalette.signal);

  /// The light ground with nothing playing.
  static final light = MusicTheme.of(
    AccentPalette.signalFor(GroundPalette.light),
    ground: GroundPalette.light,
  );

  @override
  MusicTheme copyWith({
    Color? accent,
    Color? accentHover,
    Color? accentPressed,
    Color? accentWash,
    Color? onAccent,
    Color? accentField,
    Color? onAccentField,
    Color? canvas,
    Color? surface,
    Color? surfaceRaised,
    Color? divider,
    Color? dividerStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textDisabled,
    Color? hoverOverlay,
    Color? pressOverlay,
    Color? scrim,
    Color? positive,
    Color? caution,
    Color? negative,
    Color? playerSurface,
    Color? playerBorder,
    Color? nowPlaying,
    Color? onDevice,
    Color? syncing,
    Color? offline,
    Color? lossless,
    Color? rowHover,
    Color? rowSelected,
    Color? artworkPlaceholder,
    Color? artworkPlaceholderMark,
  }) {
    return MusicTheme(
      accent: accent ?? this.accent,
      accentHover: accentHover ?? this.accentHover,
      accentPressed: accentPressed ?? this.accentPressed,
      accentWash: accentWash ?? this.accentWash,
      onAccent: onAccent ?? this.onAccent,
      accentField: accentField ?? this.accentField,
      onAccentField: onAccentField ?? this.onAccentField,
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      divider: divider ?? this.divider,
      dividerStrong: dividerStrong ?? this.dividerStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textDisabled: textDisabled ?? this.textDisabled,
      hoverOverlay: hoverOverlay ?? this.hoverOverlay,
      pressOverlay: pressOverlay ?? this.pressOverlay,
      scrim: scrim ?? this.scrim,
      positive: positive ?? this.positive,
      caution: caution ?? this.caution,
      negative: negative ?? this.negative,
      playerSurface: playerSurface ?? this.playerSurface,
      playerBorder: playerBorder ?? this.playerBorder,
      nowPlaying: nowPlaying ?? this.nowPlaying,
      onDevice: onDevice ?? this.onDevice,
      syncing: syncing ?? this.syncing,
      offline: offline ?? this.offline,
      lossless: lossless ?? this.lossless,
      rowHover: rowHover ?? this.rowHover,
      rowSelected: rowSelected ?? this.rowSelected,
      artworkPlaceholder: artworkPlaceholder ?? this.artworkPlaceholder,
      artworkPlaceholderMark:
          artworkPlaceholderMark ?? this.artworkPlaceholderMark,
    );
  }

  /// Cross-fades between two of these.
  ///
  /// `MaterialApp` animates a theme change over 200ms, and this is what makes
  /// the accent *travel* from one record's colour to the next instead of
  /// snapping. It is the whole reason the accent lives in a theme extension
  /// rather than in an inherited widget of its own.
  ///
  /// Now that the ground rides along, the same 200ms buys the light/dark switch
  /// for free — but only if every slot is listed here. A ground slot left out
  /// of this method does not throw and does not fail a test that checks its
  /// value; it produces one colour that cuts while the other twenty-nine fade,
  /// which is visible and almost impossible to attribute by eye.
  @override
  MusicTheme lerp(covariant MusicTheme? other, double t) {
    if (other == null) return this;
    return MusicTheme(
      accent: Color.lerp(accent, other.accent, t)!,
      accentHover: Color.lerp(accentHover, other.accentHover, t)!,
      accentPressed: Color.lerp(accentPressed, other.accentPressed, t)!,
      accentWash: Color.lerp(accentWash, other.accentWash, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      accentField: Color.lerp(accentField, other.accentField, t)!,
      onAccentField: Color.lerp(onAccentField, other.onAccentField, t)!,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      dividerStrong: Color.lerp(dividerStrong, other.dividerStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textDisabled: Color.lerp(textDisabled, other.textDisabled, t)!,
      hoverOverlay: Color.lerp(hoverOverlay, other.hoverOverlay, t)!,
      pressOverlay: Color.lerp(pressOverlay, other.pressOverlay, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
      positive: Color.lerp(positive, other.positive, t)!,
      caution: Color.lerp(caution, other.caution, t)!,
      negative: Color.lerp(negative, other.negative, t)!,
      playerSurface: Color.lerp(playerSurface, other.playerSurface, t)!,
      playerBorder: Color.lerp(playerBorder, other.playerBorder, t)!,
      nowPlaying: Color.lerp(nowPlaying, other.nowPlaying, t)!,
      onDevice: Color.lerp(onDevice, other.onDevice, t)!,
      syncing: Color.lerp(syncing, other.syncing, t)!,
      offline: Color.lerp(offline, other.offline, t)!,
      lossless: Color.lerp(lossless, other.lossless, t)!,
      rowHover: Color.lerp(rowHover, other.rowHover, t)!,
      rowSelected: Color.lerp(rowSelected, other.rowSelected, t)!,
      artworkPlaceholder:
          Color.lerp(artworkPlaceholder, other.artworkPlaceholder, t)!,
      artworkPlaceholderMark:
          Color.lerp(artworkPlaceholderMark, other.artworkPlaceholderMark, t)!,
    );
  }
}

extension MusicThemeX on BuildContext {
  /// The product tokens.
  ///
  /// Falls back to [MusicTheme.dark] rather than throwing, so a widget can be
  /// pumped in a test without a full `MaterialApp` around it.
  MusicTheme get music =>
      Theme.of(this).extension<MusicTheme>() ?? MusicTheme.dark;

  /// The live accent, which is the thing most callers actually want.
  Color get accent => music.accent;

  /// Which ground this subtree is standing on.
  ///
  /// For the handful of places that genuinely have to branch rather than read a
  /// slot — an asset that ships in two versions, a platform view that has to be
  /// told its own background. Reading a slot is almost always the right answer;
  /// a widget that branches on this and then hard-codes two colours has moved
  /// the palette back out of the design system.
  bool get isLightGround => Theme.of(this).brightness == Brightness.light;
}
