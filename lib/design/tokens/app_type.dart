import 'package:flutter/widgets.dart';

/// The type system.
///
/// Typography is the main visual effect in this product, so the scale is built
/// for contrast rather than for gentle steps: [AppType.hero] is five times the
/// size of [AppType.utility], and the jump between them is the composition.
///
/// Every style in the app comes from here. A `fontSize:` written inline in a
/// widget is a bug, not a shortcut.
///
/// ## None of these carry a colour
///
/// They used to. Every style named a value out of `AppColors` — [hero] was
/// near-white, [metadata] was grey — and for a dark-only product that read as
/// convenience rather than as a category error. It stopped reading that way the
/// moment there were two grounds, because a `const TextStyle` cannot hold two
/// colours and roughly a hundred and eighty call sites were passing one of
/// these to a `Text` as though it could. On a white page, every one of them
/// would have painted near-white type.
///
/// So a type token is now size, weight, tracking and leading, and nothing else.
/// Colour is a fact about the ground, and it arrives the way Flutter already
/// wanted it to: `Text` merges the ambient `DefaultTextStyle` under whatever
/// style it is given, and `AppTheme` puts the ground's own text colour there.
/// A widget that wants the secondary voice says so — `.copyWith(color:
/// context.music.textSecondary)` — which is more typing and is honest, because
/// "this line is quieter than the one above it" was always a decision the
/// screen was making and not something the font size implied.
///
/// It fixes a bug on the way past. `PosterField` pushes its computed ink into
/// `DefaultTextStyle` precisely so that plain text inside a poster is legible on
/// whatever field the record produced — and a style with a baked colour won
/// against it every time. `Text('GNX', style: AppType.display)` on a yellow
/// poster was near-white on yellow, and it is now the poster's black.
///
/// The rejected alternative was to keep the colours and sweep all hundred and
/// eighty sites to a `.ink(context)` extension. Same number of edits, an extra
/// idiom to learn, and it would have left a token holding a value it has no
/// business having an opinion about.
abstract final class AppType {
  /// Geist — a contemporary neo-grotesk. Bundled rather than downloaded: this
  /// app has to work with no network at all, which is the whole point of it.
  ///
  /// Only the five weights in `pubspec.yaml` exist as real files. Asking for
  /// one that isn't there makes the engine synthesise it, and synthesised bold
  /// on a grotesk looks smeared at the sizes this design sets. Stick to
  /// 400 / 500 / 600 / 700 / 900.
  static const family = 'Geist';

  /// The secondary voice, for technical metadata only — durations, formats,
  /// sample rates, sizes. Seasoning, not a theme.
  static const monoFamily = 'GeistMono';

  /// Geist covers Latin, Greek and Cyrillic and nothing else, so anything CJK
  /// falls through to whatever the OS ships. Listing all of them is harmless —
  /// the engine skips families that aren't installed — and it means a Japanese
  /// album title renders in a real face on every platform instead of tofu.
  static const fallback = <String>[
    // Apple
    'PingFang SC', 'Hiragino Sans', 'Apple SD Gothic Neo',
    // Windows
    'Microsoft YaHei', 'Yu Gothic UI', 'Malgun Gothic', 'Segoe UI',
    // Android
    'Noto Sans CJK SC', 'Noto Sans CJK JP', 'Noto Sans CJK KR', 'Roboto',
  ];

  // ------------------------------------------------------------- expressive
  //
  // Used on Home, artist and album heroes, Now Playing and empty states. These
  // are set tight and heavy — at this scale a grotesk needs negative tracking
  // or the words fall apart into letters.

  /// Stacked editorial headline. `YOUR` / `LIBRARY`.
  ///
  /// Deliberately has a line height below 1 — the two lines should lock
  /// together as one block rather than read as two sentences.
  static const hero = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 56,
    height: 0.94,
    fontWeight: FontWeight.w900,
    letterSpacing: -2.2,
  );

  /// Album and artist names in a hero region.
  static const display = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 40,
    height: 1.0,
    fontWeight: FontWeight.w900,
    letterSpacing: -1.6,
  );

  /// Page titles in utility mode, and the track title on Now Playing.
  static const heading = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 28,
    height: 1.08,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.8,
  );

  // ---------------------------------------------------------------- utility
  //
  // Rows, tables, settings, search results. Smaller, quieter, faster to scan.

  /// A run of content: "Recently added", "Albums".
  static const section = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 20,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.4,
  );

  /// Song titles, album titles in a grid, row headlines.
  static const title = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 16,
    height: 1.25,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
  );

  /// Running text, and the label on a control.
  static const body = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 15,
    height: 1.45,
    fontWeight: FontWeight.w400,
  );

  /// Artist names under a title, and the second line of any row.
  static const metadata = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 13,
    height: 1.35,
    fontWeight: FontWeight.w400,
  );

  /// The label on a control: a chip, a segment, a short status beside an icon.
  ///
  /// Its own role because the alternatives are both wrong. [title] is a row
  /// headline and too heavy in a chip row; [utility] is tuned for uppercase —
  /// its 1.3 letter spacing is what makes ALL-CAPS readable, and setting
  /// sentence case at that tracking looks like the spacing was left on by
  /// accident. Controls are sentence case, so they need their own tracking.
  static const control = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 14,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
  );

  /// The smallest supporting text. Not for anything that must be read.
  static const caption = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 11,
    height: 1.2,
    fontWeight: FontWeight.w500,
  );

  // ------------------------------------------------------------------ labels

  /// The small uppercase editorial label: `RECENTLY ADDED / 12`.
  ///
  /// The letter spacing is doing the work here. Uppercase at 11px with normal
  /// tracking reads as shouting; opened up it reads as a caption in a magazine,
  /// which is the intent. Callers pass text already uppercased — see
  /// [UtilityLabel], which is how this should normally be reached.
  static const utility = TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: 11,
    height: 1.1,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.3,
  );

  /// Technical metadata in the secondary voice: `FLAC / 24-BIT / 96 KHZ`.
  static const mono = TextStyle(
    fontFamily: monoFamily,
    fontFamilyFallback: fallback,
    fontSize: 12,
    height: 1.2,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.6,
  );

  /// A duration or a count, in the mono voice at row size.
  static const monoSmall = TextStyle(
    fontFamily: monoFamily,
    fontFamilyFallback: fallback,
    fontSize: 11,
    height: 1.2,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.4,
  );

  // --------------------------------------------------------------- responsive

  /// The hero size for a given content width.
  ///
  /// Editorial scale only works if the words still fit the column. A 56px hero
  /// is right on a desktop and on a large phone; on a 320pt phone it turns
  /// "RECENTLY ADDED" into four lines of two syllables. Rather than let each
  /// screen guess, the ramp lives here.
  static TextStyle heroFor(double width) {
    if (width >= 1200) {
      return hero.copyWith(fontSize: 72, letterSpacing: -3.0);
    }
    if (width >= 600) return hero;
    if (width >= 380) return hero.copyWith(fontSize: 44, letterSpacing: -1.7);
    return hero.copyWith(fontSize: 36, letterSpacing: -1.3);
  }

  /// The display size for a given content width, on the same principle.
  static TextStyle displayFor(double width) {
    if (width >= 1200) {
      return display.copyWith(fontSize: 52, letterSpacing: -2.0);
    }
    if (width >= 600) return display;
    if (width >= 380) {
      return display.copyWith(fontSize: 32, letterSpacing: -1.2);
    }
    return display.copyWith(fontSize: 27, letterSpacing: -1.0);
  }

  const AppType._();
}
