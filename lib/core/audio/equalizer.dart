/// The equaliser, designed entirely in Dart.
///
/// Every platform runs the *same* filters because the coefficients are computed
/// here, once, and handed down to whatever native effect the OS provides. The
/// native side is deliberately stupid: it multiplies and adds. Nothing about
/// the sound of this app depends on which equaliser Apple or Microsoft happens
/// to ship, so iPhone and PC cannot drift apart.
///
/// The maths is the Audio EQ Cookbook (Robert Bristow-Johnson), which is what
/// every serious equaliser uses — including Apple's `AVAudioUnitEQ`.
library;

import 'dart:math' as math;

/// Centre frequencies, in hertz. The ISO ten-band set that people recognise
/// from every hi-fi they've ever touched.
const List<double> kEqFrequencies = [
  32,
  64,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// Number of bands in a curve. Kept as a constant so a mismatched list from
/// storage or the wire can be spotted rather than silently half-applied.
const int kEqBandCount = 10;

/// How far a band may be pushed, in decibels.
///
/// ±12 dB is the range hardware equalisers use. Beyond that a band stops
/// sounding like tone control and starts sounding broken, and the headroom
/// needed to avoid clipping eats more than the boost gains you.
const double kEqMaxGainDb = 12;

/// The lowest preamp the auto-headroom rule will apply.
const double kEqMinPreampDb = -12;

/// What shape a band imposes on the signal.
enum BandType {
  /// Everything below the corner is lifted or cut together. Used for the
  /// bottom band so bass boost moves the whole low end rather than carving a
  /// bump at 32 Hz that most earbuds can't reproduce anyway.
  lowShelf,

  /// A bell centred on the band's frequency.
  peaking,

  /// Everything above the corner. The top band, for the same reason as the
  /// bottom one: "more treble" means all of it, not a spike at 16 kHz.
  highShelf,
}

/// The shape used at each band position.
BandType bandTypeAt(int index) => switch (index) {
      0 => BandType.lowShelf,
      const (kEqBandCount - 1) => BandType.highShelf,
      _ => BandType.peaking,
    };

/// Q for the bell bands.
///
/// The ten centres are one octave apart, and Q ≈ 1.41 makes each bell about an
/// octave wide at its half-gain points. Neighbouring bands then meet without
/// either overlapping into a boomy pile-up or leaving a dip between them, so
/// dragging several sliders into a smooth line gives a smooth response.
const double kEqPeakingQ = 1.41;

/// Shelf slope. 0.9 is just below the value at which a shelf starts to ring.
const double kEqShelfSlope = 0.9;

/// Rounds a decibel value to the two decimal places [EqCurve.encode] keeps.
double _roundToStoredPrecision(double db) => (db * 100).roundToDouble() / 100;

/// One second-order section, with its coefficients already normalised by a0.
///
/// This is exactly what gets sent to the native side: five numbers per band,
/// ready for a direct-form II transposed loop with no maths left to do.
class Biquad {
  const Biquad({
    required this.b0,
    required this.b1,
    required this.b2,
    required this.a1,
    required this.a2,
  });

  /// The filter that changes nothing, used for bands sitting at 0 dB.
  static const Biquad identity =
      Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0);

  final double b0;
  final double b1;
  final double b2;
  final double a1;
  final double a2;

  /// True when this section passes the signal through untouched, so the native
  /// side can skip it entirely.
  bool get isIdentity =>
      b0 == 1 && b1 == 0 && b2 == 0 && a1 == 0 && a2 == 0;

  /// Gain applied at [frequency], as a linear multiplier.
  ///
  /// Evaluates the transfer function on the unit circle: substitute
  /// `z = e^(jw)` into `H(z) = (b0 + b1 z⁻¹ + b2 z⁻²) / (1 + a1 z⁻¹ + a2 z⁻²)`
  /// and take the magnitude. This is what draws the curve in the UI, so the
  /// line on screen is the response of the filters actually running, not a
  /// decorative spline through the slider positions.
  double magnitudeAt(double frequency, double sampleRate) {
    final w = 2 * math.pi * frequency / sampleRate;
    final cos1 = math.cos(-w);
    final sin1 = math.sin(-w);
    final cos2 = math.cos(-2 * w);
    final sin2 = math.sin(-2 * w);

    final numeratorReal = b0 + b1 * cos1 + b2 * cos2;
    final numeratorImaginary = b1 * sin1 + b2 * sin2;
    final denominatorReal = 1 + a1 * cos1 + a2 * cos2;
    final denominatorImaginary = a1 * sin1 + a2 * sin2;

    final numerator = math.sqrt(
      numeratorReal * numeratorReal + numeratorImaginary * numeratorImaginary,
    );
    final denominator = math.sqrt(
      denominatorReal * denominatorReal +
          denominatorImaginary * denominatorImaginary,
    );

    if (denominator == 0) return 1;
    return numerator / denominator;
  }

  List<double> toList() => [b0, b1, b2, a1, a2];

  @override
  String toString() => 'Biquad($b0, $b1, $b2, $a1, $a2)';
}

/// Designs one band's filter.
///
/// [sampleRate] matters: a filter is only correct for the rate it was designed
/// at, which is why the coefficients are rebuilt whenever the output switches
/// to a device running at a different rate.
Biquad designBand({
  required double frequency,
  required double gainDb,
  required double sampleRate,
  required BandType type,
  double q = kEqPeakingQ,
  double shelfSlope = kEqShelfSlope,
}) {
  // A band at unity does nothing; skip the arithmetic and let the native side
  // skip the filter.
  if (gainDb.abs() < 0.01) return Biquad.identity;

  // Above Nyquist there is nothing to filter. A 16 kHz shelf on a 22.05 kHz
  // file would otherwise design a filter with a corner it cannot represent.
  final nyquist = sampleRate / 2;
  if (frequency >= nyquist) return Biquad.identity;

  final a = math.pow(10, gainDb / 40).toDouble();
  final w0 = 2 * math.pi * frequency / sampleRate;
  final cosW0 = math.cos(w0);
  final sinW0 = math.sin(w0);

  switch (type) {
    case BandType.peaking:
      final alpha = sinW0 / (2 * q);
      final a0 = 1 + alpha / a;
      return Biquad(
        b0: (1 + alpha * a) / a0,
        b1: (-2 * cosW0) / a0,
        b2: (1 - alpha * a) / a0,
        a1: (-2 * cosW0) / a0,
        a2: (1 - alpha / a) / a0,
      );

    case BandType.lowShelf:
      final alpha =
          sinW0 / 2 * math.sqrt((a + 1 / a) * (1 / shelfSlope - 1) + 2);
      final twoSqrtAAlpha = 2 * math.sqrt(a) * alpha;
      final a0 = (a + 1) + (a - 1) * cosW0 + twoSqrtAAlpha;
      return Biquad(
        b0: a * ((a + 1) - (a - 1) * cosW0 + twoSqrtAAlpha) / a0,
        b1: 2 * a * ((a - 1) - (a + 1) * cosW0) / a0,
        b2: a * ((a + 1) - (a - 1) * cosW0 - twoSqrtAAlpha) / a0,
        a1: -2 * ((a - 1) + (a + 1) * cosW0) / a0,
        a2: ((a + 1) + (a - 1) * cosW0 - twoSqrtAAlpha) / a0,
      );

    case BandType.highShelf:
      final alpha =
          sinW0 / 2 * math.sqrt((a + 1 / a) * (1 / shelfSlope - 1) + 2);
      final twoSqrtAAlpha = 2 * math.sqrt(a) * alpha;
      final a0 = (a + 1) - (a - 1) * cosW0 + twoSqrtAAlpha;
      return Biquad(
        b0: a * ((a + 1) + (a - 1) * cosW0 + twoSqrtAAlpha) / a0,
        b1: -2 * a * ((a - 1) + (a + 1) * cosW0) / a0,
        b2: a * ((a + 1) + (a - 1) * cosW0 - twoSqrtAAlpha) / a0,
        a1: 2 * ((a - 1) - (a + 1) * cosW0) / a0,
        a2: ((a + 1) - (a - 1) * cosW0 - twoSqrtAAlpha) / a0,
      );
  }
}

/// A ten-band setting: what the sliders say, plus the preamp in front of them.
///
/// Immutable, comparable and cheap to store, so a profile per output device is
/// just a map of these.
class EqCurve {
  const EqCurve({required this.gainsDb, this.preampDb = 0});

  /// Every band at unity.
  static const EqCurve flat = EqCurve(
    gainsDb: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );

  /// One entry per band in [kEqFrequencies], in decibels.
  final List<double> gainsDb;

  /// Applied before the bands, in decibels. Almost always negative: boosting a
  /// band makes peaks louder, and without room in front of them the signal
  /// clips — which sounds far worse than the boost sounds good.
  final double preampDb;

  bool get isFlat => gainsDb.every((gain) => gain.abs() < 0.01);

  double gainAt(int index) =>
      index >= 0 && index < gainsDb.length ? gainsDb[index] : 0;

  EqCurve withGain(int index, double gainDb) {
    if (index < 0 || index >= gainsDb.length) return this;
    final updated = [...gainsDb];
    updated[index] = gainDb.clamp(-kEqMaxGainDb, kEqMaxGainDb).toDouble();
    return EqCurve(gainsDb: updated, preampDb: preampDb);
  }

  EqCurve withPreamp(double db) =>
      EqCurve(gainsDb: gainsDb, preampDb: db.clamp(kEqMinPreampDb, 0).toDouble());

  /// The preamp this curve needs so boosted material doesn't clip.
  ///
  /// Overlapping bands add up, so the honest worst case is the sum of every
  /// positive band rather than the largest one. That sum is pessimistic for
  /// real music — bands rarely peak together — so it's damped, which keeps a
  /// gentle two-band lift from costing an audible amount of level while a
  /// bass-heavy preset still gets the room it genuinely needs.
  double get suggestedPreampDb {
    final positiveSum = gainsDb.fold<double>(
      0,
      (total, gain) => total + (gain > 0 ? gain : 0),
    );
    if (positiveSum <= 0) return 0;
    final largest = gainsDb.fold<double>(0, math.max);
    // Never less than the tallest band, never the full pessimistic sum.
    final damped = math.max(largest, positiveSum * 0.6);
    // Quantised to the precision storage keeps, so a profile written to disk
    // reloads as exactly the curve that was saved rather than one a hair away
    // from it — otherwise "is this still the Signature preset?" starts
    // answering no after a restart.
    return _roundToStoredPrecision(-math.min(damped, -kEqMinPreampDb));
  }

  /// This curve with the headroom rule applied.
  EqCurve withAutoPreamp() =>
      EqCurve(gainsDb: gainsDb, preampDb: suggestedPreampDb);

  /// The filters for this curve at a given output rate.
  List<Biquad> design(double sampleRate) => [
        for (var i = 0; i < gainsDb.length && i < kEqFrequencies.length; i++)
          designBand(
            frequency: kEqFrequencies[i],
            gainDb: gainsDb[i],
            sampleRate: sampleRate,
            type: bandTypeAt(i),
          ),
      ];

  /// Total response at [frequency], in decibels — the curve drawn in settings.
  ///
  /// Includes the preamp, because what the listener hears is the whole chain.
  /// A "bass boost" that has been pulled down 6 dB to stay clean should look
  /// like what it is rather than like free loudness.
  double responseDbAt(double frequency, {double sampleRate = 48000}) {
    var linear = 1.0;
    for (final biquad in design(sampleRate)) {
      if (biquad.isIdentity) continue;
      linear *= biquad.magnitudeAt(frequency, sampleRate);
    }
    if (linear <= 0) return kEqMinPreampDb;
    return 20 * (math.log(linear) / math.ln10) + preampDb;
  }

  /// Serialised as `preamp:g1,g2,…` — one short string per profile, which keeps
  /// the settings table free of a JSON blob per output device.
  String encode() => [
        preampDb.toStringAsFixed(2),
        gainsDb.map((g) => g.toStringAsFixed(2)).join(','),
      ].join(':');

  /// Rebuilds a curve from [encode]. Anything malformed yields null so the
  /// caller can fall back to a preset rather than applying half a curve.
  static EqCurve? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length != 2) return null;

    final preamp = double.tryParse(parts[0]);
    if (preamp == null) return null;

    final gains = <double>[];
    for (final piece in parts[1].split(',')) {
      final value = double.tryParse(piece);
      if (value == null) return null;
      gains.add(value.clamp(-kEqMaxGainDb, kEqMaxGainDb).toDouble());
    }
    if (gains.length != kEqBandCount) return null;

    return EqCurve(
      gainsDb: gains,
      preampDb: preamp.clamp(kEqMinPreampDb, 0).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is! EqCurve) return false;
    if (other.preampDb != preampDb) return false;
    if (other.gainsDb.length != gainsDb.length) return false;
    for (var i = 0; i < gainsDb.length; i++) {
      if (other.gainsDb[i] != gainsDb[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(preampDb, Object.hashAll(gainsDb));

  @override
  String toString() => 'EqCurve(${encode()})';
}

/// A named starting point.
class EqPreset {
  const EqPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.curve,
  });

  final String id;
  final String name;

  /// Why you'd pick it, in the listener's terms rather than the engineer's.
  final String description;
  final EqCurve curve;
}

/// The presets offered in settings.
///
/// Deliberately gentle. Streaming apps ship presets that add 6–9 dB of bass
/// because it sells on a first listen; it also smears everything above it once
/// the driver starts working that hard. These are voiced to stay clean, and
/// every one of them carries the headroom it needs.
final List<EqPreset> kEqPresets = [
  EqPreset(
    id: 'flat',
    name: 'Flat',
    description: 'No processing at all. The file exactly as it was recorded.',
    curve: EqCurve.flat,
  ),
  EqPreset(
    id: 'signature',
    name: 'Signature',
    description: 'A touch of weight underneath and air on top. The default.',
    curve: const EqCurve(
      gainsDb: [2, 1.5, 0.5, 0, -0.5, 0, 0.5, 1, 1.5, 1.5],
    ).withAutoPreamp(),
  ),
  EqPreset(
    id: 'bass',
    name: 'Deep bass',
    description: 'Low end with real extension, without muddying the vocals.',
    curve: const EqCurve(
      gainsDb: [6, 5, 3, 1, 0, 0, 0, 0, 0.5, 1],
    ).withAutoPreamp(),
  ),
  EqPreset(
    id: 'vocal',
    name: 'Vocal',
    description: 'Brings the singer forward and clears space around them.',
    curve: const EqCurve(
      gainsDb: [-1, -1, -0.5, 0, 2, 3, 2.5, 1.5, 0.5, 0],
    ).withAutoPreamp(),
  ),
  EqPreset(
    id: 'clarity',
    name: 'Clarity',
    description: 'Tightens the bottom and opens the top. Good for busy mixes.',
    curve: const EqCurve(
      gainsDb: [-2, -1.5, -1, -0.5, 0, 0.5, 1.5, 2.5, 3, 2.5],
    ).withAutoPreamp(),
  ),
  EqPreset(
    id: 'late',
    name: 'Late night',
    description:
        'Quiet listening. Lifts the extremes your ears lose at low volume.',
    curve: const EqCurve(
      gainsDb: [4, 3, 1.5, 0, -1, -1, 0, 1.5, 3, 3.5],
    ).withAutoPreamp(),
  ),
];

/// The preset a curve corresponds to, or null when it has been hand-adjusted.
EqPreset? presetMatching(EqCurve curve) {
  for (final preset in kEqPresets) {
    if (preset.curve == curve) return preset;
  }
  return null;
}

EqPreset presetById(String? id) => kEqPresets.firstWhere(
      (preset) => preset.id == id,
      orElse: () => kEqPresets.first,
    );
