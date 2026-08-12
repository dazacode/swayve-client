import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../services/artwork_palette.dart';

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
      // A soft diagonal highlight across the upper corner. Printed sleeves
      // catch the light somewhere; a flat two-stop ramp is the one thing that
      // gives a generated cover away at a glance.
      foregroundDecoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [
            Colors.white.withValues(alpha: 0.10),
            Colors.white.withValues(alpha: 0.02),
            Colors.transparent,
          ],
          stops: const [0, 0.35, 0.7],
        ),
      ),
      child: Icon(
        Icons.music_note_rounded,
        size: math.max(14, size * 0.32),
        color: Colors.white.withValues(alpha: 0.30),
      ),
    );
  }
}

/// Deterministic two-stop gradient for a given seed string.
///
/// Kept desaturated so generated covers sit quietly next to real artwork.
List<Color> artworkPlaceholderColors(String seed) =>
    ArtworkPalette.placeholderColors(seed);

/// The generated colour for a seed, used where no cover image exists.
///
/// Screens showing real artwork should prefer `AmbientBackdrop`, which reads
/// the colour out of the image itself.
Color artworkSeedColor(String seed) => ArtworkPalette.seedColor(seed);
