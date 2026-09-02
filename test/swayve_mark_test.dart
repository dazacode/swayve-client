import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/design/brand/swayve_mark.dart';

/// Guards on the mark the splash draws.
///
/// [SwayveMark] holds a copy of the path data in `assets/brand`, because the
/// splash has to animate the bars independently and cannot do that with a
/// rendered SVG. A copy is only acceptable while something notices when it stops
/// being a copy, and that is the first test here.
///
/// The rest defend the numbers the animation is laid out against. The bars
/// start hidden behind the S and slide out to fixed positions, and every one of
/// those positions is a constant read off the artboard — so a constant that
/// disagrees with the geometry it describes is a bar that starts visible, or
/// one that stops short of where it belongs, and neither is the sort of thing a
/// test suite should leave to somebody's eye on a 1.6-second animation.
void main() {
  /// Every `d` attribute in an SVG, in document order. Deliberately naive —
  /// these are two files this repository controls, not the general case — but
  /// anchored on whitespace so that `id="t"` and `aria-labelledby="t"` are not
  /// mistaken for path data.
  List<String> pathsIn(String file) {
    final source = File(file).readAsStringSync();
    return RegExp(
      r'(?:^|\s)d="([^"]*)"',
      multiLine: true,
    ).allMatches(source).map((match) => match[1]!).toList();
  }

  group('the embedded copy matches the brand files', () {
    test('the S is the S', () {
      expect(pathsIn('assets/brand/swayve-glyph.svg'), [SwayveMark.glyphData]);
    });

    test('the four bars are the four bars, reordered left to right', () {
      final wave = pathsIn('assets/brand/swayve-wave.svg');
      expect(wave, hasLength(4));
      // The file's own order is 1st, 4th, 3rd, 2nd. If a redraw ever changes
      // that, this is where it should be noticed rather than in a stagger that
      // suddenly deals the bars out in the wrong sequence.
      expect(SwayveMark.barData, [wave[0], wave[3], wave[2], wave[1]]);
    });

    test('the logo is the S and the bars together', () {
      // Not used by the splash, and checked anyway: it is the file a designer
      // opens, and the day it disagrees with its own two halves is the day the
      // splash starts drawing something nobody has approved.
      expect(pathsIn('assets/logo.svg'), [
        SwayveMark.glyphData,
        ...[
          SwayveMark.barData[0],
          SwayveMark.barData[3],
          SwayveMark.barData[2],
          SwayveMark.barData[1],
        ],
      ]);
    });
  });

  /// The bounds of what is actually drawn.
  ///
  /// Not `Path.getBounds()`, which reports the hull of the *control points* and
  /// so answers -73 for a letterform whose leftmost ink is at zero. The
  /// constants under test describe where the mark appears on screen, so the
  /// test has to measure the curve rather than the scaffolding that shapes it.
  Rect tightBounds(Path path) {
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final metric in path.computeMetrics()) {
      for (var distance = 0.0; distance <= metric.length; distance += 0.5) {
        final point = metric.getTangentForOffset(distance)!.position;
        left = math.min(left, point.dx);
        right = math.max(right, point.dx);
        top = math.min(top, point.dy);
        bottom = math.max(bottom, point.dy);
      }
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  group(
    'the parsed geometry matches the constants the splash lays out with',
    () {
      test('the S ends where glyphRight says it does', () {
        final bounds = tightBounds(SwayveMark.glyph);
        expect(bounds.left, closeTo(0, 1));
        expect(bounds.right, closeTo(SwayveMark.glyphRight, 1));
        // Within the artboard, top and bottom.
        expect(bounds.top, greaterThanOrEqualTo(0));
        expect(bounds.bottom, lessThanOrEqualTo(SwayveMark.viewBox.height));
      });

      test('each bar rests where barLeft and barWidth say it does', () {
        expect(SwayveMark.bars, hasLength(SwayveMark.barLeft.length));
        for (var i = 0; i < SwayveMark.bars.length; i++) {
          final bounds = tightBounds(SwayveMark.bars[i]);
          expect(
            bounds.left,
            closeTo(SwayveMark.barLeft[i], 1),
            reason: 'bar $i',
          );
          expect(
            bounds.width,
            closeTo(SwayveMark.barWidth[i], 1),
            reason: 'bar $i',
          );
        }
      });

      test('the bars are ordered left to right', () {
        final lefts = [
          for (final path in SwayveMark.bars) tightBounds(path).left,
        ];
        expect(lefts, orderedEquals([...lefts]..sort()));
      });

      test('every bar starts clear of the S', () {
        // The animation's premise: a bar begins with its right edge on the S's,
        // which is only hidden if the bar is genuinely to the right of the
        // letterform when it comes to rest.
        for (final left in SwayveMark.barLeft) {
          expect(left, greaterThan(SwayveMark.glyphRight));
        }
      });
    },
  );

  group('the parser', () {
    test('reads a run of numbers with no separators', () {
      // `619.66.37` is two numbers, and the bar that contains it is the only
      // reason this parser needs to know that.
      final path = parseSvgPath('M0 0C619.66.37 631.04-.3 639.48.08Z');
      expect(path.getBounds().right, closeTo(639.48, 0.01));
    });

    test('treats a second coordinate pair after a move as a line', () {
      final path = parseSvgPath('M0 0 10 0 10 10Z');
      expect(path.getBounds(), const Rect.fromLTRB(0, 0, 10, 10));
    });

    test('refuses a command it cannot draw rather than skipping it', () {
      // An arc silently dropped would be a redrawn logo rendering as a
      // quietly wrong shape, which is exactly the failure this parser is small
      // enough to have and must therefore be loud about.
      expect(
        () => parseSvgPath('M0 0A10 10 0 0 1 20 20Z'),
        throwsFormatException,
      );
    });

    test('refuses data that starts with a number', () {
      expect(() => parseSvgPath('10 10 20 20'), throwsFormatException);
    });
  });
}
