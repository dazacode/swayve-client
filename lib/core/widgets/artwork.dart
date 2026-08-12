import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';

/// Album artwork with a tasteful generated fallback.
///
/// Artwork is stored on disk by the artwork cache, so this widget takes a path
/// rather than bytes; that keeps large images out of the widget tree and lets
/// Flutter's image cache do the work. When there is no artwork we draw a
/// deterministic gradient derived from [seed] instead of a broken image.
class Artwork extends StatelessWidget {
  const Artwork({
    required this.size,
    this.path,
    this.seed = '',
    this.radius,
    this.heroTag,
    super.key,
  });

  final double size;
  final String? path;
  final String seed;
  final BorderRadius? radius;
  final Object? heroTag;

  BorderRadius get _radius =>
      radius ??
      BorderRadius.circular(
        size <= 56 ? AppRadius.sm : (size <= 200 ? AppRadius.md : AppRadius.lg),
      );

  @override
  Widget build(BuildContext context) {
    final devicePixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    Widget image;

    final p = path;
    if (p != null && p.isNotEmpty) {
      image = Image.file(
        File(p),
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        cacheWidth: (size * devicePixelRatio).round(),
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _ArtworkPlaceholder(size: size, seed: seed),
      );
    } else {
      image = _ArtworkPlaceholder(size: size, seed: seed);
    }

    Widget result = ClipRRect(
      borderRadius: _radius,
      child: SizedBox(width: size, height: size, child: image),
    );

    if (heroTag != null) {
      result = Hero(tag: heroTag!, child: result);
    }
    return result;
  }
}

class _ArtworkPlaceholder extends StatelessWidget {
  const _ArtworkPlaceholder({required this.size, required this.seed});

  final double size;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final colors = artworkPlaceholderColors(seed);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.music_note_rounded,
        size: math.max(14, size * 0.32),
        color: Colors.white.withValues(alpha: 0.22),
      ),
    );
  }
}

/// Deterministic two-stop gradient for a given seed string.
///
/// Kept desaturated so generated covers sit quietly next to real artwork.
List<Color> artworkPlaceholderColors(String seed) {
  if (seed.isEmpty) return AppColors.placeholderStops;

  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7FFFFFFF;
  }
  final hue = (hash % 360).toDouble();
  final base = HSLColor.fromAHSL(1, hue, 0.24, 0.26).toColor();
  final tint = HSLColor.fromAHSL(1, (hue + 28) % 360, 0.20, 0.14).toColor();
  return [base, tint];
}

/// The dominant-ish colour for a seed, used to tint detail-page headers.
Color artworkSeedColor(String seed) => artworkPlaceholderColors(seed).first;
