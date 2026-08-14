import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// WCAG relative luminance and contrast, in one place.
///
/// Three parts of the design system need to ask "can this be read on that?" —
/// [PosterPalette] choosing ink for a field, [AccentPalette] proving an accent
/// taken from a record is still legible on the canvas, and anything that
/// derives a colour from artwork later. The formula is not the kind of thing
/// that should exist in three slightly different copies.
///
/// Straight relative luminance rather than a lightness threshold, and the
/// difference is not academic: a saturated yellow sits at moderate HSL
/// lightness while being one of the brightest colours on a screen, and a
/// lightness test happily puts white on it.
double relativeLuminance(Color color) {
  double channel(double value) => value <= 0.03928
      ? value / 12.92
      : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

/// The contrast ratio between two colours, 1:1 to 21:1. Order doesn't matter.
double contrastRatio(Color a, Color b) {
  final la = relativeLuminance(a);
  final lb = relativeLuminance(b);
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}
