/// The whole signal chain, designed in Dart and run identically everywhere.
///
/// [equalizer.dart] designs one band. This file describes the entire path from
/// the decoder to the DAC — level, ten bands of equalisation, headphone
/// crossfeed and a safety limiter — and freezes it into a [ChainProgram]: a
/// list of numbers with no decisions left in it.
///
/// The rule this file exists to enforce: **nothing about the sound is decided
/// natively.** Every platform receives the same program and runs the same
/// arithmetic on it, in the same order, at 64-bit precision. That is what makes
/// "the PC and the phone sound the same" a fact rather than a hope, and it is
/// why the maths can be tested on a machine with no sound card in it.
///
/// The order of the stages is not arbitrary:
///
/// 1. **Level** — one multiply, combining the equaliser's headroom with any
///    trim. In front of everything, because a filter that clips its input has
///    already lost the argument.
/// 2. **Equaliser** — ten biquads per channel, cascaded.
/// 3. **Crossfeed** — after the equaliser, because it is a correction for
///    headphones rather than a tone control, and it should act on the sound the
///    listener actually chose.
/// 4. **Limiter** — last, where it can see the finished signal. It should never
///    engage; it exists so that the one time it would have clipped, it doesn't.
///
/// When every stage is at unity the program says so, and the native side hands
/// the buffer back untouched. That is the honest meaning of "bit perfect", and
/// it is checkable rather than claimed: [ChainProgram.isBypassed].
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'equalizer.dart';

/// How much of each channel the opposite ear hears.
///
/// Headphones put a hard wall between the two channels that no room has. A
/// recording mixed on speakers assumes both ears hear both channels, delayed
/// and shadowed by the head; without that, hard-panned material sits *inside*
/// the skull rather than in front of it, which is tiring over an album and is
/// the reason well-made early stereo records are unlistenable on earbuds.
///
/// Crossfeed puts the missing path back: a little of the left channel, low-pass
/// filtered and slightly late, added to the right, and the other way round.
enum Crossfeed {
  /// Nothing. Correct for speakers, and for anyone who prefers the wall.
  off,

  /// Barely there. Takes the edge off hard panning and leaves everything else.
  subtle,

  /// The default when a listener asks for it: about what a pair of speakers at
  /// thirty degrees would give.
  natural,

  /// For records that were mixed before anybody agreed what stereo was for.
  strong;

  /// Where the far ear stops hearing the near channel, in hertz.
  ///
  /// A real head shadows high frequencies and lets low ones bend around it, so
  /// the crossed path is low-passed rather than simply quiet.
  double get cutoffHz => switch (this) {
        Crossfeed.off => 0,
        Crossfeed.subtle => 750,
        Crossfeed.natural => 700,
        Crossfeed.strong => 650,
      };

  /// How far the crossed path sits below the direct one at low frequencies, in
  /// decibels. Smaller means more blend.
  double get separationDb => switch (this) {
        Crossfeed.off => 0,
        Crossfeed.subtle => 8,
        Crossfeed.natural => 4.5,
        Crossfeed.strong => 2.5,
      };

  /// Weight of the crossed path, derived from [separationDb].
  ///
  /// Solving `a / b = 10^(separation/20)` with `a + b = 1` — the normalisation
  /// that makes mono unity gain — leaves one unknown and this is it.
  double get crossWeight {
    if (this == Crossfeed.off) return 0;
    return 1 / (1 + math.pow(10, separationDb / 20).toDouble());
  }

  /// The level this much blend needs to give back. See
  /// [CrossfeedSection.headroomDb], which is where the reasoning lives.
  double get headroomDb {
    if (this == Crossfeed.off) return 0;
    return -20 * math.log(1 + 0.5 * crossWeight) / math.ln10;
  }

  String get label => switch (this) {
        Crossfeed.off => 'Off',
        Crossfeed.subtle => 'Subtle',
        Crossfeed.natural => 'Natural',
        Crossfeed.strong => 'Strong',
      };

  /// What it does, in the listener's terms.
  String get description => switch (this) {
        Crossfeed.off =>
          'Each channel goes to one ear only, the way headphones do by default.',
        Crossfeed.subtle =>
          'A trace of each channel in the other ear. Softens hard panning '
              'without moving anything else.',
        Crossfeed.natural =>
          'What a pair of speakers in front of you would give both ears. '
              'Pulls the music out of the middle of your head.',
        Crossfeed.strong =>
          'A wide blend, for records mixed with the drums in one ear and the '
              'guitar in the other.',
      };

  static Crossfeed byName(String? name) => Crossfeed.values.firstWhere(
        (value) => value.name == name,
        orElse: () => Crossfeed.off,
      );
}

/// The crossfeed filter, designed for one sample rate.
///
/// Structurally the shape Bauer's crossfeed made standard, derived here so the
/// numbers can be checked:
///
/// ```text
/// out_L = direct·L + cross·lowpass(R)
/// out_R = direct·R + cross·lowpass(L)
/// ```
///
/// where `direct = a + b·(1 − lowpass)` and `cross = b·lowpass`. Because the
/// high-passed direct path and the low-passed crossed path are exact
/// complements, a mono signal comes out as `(a + b)·x` at *every* frequency —
/// the response is provably flat, not flat-ish, which is what stops crossfeed
/// from being a tone control with a story attached. `a + b` is normalised to 1,
/// so mono is also unity gain.
///
/// Written out with `a + b = 1`, the whole thing collapses to one line per
/// channel, and that is what every native runner implements:
///
/// ```text
/// out_L = L + b·(lowpass(R) − lowpass(L))
/// out_R = R + b·(lowpass(L) − lowpass(R))
/// ```
///
/// Two one-pole filters and two multiply-adds. The flat mono response stops
/// being an argument about filter design and becomes visible: when the channels
/// are identical the correction term is zero, sample for sample.
///
/// There is no delay line. A real head delays the far ear by roughly a quarter
/// of a millisecond, and a one-pole lowpass at 700 Hz already lags by
/// `1 / (2π·700)` = 227 µs at low frequencies. Using the filter's own group
/// delay gives the cue for free and, unlike an explicit delay, cannot comb the
/// mono sum.
class CrossfeedSection {
  const CrossfeedSection({
    required this.pole,
    required this.direct,
    required this.cross,
  });

  /// Pass-through: no blend at all.
  static const CrossfeedSection none =
      CrossfeedSection(pole: 0, direct: 1, cross: 0);

  /// The lowpass recursion coefficient, `exp(-2π·fc/fs)`.
  final double pole;

  /// Weight of the channel's own high-passed signal.
  final double direct;

  /// Weight of the opposite channel's low-passed signal.
  final double cross;

  bool get isIdentity => cross == 0;

  /// Gain applied to a *mono* signal, which is 1 by construction.
  double get monoGain => direct + cross;

  /// The room this section needs in front of it, in decibels.
  ///
  /// The correction term is `b·(lowpass(other) − lowpass(this))`, so the
  /// theoretical worst case is two channels of full-scale bass exactly out of
  /// phase, which would add `2b` and want nearly 5 dB of headroom.
  ///
  /// That case is not music. Low frequencies are very nearly always centred —
  /// a mixing engineer who puts the bass out of phase has made a record that
  /// disappears on any mono system, and knows it. Anti-phase bass at full scale
  /// is a fault rather than a style, so a quarter of the theoretical worst case
  /// is taken here and the limiter is left to deal with the fault. Paying the
  /// full five decibels to insure against a broken master would cost every
  /// well-made one an audible amount of level.
  double get headroomDb {
    if (isIdentity) return 0;
    return -20 * math.log(1 + 0.5 * cross) / math.ln10;
  }

  List<double> toList() => [pole, direct, cross];

  static CrossfeedSection design(Crossfeed level, double sampleRate) {
    if (level == Crossfeed.off || sampleRate <= 0) return none;
    final b = level.crossWeight;
    return CrossfeedSection(
      pole: math.exp(-2 * math.pi * level.cutoffHz / sampleRate),
      direct: 1 - b,
      cross: b,
    );
  }

  /// Gain applied to a signal present in one channel only, in decibels — the
  /// near ear's share of a hard-panned instrument at [frequency].
  double directDbAt(double frequency, double sampleRate) {
    if (isIdentity) return 0;
    final lowpass = _lowpassMagnitude(frequency, sampleRate);
    final linear = direct + cross * (1 - lowpass);
    return 20 * math.log(linear.abs()) / math.ln10;
  }

  /// The same instrument's share reaching the *far* ear, in decibels relative
  /// to the near one. This is the number crossfeed exists to change: 0 dB would
  /// be mono, and −∞ is what headphones do without it.
  double crossDbAt(double frequency, double sampleRate) {
    if (isIdentity) return double.negativeInfinity;
    final lowpass = _lowpassMagnitude(frequency, sampleRate);
    final crossed = cross * lowpass;
    final near = direct + cross * (1 - lowpass);
    if (crossed <= 0 || near <= 0) return double.negativeInfinity;
    return 20 * math.log(crossed / near) / math.ln10;
  }

  /// Magnitude of `(1 − pole) / (1 − pole·z⁻¹)` on the unit circle.
  double _lowpassMagnitude(double frequency, double sampleRate) {
    final w = 2 * math.pi * frequency / sampleRate;
    final real = 1 - pole * math.cos(w);
    final imaginary = pole * math.sin(w);
    return (1 - pole) / math.sqrt(real * real + imaginary * imaginary);
  }
}

/// The last thing between the music and the hardware.
///
/// Everything upstream is arranged so this never has to act: the equaliser
/// takes its own headroom, and a curve that only cuts cannot overshoot. It is
/// here for the case those precautions miss — a master already mixed to the top
/// of the scale, plus a band lifted by a listener who liked the sound of it.
///
/// Feed-forward, instantaneous attack, exponential release. No lookahead, which
/// means no added latency and no chance of a peak slipping past: the gain
/// needed to hold this sample under the ceiling is applied to *this* sample.
/// The release is what keeps it inaudible — without it, a single loud transient
/// would duck the following half-second in one step and you would hear the
/// limiter breathing.
class LimiterSection {
  const LimiterSection({required this.ceiling, required this.releaseCoeff});

  static const LimiterSection none =
      LimiterSection(ceiling: 1, releaseCoeff: 0);

  /// Highest sample magnitude allowed out, as a linear value.
  final double ceiling;

  /// Per-sample recovery coefficient. Gain returns to unity as
  /// `g += (1 − g)·(1 − releaseCoeff)`.
  final double releaseCoeff;

  /// The ceiling alone decides this, and the release is deliberately not part
  /// of it: a recovery time with nothing to recover from does nothing at all.
  /// Every native runner tests exactly `ceiling < 1`, and the predicate that
  /// decides whether a stage runs must be the same sentence in all four places
  /// or the four places are not running the same chain.
  bool get isIdentity => ceiling >= 1;

  List<double> toList() => [ceiling, releaseCoeff];

  /// −0.3 dBFS, not 0. A converter's reconstruction filter can swing above the
  /// highest sample it was given, so a signal that touches full scale digitally
  /// can still clip in the analogue domain on the way out.
  static const double defaultCeilingDb = -0.3;

  /// 120 ms. Long enough that the recovery sits below the ear's ability to
  /// follow a level change, short enough that a quiet passage after a loud one
  /// is not left ducked.
  static const double defaultReleaseMs = 120;

  static LimiterSection design(double sampleRate) {
    if (sampleRate <= 0) return none;
    return LimiterSection(
      ceiling: math.pow(10, defaultCeilingDb / 20).toDouble(),
      releaseCoeff: math.exp(-1000 / (defaultReleaseMs * sampleRate)),
    );
  }
}

/// Everything the listener has chosen about how the music is shaped.
///
/// Immutable and cheap, so one of these per output device is just a map. The
/// tuner writes one; settings edits one; the controller stores one per output.
class SoundChain {
  const SoundChain({
    this.curve = EqCurve.flat,
    this.crossfeed = Crossfeed.off,
    this.trimDb = 0,
    this.limiter = true,
  });

  /// Nothing touching the signal at all.
  static const SoundChain flat = SoundChain();

  /// The ten bands and the headroom in front of them.
  final EqCurve curve;

  /// How much of each channel the other ear hears.
  final Crossfeed crossfeed;

  /// A level trim on top of the equaliser's own headroom, in decibels.
  ///
  /// Separate from [EqCurve.preampDb] because they answer different questions:
  /// the preamp is arithmetic — the room a boosted band needs — while this is
  /// taste, or matching one output's loudness to another's. Keeping them apart
  /// means re-deriving the headroom cannot quietly discard a level someone set.
  final double trimDb;

  /// Whether the safety limiter is in circuit.
  ///
  /// Offered as a switch because a listener chasing a bit-perfect path has a
  /// legitimate reason to want *nothing* in the way, and the honest answer to
  /// "is anything touching my samples?" has to be able to be no.
  final bool limiter;

  /// Every decibel given back before the filters, and why.
  ///
  /// Two stages ask for room — a boosted band, and a crossfeed blend — and they
  /// stack, so the settings screen shows this one number rather than making
  /// somebody add up two.
  double get headroomDb => curve.preampDb + crossfeed.headroomDb;

  /// The single multiply that opens the chain: headroom plus taste.
  double get levelDb => headroomDb + trimDb;

  /// True when no stage would change a single sample.
  bool get isTransparent =>
      curve.isFlat &&
      levelDb.abs() < 1e-9 &&
      crossfeed == Crossfeed.off;

  SoundChain copyWith({
    EqCurve? curve,
    Crossfeed? crossfeed,
    double? trimDb,
    bool? limiter,
  }) =>
      SoundChain(
        curve: curve ?? this.curve,
        crossfeed: crossfeed ?? this.crossfeed,
        trimDb: trimDb ?? this.trimDb,
        limiter: limiter ?? this.limiter,
      );

  /// Freezes this chain into the numbers a native runner executes.
  ChainProgram design(double sampleRate) => ChainProgram(
        sampleRate: sampleRate,
        gain: math.pow(10, levelDb / 20).toDouble(),
        bands: curve.design(sampleRate),
        crossfeed: CrossfeedSection.design(crossfeed, sampleRate),
        // A limiter in front of a chain that cannot raise the level has nothing
        // to do but add a stage, so it is dropped rather than run at unity.
        limiter: limiter && !isTransparent
            ? LimiterSection.design(sampleRate)
            : LimiterSection.none,
      );

  /// Serialised as `curve|crossfeed|trim|limiter`, one short string per output
  /// device — the same reasoning as [EqCurve.encode].
  String encode() => [
        curve.encode(),
        crossfeed.name,
        trimDb.toStringAsFixed(2),
        limiter ? '1' : '0',
      ].join('|');

  /// Rebuilds a chain from [encode].
  ///
  /// Also accepts a bare [EqCurve.encode] string, which is what settings
  /// written before the chain existed contain. A stored preference is not worth
  /// throwing away over a format change.
  static SoundChain? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;

    final parts = raw.split('|');
    final curve = EqCurve.decode(parts.first);
    if (curve == null) return null;
    if (parts.length == 1) return SoundChain(curve: curve);
    if (parts.length != 4) return null;

    final trim = double.tryParse(parts[2]);
    if (trim == null) return null;

    return SoundChain(
      curve: curve,
      crossfeed: Crossfeed.byName(parts[1]),
      trimDb: trim.clamp(-12.0, 6.0),
      limiter: parts[3] == '1',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SoundChain &&
      other.curve == curve &&
      other.crossfeed == crossfeed &&
      other.trimDb == trimDb &&
      other.limiter == limiter;

  @override
  int get hashCode => Object.hash(curve, crossfeed, trimDb, limiter);

  @override
  String toString() => 'SoundChain(${encode()})';
}

/// A [SoundChain] with every coefficient worked out, ready to cross the seam.
///
/// This is the whole payload the native side receives. It contains no names, no
/// enums and no preferences — only numbers and the order to apply them in.
class ChainProgram {
  const ChainProgram({
    required this.sampleRate,
    required this.gain,
    required this.bands,
    required this.crossfeed,
    required this.limiter,
  });

  /// The rate these coefficients are correct for. A program run at any other
  /// rate has its corner frequencies in the wrong place, which is why the
  /// controller redesigns whenever the output moves.
  final double sampleRate;

  /// Level in front of the filters, linear.
  final double gain;

  /// Ten sections, applied to every channel independently.
  final List<Biquad> bands;

  final CrossfeedSection crossfeed;
  final LimiterSection limiter;

  /// True when running this program is indistinguishable from not running it.
  ///
  /// The native side checks this and returns the buffer untouched, so a
  /// listener who wants nothing in the path gets exactly that — not a chain of
  /// multiplications by one, which is nearly the same thing and not the same
  /// claim.
  bool get isBypassed =>
      (gain - 1).abs() < 1e-9 &&
      bands.every((band) => band.isIdentity) &&
      crossfeed.isIdentity &&
      limiter.isIdentity;

  /// How many sections are actually doing something, for the settings screen.
  int get activeBandCount => bands.where((band) => !band.isIdentity).length;

  /// The wire form.
  ///
  /// Flat runs of doubles rather than a map per section: this crosses the
  /// channel on every route change, and the shape a native runner wants is an
  /// array it can walk, not a dictionary it has to unpack.
  ///
  /// [Float64List] specifically. The standard codec sends one of those as a
  /// single block of bytes that C++ receives as a `std::vector<double>` and
  /// Kotlin as a `DoubleArray`; a plain `List<double>` becomes a boxed value
  /// per element, on the platform thread, several times a minute.
  Map<String, Object?> toMap() => {
        'sampleRate': sampleRate,
        'bypass': isBypassed,
        'gain': gain,
        'coefficients': Float64List.fromList([
          for (final band in bands) ...band.toList(),
        ]),
        'bandCount': bands.length,
        'crossfeed': Float64List.fromList(crossfeed.toList()),
        'limiter': Float64List.fromList(limiter.toList()),
      };
}
