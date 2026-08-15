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
  ///
  /// Grew from 80 when the strip took the composition every desktop player
  /// uses: a 56pt cover, a 48pt play button and a scrubber with a figure at
  /// each end. At 80 the play button had to shrink to 32 to fit beside the
  /// scrubber, which left the one control everything else is arranged around
  /// smaller than the skip buttons either side of it.
  static const playerBarHeight = 96.0;

  /// The phone's mini player and tab bar.
  ///
  /// [miniPlayerHeight] is the height of the player *card* and nothing else.
  /// The gaps that hold it off the screen edges and off the tab bar belong to
  /// the shell and are written there, because they are a composition decision
  /// rather than a size two independent layouts have to agree on.
  ///
  /// It read 74 for as long as the card carried three transport buttons, and
  /// 74 was the right height for that card: a 52pt cover with 8pt of accent
  /// above and below it, beside skip / play / skip. What changed is what the
  /// card is *for*. Previous and next are a horizontal swipe now — one motion
  /// across a 350pt target, rather than a 44pt box eight pixels from two other
  /// 44pt boxes — so the card holds what has to be legible while standing on
  /// screen permanently and nothing else: the cover, the title, how far in, and
  /// one way to stop.
  ///
  /// That fits in 56, and 56 is not an arbitrary shrink — it is
  /// [tabBarHeight], so the card and the bar beneath it read as one object
  /// rather than as two pieces of furniture stacked up.
  static const miniPlayerHeight = 56.0;
  static const tabBarHeight = 56.0;

  /// Artwork in a list row.
  static const rowArtwork = 44.0;

  /// Artwork on the phone's player card.
  ///
  /// It used to be 52 — a step *above* [rowArtwork], so that the card would not
  /// read as one more row that happened to be coloured in. That distinction is
  /// now carried by the accent field the card is painted in and by the fact
  /// that it does not scroll, neither of which a list row can imitate, so the
  /// cover no longer has to win the argument on size alone. At 40 inside a 56pt
  /// card it keeps 8pt of accent above and below it, which is the same
  /// breathing room the 52 had inside 74.
  static const miniPlayerArtwork = 40.0;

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

/// How big the one large piece of artwork on a poster screen is allowed to
/// get, per role.
///
/// Four screens each compose around one oversized image — Now Playing's
/// record, an album poster's cover, an artist poster's circular portrait,
/// Home's single feature release — and each had grown its own floor and
/// ceiling as a private local constant, including a `420.0` written out twice
/// on the same screen. The roles still take different fractions of their
/// available width, because they are composing different things (a disc is
/// meant to overflow its column and be cropped by the page edge; a cover *is*
/// the page; a circular portrait reads as "too big" sooner than a square
/// cover of the same edge length; a feature is one row of emphasis among the
/// shelves below it) — that ratio stays a decision local to each screen's own
/// layout, documented there. What belongs here is only the clamp: the
/// legibility floor and the "stops being that object and starts being a
/// wall" ceiling, so a fifth screen reaching for a hero image finds the
/// existing answers instead of inventing a fifth pair.
abstract final class HeroArtwork {
  /// Now Playing's record. The floor is a phone this narrow only in landscape
  /// or split-view; the ceiling is where a disc stops reading as an object on
  /// a page and starts being the page itself.
  static const disc = (floor: 200.0, ceiling: 560.0);

  /// An album poster's cover.
  static const cover = (floor: 200.0, ceiling: 420.0);

  /// An artist poster's circular portrait. A lower ceiling than [cover]: a
  /// 420pt circle reads as a wall well before a 420pt square does, because a
  /// circle's edges already crop the frame it sits in.
  static const portrait = (floor: 150.0, ceiling: 320.0);

  /// Home's single feature release — sized as one row of emphasis, never a
  /// second masthead.
  static const feature = (floor: 180.0, ceiling: 260.0);
}
