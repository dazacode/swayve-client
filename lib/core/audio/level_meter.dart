/// A crude spectrum, designed the same way the equaliser is.
///
/// The visualiser wants some sense of how loud the bass, mids and treble each
/// are right now, not a laboratory-grade spectrum analyser. Building a real FFT
/// would mean four independent native implementations — Swift, Kotlin, C++ for
/// Windows, C++ for Linux — with four independent chances to drift apart or to
/// be wrong on just one of them.
///
/// [equalizer.dart] already solved the harder version of this problem: filters
/// designed once, in Dart, from the Audio EQ Cookbook, sent down as flat
/// coefficient runs a native side only has to multiply and add. A band-pass
/// filter is the same cookbook, the same [Biquad] shape, the same
/// [Float64List] wire format — so this file designs a small bank of them
/// instead of inventing a second numerical primitive. The native side runs
/// them exactly like the equaliser's own bands, accumulates a running-mean-
/// square per band over each buffer, and reports that back. Nothing about
/// *what counts as bass* is decided natively, same rule as everywhere else in
/// this package.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'equalizer.dart';

/// Centre frequencies for the level bands, in hertz.
///
/// Five bands, each roughly two octaves apart, chosen to tile the audible
/// range for a coarse visual rather than to analyse it: a listener looking at
/// five reacting shapes cannot tell 900 Hz from 1100 Hz apart anyway, so there
/// is nothing to gain from the ten-band precision the equaliser needs for tone
/// control.
const List<double> kLevelBandFrequencies = [60, 250, 1000, 4000, 12000];

const int kLevelBandCount = 5;

/// Bandwidth of each section. Wide enough that five bands, two octaves apart,
/// overlap at their skirts rather than leaving silent gaps between them — a
/// bass note sitting exactly between two centres should still move both a
/// little rather than neither.
const double kLevelBandQ = 0.7;

/// One band-pass section, in the same normalised direct-form-II-transposed
/// shape [designBand] already produces — see the Audio EQ Cookbook's
/// "constant 0 dB peak gain" BPF.
Biquad _designBandPass({
  required double frequency,
  required double q,
  required double sampleRate,
}) {
  final nyquist = sampleRate / 2;
  if (sampleRate <= 0 || frequency <= 0 || frequency >= nyquist) {
    return Biquad.identity;
  }

  final w0 = 2 * math.pi * frequency / sampleRate;
  final cosW0 = math.cos(w0);
  final sinW0 = math.sin(w0);
  final alpha = sinW0 / (2 * q);

  final a0 = 1 + alpha;
  return Biquad(
    b0: alpha / a0,
    b1: 0,
    b2: -alpha / a0,
    a1: (-2 * cosW0) / a0,
    a2: (1 - alpha) / a0,
  );
}

/// The whole bank, designed for one sample rate — rebuilt whenever the output
/// route changes, exactly like [SoundChain.design].
List<Biquad> designLevelBands(double sampleRate) => [
      for (final frequency in kLevelBandFrequencies)
        _designBandPass(
          frequency: frequency,
          q: kLevelBandQ,
          sampleRate: sampleRate,
        ),
    ];

/// What crosses the seam so the native side can run the bank.
///
/// Deliberately smaller than [ChainProgram]: no gain, no crossfeed, no
/// limiter — this filter bank never touches the audio a listener hears, it
/// only watches it, so there is nothing here but the one thing that differs
/// from a fixed bank the native side could otherwise hard-code: the sample
/// rate the corner frequencies were designed for.
class LevelMeterProgram {
  const LevelMeterProgram({required this.sampleRate, required this.bands});

  final double sampleRate;
  final List<Biquad> bands;

  static LevelMeterProgram design(double sampleRate) => LevelMeterProgram(
        sampleRate: sampleRate,
        bands: designLevelBands(sampleRate),
      );

  Map<String, Object?> toMap() => {
        'sampleRate': sampleRate,
        'bandCount': bands.length,
        'coefficients': Float64List.fromList([
          for (final band in bands) ...band.toList(),
        ]),
      };
}

/// One reading from the native side: how loud things are right now.
///
/// Raw and un-smoothed — a native buffer's own root-mean-square, arriving
/// roughly thirty times a second. [LevelEnvelope] is what turns this into
/// motion a person would call "reacting to the music" rather than "flicker";
/// this class only carries the number across the channel.
class LevelReading {
  const LevelReading({required this.overall, required this.bands});

  /// Silence: what a fresh stream reads before anything has arrived.
  static const LevelReading silence = LevelReading(overall: 0, bands: []);

  /// Overall loudness for this buffer, roughly 0–1. Not a hard ceiling — a
  /// single hot buffer can read slightly over 1, which [LevelEnvelope] clamps
  /// on the way to the screen rather than this class lying about what the
  /// native side measured.
  final double overall;

  /// One reading per [kLevelBandFrequencies] entry, same units as [overall].
  /// Empty on a platform that reports levels but not bands, or before the
  /// first band-carrying event arrives.
  final List<double> bands;

  double bandAt(int index) =>
      index >= 0 && index < bands.length ? bands[index] : 0;

  static LevelReading? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final overall = (map['overall'] as num?)?.toDouble();
    if (overall == null) return null;
    final rawBands = map['bands'];
    final bands = rawBands is List
        ? [for (final value in rawBands) (value as num).toDouble()]
        : const <double>[];
    return LevelReading(overall: overall, bands: bands);
  }
}
