import 'package:flutter/widgets.dart';

/// The Graphic Player palette — **the dark ground's defaults**.
///
/// Deliberately small. The interface is a canvas, three greys, three text
/// values and one accent — everything else on screen is album artwork, which is
/// where the colour is supposed to come from.
///
/// ## None of these are the live values
///
/// This file was the palette for as long as the product had one ground and one
/// accent. It now has two of each: the accent is taken from the record playing
/// (see `AccentPalette`) and the ground is light or dark (see `GroundPalette`).
/// Both are carried to widgets on `MusicTheme`, and **a widget that reads a
/// constant out of this file is a widget pinned to one theme** — frozen on
/// Signal Blue while the window turns red, or painting near-white type on a
/// white page.
///
/// So what is it still for? Three things, and all three are real:
///
/// * It is `GroundPalette.dark`, stated once. That palette lifts every value
///   from here rather than restating them, so the ground the product shipped
///   with has exactly one definition.
/// * It is the fallback `MusicTheme.of` resolves to with no theme above it, so
///   a widget pumped in a test still gets a coherent palette.
/// * `accent`, `accentHover`, `accentPressed`, `accentWash` and `textOnAccent`
///   are the *brand*, which is a fact about the product rather than about the
///   ground — they are what a swatch in Settings offers and what the native
///   notification hard-codes.
///
/// The rejected alternative was to delete the class and put the dark values
/// inline in `GroundPalette`. It would have removed the temptation, and it
/// would also have removed the doc comments below, which are the only written
/// record of why the canvas is `#090909` rather than `#000000`.
///
/// Nothing outside this file invents a colour. If a widget needs one that isn't
/// here, it belongs in [MusicTheme] as a semantic slot rather than a raw value.
abstract final class AppColors {
  // ------------------------------------------------------------------ surfaces

  /// Behind everything. Near-black rather than pure black: on OLED a true
  /// #000000 makes the edge of every artwork tile disappear into the panel, and
  /// the grid stops reading as a grid.
  static const canvas = Color(0xFF090909);

  /// The default raised value — rows, sidebar, player strip.
  static const surface = Color(0xFF121212);

  /// One step further up, for something sitting on a [surface]: an input inside
  /// a panel, a hovered row, a pressed tile.
  static const surfaceRaised = Color(0xFF1B1B1B);

  /// Hover and press washes, as overlays rather than fixed colours, so they
  /// work on top of an artwork-derived region as well as on the canvas.
  static const hoverOverlay = Color(0x0DFFFFFF);
  static const pressOverlay = Color(0x1AFFFFFF);

  /// Hairlines. Used far more than borders — the design separates with a single
  /// rule and a gap, not with a card outline.
  static const divider = Color(0xFF242424);

  /// A slightly brighter rule for the one separator that has to be seen, such
  /// as the top edge of the desktop player strip.
  static const dividerStrong = Color(0xFF323232);

  // ---------------------------------------------------------------------- text

  /// Very slightly warm white. Pure #FFFFFF against a near-black canvas has a
  /// hard, blue-ish glare at large sizes, and this design sets type very large.
  static const textPrimary = Color(0xFFF7F7F5);

  /// Artist names, metadata, secondary rows. 6.4:1 on [canvas] — comfortably
  /// past AA for body text.
  static const textSecondary = Color(0xFF929292);

  /// Disabled and de-emphasised only. 3.1:1 on [canvas], which is AA for large
  /// text and for non-text UI, and is deliberately not used for anything a
  /// reader must be able to make out.
  static const textDisabled = Color(0xFF5F5F5F);

  /// Text and icons sitting on top of [accent] or an artwork-derived fill.
  static const textOnAccent = Color(0xFFFFFFFF);

  // -------------------------------------------------------------------- accent

  /// Signal Blue. The product's one colour.
  ///
  /// Somewhere between cobalt and ultraviolet — far enough from the blue that
  /// every other piece of software on the machine already uses that it reads as
  /// a decision rather than a default.
  ///
  /// It carries 4.6:1 on [canvas], so it is legible as text on its own, and it
  /// is used for exactly one idea: *this is the live thing*. Play, progress,
  /// the current row, the selected destination, active sync. Spending it
  /// anywhere else is what would make it stop meaning anything.
  static const accent = Color(0xFF4D6BFF);

  /// Pressed state for filled accent controls.
  static const accentPressed = Color(0xFF3A56E8);

  /// The lighter end, for a hovered accent control on the desktop.
  static const accentHover = Color(0xFF6B84FF);

  /// A 14% wash, for the background of a selected row. Used sparingly — the
  /// selected state is normally carried by brighter type and an indicator, not
  /// by a filled block.
  static const accentWash = Color(0x244D6BFF);

  // -------------------------------------------------------------------- status
  //
  // Status is never communicated by colour alone (§50): every one of these
  // travels with a word or a glyph. The colour is reinforcement.

  /// On device, synced, available offline.
  static const positive = Color(0xFF3ECF7E);

  /// In progress, degraded, needs attention but is not broken.
  static const caution = Color(0xFFE7B23C);

  /// Failed, disconnected, destructive.
  static const negative = Color(0xFFE5484D);

  // ---------------------------------------------------------------- artwork gap

  /// The fill behind artwork that is missing or still decoding.
  ///
  /// A flat surface value, not a gradient. A missing cover should read as a
  /// deliberate blank in the grid, not as a decorative panel competing with the
  /// real covers beside it.
  static const artworkPlaceholder = Color(0xFF1B1B1B);

  /// The glyph drawn inside that blank.
  static const artworkPlaceholderMark = Color(0xFF3A3A3A);

  /// Scrim over an artwork-derived region where type has to stay legible.
  ///
  /// Applied as a flat overlay, never as a blur.
  static const scrim = Color(0x99000000);

  // -------------------------------------------------------------- celebration

  /// The three hues the launch animation sweeps through, blue to magenta.
  ///
  /// Named here rather than left inline in the splash because two things draw
  /// them now: the ground travelling under the mark on the way in, and the
  /// confetti that marks a build having confirmed it is the newest one. A
  /// celebration in colours the arrival never used would read as a third
  /// brand; sharing them makes both moments the same gesture.
  ///
  /// Fixed rather than theme-derived, and that is the exception this pair of
  /// moments earns: neither happens *inside* the interface. The splash runs
  /// before there is a record to take an accent from, and the confetti is
  /// about the app itself rather than about anything on screen behind it.

  /// Signal Blue, where the sweep starts — the brand [accent] under another
  /// name, so the two can never drift apart.
  static const skyStart = accent;

  /// The two the ground travels through on its way out. Hues rather than
  /// tints: the sweep has to be legible as *change* in a second and a bit, and
  /// the white mark has to stay well clear of every colour it passes over —
  /// which rules out the obvious pastel end of the journey.
  static const skyMid = Color(0xFF7B4DFF);
  static const skyEnd = Color(0xFFFF4D9B);

  const AppColors._();
}
