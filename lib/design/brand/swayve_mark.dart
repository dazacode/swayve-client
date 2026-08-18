import 'package:flutter/widgets.dart';

/// The Swayve mark, as geometry the app can animate rather than as a picture
/// it can only place.
///
/// The brand files in `assets/brand` are the source of truth for the shapes —
/// `swayve-glyph.svg` is the S, `swayve-wave.svg` is the four-bar level meter,
/// and `assets/logo.svg` is the two of them in one file. What lives here is the
/// same path data, embedded as Dart, and `swayve_mark_test.dart` fails the
/// build if the two ever drift apart. That test is the whole reason this is
/// allowed to be a copy.
///
/// ## Why not just render the SVG
///
/// Because the splash has to take the mark apart. Each bar slides out from
/// behind the S on its own schedule, so each one needs to be a [Path] this app
/// can translate independently — which a rasterised or wholesale-rendered SVG
/// cannot give without a vector library and a runtime parse of a file that is
/// not currently even declared as a Flutter asset. Four cubic-only paths and
/// forty lines of parser is the smaller thing to own, and it costs the app no
/// dependency and no asset load on the launch path, which is exactly the moment
/// the splash needs to draw.
///
/// Everything below is in **logo space**: the coordinate system of
/// `assets/logo.svg`, whose viewBox is `0 0 835.41 675.82`. Callers scale it
/// once and animate inside it, so the numbers here stay the numbers a designer
/// would read off the artboard.
abstract final class SwayveMark {
  const SwayveMark._();

  /// The artboard, from `assets/logo.svg`'s viewBox.
  static const Size viewBox = Size(835.41, 675.82);

  /// The S, from `assets/brand/swayve-glyph.svg`.
  static const String glyphData =
      'M486.75 462.36c.39 111.52-94.14 204.43-210.86 206.11-10.82-.1-149.48.96-224.22-.66-20.68-3.22-37.59-19.16-41.93-39.82C6.49 581.93-.5 516.24 61.46 514.92c19.74-1.68 137.03 3.29 199.94-.25 19.92-1.12 34.38-3.1 38.58-6.41 42-25.01 27.17-92.77-23.22-94.44-23.62-.04-58.28-.24-75.29.13-274.89 6.03-272.8-440.61 32.9-406.74 52.41-.19 130.12.13 174.94 0 18.14-.08 35.56 9.81 44.37 25.03 4.15 6.92 6.63 15.02 7.09 23.19.69 31.59 4.68 71.83-17.3 91.58-6.8 6.49-19.21 11.12-31.33 11.84-16.97.65-172.01-.46-187.85.58-71.25 6.95-73.76 82.79-13.41 97.04 10.78 3.11 22 2.96 33.15 2.43 121.57-18.33 244.16 76.66 242.73 203.26z';

  /// The four bars, **left to right**.
  ///
  /// Deliberately not in the order `swayve-wave.svg` declares them — the file
  /// happens to list them 1st, 4th, 3rd, 2nd, which is invisible when the mark
  /// is drawn all at once and is exactly wrong the moment anything wants to
  /// stagger them across the artboard. Reading order is the useful order here,
  /// so the reordering happens once, here, rather than in every animation that
  /// wants to deal them out.
  static const List<String> barData = <String>[
    // x 525.19..570.34
    'M558.47 556.81c-12.49 1.23-32.11 2.63-33.07-12.78.53-24.51-1.09-387.69.55-415.41 1.62-5.17 6.2-9.16 11.67-9.71 12.83-1.64 34.41-1.86 32.62 15.82-.08 107.37.03 293.92.08 406.97-1.11 8.49-4.39 13.99-11.69 15.07l-.15.02Z',
    // x 613.19..658.64 — the tall one, and the only bar that runs the full
    // height of the artboard.
    'M646.94 674.78c-11.59 1.71-27.93 2.82-32.59-9.45-.15-36.51-3.16-622.34 1.17-657.28C619.66.37 631.04-.3 639.48.08c9.49-.65 19.92 5.48 19.09 15.92-.18 153.84.36 487.74-.17 646.82-.64 5.7-5.53 10.67-11.27 11.92z',
    // x 701.76..747.09
    'M735.49 482.73c-10.8 0-27.36 4.05-32.12-7.75-3.07-24.76-.75-204.75-1-270.86.58-6.71 6.3-10.63 12.52-11.17 10.97-.57 30.65-3.46 31.75 11.72.52 37.06.69 211.19-.06 267.7-.98 5.3-5.5 9.83-10.9 10.34l-.18.02Z',
    // x 790.36..835.41 — the short one.
    'M823.56 395.22c-12.28-.11-32.56 4.45-32.86-12.64-.63-24.44-.22-80.61-.08-90.98.67-6.93 7.05-11.71 14.31-11.27 12.44.05 29.94-2.85 30.27 12.65-.02 11.62.54 61.2-.08 87.04.63 7.5-3.24 14.63-11.37 15.17z',
  ];

  /// Where the S stops, in logo space.
  ///
  /// The splash clips the bar layer to everything right of this line, which is
  /// what lets a bar be *behind the initial* rather than merely underneath it:
  /// painting the S over a bar would still leave the bar showing through the
  /// letterform's counters and above and below its arms.
  static const double glyphRight = 486.77;

  /// The left edge each bar comes to rest at, in logo space, left to right.
  static const List<double> barLeft = <double>[525.19, 613.19, 701.76, 790.36];

  /// How wide each bar is, left to right. Near enough identical — they are the
  /// same bar four times at four heights — but stated per bar rather than as
  /// one number, because a bar has to start far enough left to be *completely*
  /// hidden and rounding that from an average is how a sliver of one of them
  /// shows on the first frame.
  static const List<double> barWidth = <double>[45.15, 45.45, 45.32, 45.05];

  /// Parsed once per process. Parsing is cheap — six hundred-odd numbers — but
  /// it is not free, and the one place that asks for these is a painter running
  /// at sixty frames a second on the launch path.
  static final Path glyph = parseSvgPath(glyphData);

  /// The bars as paths, in the same left-to-right order as [barData].
  static final List<Path> bars = List<Path>.unmodifiable(
    barData.map(parseSvgPath),
  );
}

/// Turns SVG path data into a [Path].
///
/// Deliberately partial. It understands move, line, horizontal and vertical
/// line, cubic, smooth cubic and close, in both their absolute and relative
/// spellings, and it throws on everything else — arcs and quadratics included.
/// That is not laziness about the general case, it is the guard: the brand
/// files contain nothing but moves, lines, cubics and closes, and a parser that
/// silently skipped an arc would answer a redrawn logo with a quietly wrong
/// shape rather than with a failing test.
///
/// Implicit repeated commands are handled — `M` followed by three coordinate
/// pairs is a move and two lines, per the SVG grammar — because the brand files
/// are minified and use them.
Path parseSvgPath(String data) {
  final path = Path();
  final tokens = _svgToken.allMatches(data).map((m) => m[0]!).toList();

  var index = 0;
  var currentX = 0.0, currentY = 0.0;
  var startX = 0.0, startY = 0.0;
  // The second control point of the last cubic, reflected on demand by `S`.
  var lastControlX = 0.0, lastControlY = 0.0;
  var lastWasCubic = false;
  String? command;

  double number() {
    if (index >= tokens.length) {
      throw FormatException('Path data ran out mid-command', data);
    }
    final token = tokens[index++];
    final value = double.tryParse(token);
    if (value == null) {
      throw FormatException('Expected a number, found "$token"', data);
    }
    return value;
  }

  while (index < tokens.length) {
    final token = tokens[index];
    if (_isCommand(token)) {
      command = token;
      index++;
      if (command == 'Z' || command == 'z') {
        path.close();
        currentX = startX;
        currentY = startY;
        lastWasCubic = false;
        continue;
      }
    }
    if (command == null) {
      throw FormatException('Path data starts with a number', data);
    }

    final relative = command.toLowerCase() == command;
    switch (command.toUpperCase()) {
      case 'M':
        final x = number() + (relative ? currentX : 0);
        final y = number() + (relative ? currentY : 0);
        path.moveTo(x, y);
        currentX = startX = x;
        currentY = startY = y;
        // A second pair after a move is a line, not another move.
        command = relative ? 'l' : 'L';
        lastWasCubic = false;
      case 'L':
        final x = number() + (relative ? currentX : 0);
        final y = number() + (relative ? currentY : 0);
        path.lineTo(x, y);
        currentX = x;
        currentY = y;
        lastWasCubic = false;
      case 'H':
        final x = number() + (relative ? currentX : 0);
        path.lineTo(x, currentY);
        currentX = x;
        lastWasCubic = false;
      case 'V':
        final y = number() + (relative ? currentY : 0);
        path.lineTo(currentX, y);
        currentY = y;
        lastWasCubic = false;
      case 'C':
        final x1 = number() + (relative ? currentX : 0);
        final y1 = number() + (relative ? currentY : 0);
        final x2 = number() + (relative ? currentX : 0);
        final y2 = number() + (relative ? currentY : 0);
        final x = number() + (relative ? currentX : 0);
        final y = number() + (relative ? currentY : 0);
        path.cubicTo(x1, y1, x2, y2, x, y);
        lastControlX = x2;
        lastControlY = y2;
        currentX = x;
        currentY = y;
        lastWasCubic = true;
      case 'S':
        final x1 = lastWasCubic ? 2 * currentX - lastControlX : currentX;
        final y1 = lastWasCubic ? 2 * currentY - lastControlY : currentY;
        final x2 = number() + (relative ? currentX : 0);
        final y2 = number() + (relative ? currentY : 0);
        final x = number() + (relative ? currentX : 0);
        final y = number() + (relative ? currentY : 0);
        path.cubicTo(x1, y1, x2, y2, x, y);
        lastControlX = x2;
        lastControlY = y2;
        currentX = x;
        currentY = y;
        lastWasCubic = true;
      default:
        throw FormatException('Unsupported path command "$command"', data);
    }
  }

  return path;
}

bool _isCommand(String token) {
  final code = token.codeUnitAt(0);
  // Every command letter, and nothing a number can start with. `e` never
  // reaches here as a token of its own — the number pattern swallows exponents
  // whole — so a bare letter is always a command.
  return token.length == 1 &&
      ((code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A));
}

/// One command letter, or one number. Numbers are matched without requiring a
/// separator in front of them, which is what lets `619.66.37` read as two
/// numbers the way the SVG grammar says it must.
final RegExp _svgToken = RegExp(
  r'[A-Za-z]|[-+]?(?:\d*\.\d+|\d+)(?:[eE][-+]?\d+)?',
);
