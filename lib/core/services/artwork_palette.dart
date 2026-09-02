import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Derives the ambient colour a screen should wash itself in from the cover
/// art it is showing.
///
/// Streaming apps tint the Now Playing screen with the record's own colour, and
/// that is the one place this library can borrow the idea honestly: the artwork
/// is already on disk, extracted from the file's tags. Without this the tint
/// comes from a hash of the album name, which looks deliberate but has nothing
/// to do with the picture above it.
///
/// The image is decoded at 32×32 — small enough that the whole thing costs less
/// than a frame, large enough to survive a busy cover — and the result is
/// cached per path, because artwork never changes underneath us.
abstract final class ArtworkPalette {
  static final Map<String, Color> _cache = <String, Color>{};
  static final Map<String, Future<Color>> _inFlight = <String, Future<Color>>{};

  /// The colour for [path] if it has already been computed.
  ///
  /// Lets a widget paint the right tint on its very first frame when the user
  /// returns to a screen, instead of fading in from the fallback again.
  static Color? cached(String? path) => path == null ? null : _cache[path];

  /// Drops the memoised tint for [path].
  ///
  /// Needed because the cache deliberately remembers *failures* too — a cover
  /// that could not be read stores its fallback so a screen does not re-decode
  /// a broken file on every rebuild. That is right while the file stays
  /// broken, and wrong the moment `ArtworkRecovery` replaces it: without this,
  /// a re-downloaded cover would draw correctly while the page around it kept
  /// the colour of the picture that was missing.
  static void forget(String? path) {
    if (path == null) return;
    _cache.remove(path);
  }

  /// Resolves the tint for [path], falling back to [seed]'s generated colour
  /// when there is no artwork or it can't be read.
  static Future<Color> resolve(String? path, {String seed = ''}) {
    final fallback = seedColor(seed);
    if (path == null || path.isEmpty) return Future<Color>.value(fallback);

    final hit = _cache[path];
    if (hit != null) return Future<Color>.value(hit);

    return _inFlight.putIfAbsent(path, () async {
      try {
        final color = await _dominantColorOf(path) ?? fallback;
        _cache[path] = color;
        return color;
      } catch (_) {
        // A missing or corrupt image must never take a screen down with it.
        _cache[path] = fallback;
        return fallback;
      } finally {
        _inFlight.remove(path);
      }
    });
  }

  /// Deterministic two-stop gradient for artwork that has no image at all.
  ///
  /// Saturated on purpose. A generated cover is the only thing on the screen
  /// standing in for a record sleeve, and a desaturated one reads as a loading
  /// state that never finishes. The two stops are a hue apart as well as a
  /// brightness apart, which is what makes it look like a designed sleeve
  /// rather than a grey box someone forgot to fill in.
  static List<Color> placeholderColors(String seed) {
    if (seed.isEmpty) return _placeholderStops;

    var hash = 0;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7FFFFFFF;
    }
    final hue = (hash % 360).toDouble();
    return [
      HSLColor.fromAHSL(1, hue, 0.52, 0.44).toColor(),
      HSLColor.fromAHSL(1, (hue + 26) % 360, 0.46, 0.26).toColor(),
    ];
  }

  static Color seedColor(String seed) => placeholderColors(seed).first;

  static const _placeholderStops = <Color>[
    Color(0xFF2A2A38),
    Color(0xFF17171F),
  ];
}

/// Decoding happens on the engine's own worker threads and the histogram walks
/// 1024 pixels, so this stays on the root isolate — `dart:ui` image decoding
/// isn't available in a `compute` isolate, and there is nothing here worth
/// paying for one.
Future<Color?> _dominantColorOf(String path) async {
  final file = File(path);
  if (!file.existsSync()) return null;

  final bytes = await file.readAsBytes();
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: _sampleSize,
    targetHeight: _sampleSize,
  );
  try {
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      return _pickTint(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

const _sampleSize = 32;

/// Buckets the sampled pixels by hue and returns the most *present* colour —
/// frequency weighted by how colourful and how mid-toned each pixel is.
///
/// A plain average would return mud for any cover with more than one colour in
/// it, and the single most frequent pixel is usually the black or white of a
/// border. Weighting by saturation finds the colour a person would name if you
/// asked them what colour the sleeve is.
Color? _pickTint(Uint8List rgba) {
  const buckets = 24; // 15° of hue each.
  final weights = List<double>.filled(buckets, 0);
  final sines = List<double>.filled(buckets, 0);
  final cosines = List<double>.filled(buckets, 0);
  final saturations = List<double>.filled(buckets, 0);

  // Fallback accumulator, for covers that are genuinely greyscale.
  var greyWeight = 0.0;
  var greyLightness = 0.0;

  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final alpha = rgba[i + 3];
    if (alpha < 128) continue;

    final hsl = HSLColor.fromColor(
      Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]),
    );

    // Near-black and blown-out pixels say nothing about the record's colour.
    if (hsl.lightness < 0.08 || hsl.lightness > 0.94) continue;

    // Mid-tones carry the identity; the extremes are shadow and highlight.
    final tonality = 1 - (hsl.lightness - 0.5).abs() * 1.6;
    if (tonality <= 0) continue;

    if (hsl.saturation < 0.12) {
      greyWeight += tonality;
      greyLightness += hsl.lightness * tonality;
      continue;
    }

    final weight = hsl.saturation * tonality;
    final bucket = ((hsl.hue / 360) * buckets).floor().clamp(0, buckets - 1);
    final radians = hsl.hue * math.pi / 180;

    weights[bucket] += weight;
    sines[bucket] += math.sin(radians) * weight;
    cosines[bucket] += math.cos(radians) * weight;
    saturations[bucket] += hsl.saturation * weight;
  }

  var best = -1;
  var bestWeight = 0.0;
  var chromaticWeight = 0.0;
  for (var i = 0; i < buckets; i++) {
    chromaticWeight += weights[i];
    if (weights[i] > bestWeight) {
      bestWeight = weights[i];
      best = i;
    }
  }

  // Is this record actually coloured, or is it a black-and-white sleeve with
  // something small and bright on it?
  //
  // This used to ask whether there was *any* chromatic weight at all, which is
  // a question almost every real cover answers yes to. One saturated logo, one
  // red parental-advisory sticker, one coloured barcode — a handful of pixels
  // out of a thousand — and the whole interface took that hue: the page, the
  // accent, the mini player, the sidebar. A monochrome record would come out
  // orange because of the sticker in the corner.
  //
  // Proportion is the honest test. Below an eighth of the tonal weight the
  // colour is an incident on the sleeve rather than the sleeve's colour, and
  // the record is treated as the greyscale thing a person would call it.
  const monochromeShare = 0.12;
  final tonalWeight = chromaticWeight + greyWeight;
  final monochrome =
      tonalWeight <= 0 || chromaticWeight / tonalWeight < monochromeShare;

  if (best == -1 || monochrome) {
    if (greyWeight <= 0) return null;
    // A monochrome sleeve gets a neutral wash rather than an invented hue.
    final lightness = (greyLightness / greyWeight).clamp(0.18, 0.42);
    return HSLColor.fromAHSL(1, 240, 0.05, lightness.toDouble()).toColor();
  }

  // Circular mean, so hues either side of red don't average to cyan.
  var hue = math.atan2(sines[best], cosines[best]) * 180 / math.pi;
  if (hue < 0) hue += 360;

  // Clamped into a band that reads as a deliberate tint on a near-black
  // canvas: saturated enough to be the record's colour, dark enough that white
  // text keeps its contrast.
  final saturation = (saturations[best] / bestWeight).clamp(0.28, 0.62);
  return HSLColor.fromAHSL(1, hue, saturation.toDouble(), 0.30).toColor();
}
