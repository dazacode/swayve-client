import 'package:flutter/widgets.dart';

/// The spacing scale.
///
/// Grouping in this design is done with space and type, not with borders and
/// cards, which puts a great deal of weight on these numbers being consistent.
/// A one-off `EdgeInsets.only(left: 19)` is what makes a layout feel drawn by
/// hand rather than composed.
///
/// Optical corrections are legitimate and rare. When one is genuinely needed,
/// write the reason next to it.
abstract final class AppSpace {
  static const none = 0.0;

  /// Between a label and the thing it labels.
  static const xxs = 4.0;

  /// Inside a dense control; between an icon and its text.
  static const xs = 8.0;

  /// Between rows in a list.
  static const sm = 12.0;

  /// The default gap. Page gutters on a phone, padding inside a row.
  static const md = 16.0;

  /// Between a section header and its content.
  static const lg = 24.0;

  /// Between two sections.
  static const xl = 32.0;

  /// Above a major section on a page that has room for it.
  static const xxl = 48.0;

  /// Editorial breathing room, above a hero.
  static const xxxl = 64.0;

  const AppSpace._();
}

/// Corner radii.
///
/// Rounding is not the identity here, so the scale is short and the values are
/// small. An album cover is square because an album is a square object; a
/// 24-pixel radius on everything is the single most reliable way to make an
/// interface look like every other Flutter template.
abstract final class AppRadii {
  /// Track rows, small tiles, inputs, buttons.
  static const small = 6.0;

  /// Panels, sheets, larger tiles.
  static const medium = 10.0;

  /// The largest rectangle rounding in the product.
  static const large = 14.0;

  /// Only where the shape carries meaning: a filled transport button, a
  /// selected filter chip, a progress track.
  static const pill = 999.0;

  static const BorderRadius allSmall = BorderRadius.all(Radius.circular(small));
  static const BorderRadius allMedium =
      BorderRadius.all(Radius.circular(medium));
  static const BorderRadius allLarge = BorderRadius.all(Radius.circular(large));
  static const BorderRadius allPill = BorderRadius.all(Radius.circular(pill));

  /// A sheet rising from the bottom edge.
  static const BorderRadius topLarge =
      BorderRadius.vertical(top: Radius.circular(large));

  const AppRadii._();
}

/// The shape language for artwork.
///
/// Shape carries meaning in this product, and it is the fastest way to tell
/// what a thing is before reading a word of it:
///
/// ```text
/// SQUARE       album
/// CIRCLE       artist
/// SOFT SQUARE  playlist / collection
/// ```
///
/// So artwork never takes a free-form radius — it takes one of these.
enum ArtworkShape {
  /// An album. Square, with only the hairline rounding needed to stop the
  /// corner pixels looking ragged against a dark canvas.
  album,

  /// An artist. A circle.
  artist,

  /// A playlist, a genre, "recently added" — anything assembled rather than
  /// released.
  collection;

  /// The radius for this shape at a given edge length.
  ///
  /// Album rounding is proportional and capped: 2% of the edge means a 48pt row
  /// thumbnail gets ~1pt and a 320pt hero gets 6pt, which reads as the same
  /// treatment at both sizes. A fixed radius does not — 6pt on a 48pt tile is a
  /// visibly rounded square, and the grid stops looking like a shelf of records.
  BorderRadius radius(double size) => switch (this) {
        ArtworkShape.album =>
          BorderRadius.circular((size * 0.02).clamp(1.0, 6.0)),
        ArtworkShape.artist => BorderRadius.circular(size / 2),
        ArtworkShape.collection =>
          BorderRadius.circular((size * 0.06).clamp(4.0, AppRadii.large)),
      };
}

/// Fixed sizes for recurring chrome, so independent layouts agree with one
/// another about how tall the furniture is.
abstract final class AppSizes {
  /// The desktop sidebar, expanded and collapsed.
  static const sidebarWidth = 232.0;
  static const sidebarCollapsed = 72.0;

  /// The desktop transport strip.
  static const playerBarHeight = 80.0;

  /// The phone's mini player and tab bar.
  static const miniPlayerHeight = 62.0;
  static const tabBarHeight = 56.0;

  /// Artwork in a list row.
  static const rowArtwork = 44.0;

  /// The smallest an artwork tile is allowed to get before the grid drops a
  /// column.
  static const gridMinTile = 168.0;

  /// The widest a column of running text is allowed to become. Beyond this the
  /// eye loses the start of the next line.
  static const maxProseWidth = 680.0;

  /// Minimum hit target. Below this a control is hard to hit with a thumb and
  /// fails accessibility guidance.
  static const minTouchTarget = 44.0;

  const AppSizes._();
}
